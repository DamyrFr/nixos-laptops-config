# Builds `<name>-box`, a launcher that runs a whole agent under nono, and its
# nono profile. Used by ./pi/box.nix.
{ pkgs, lib }:

{
  name,
  # Prefix of the per-invocation env vars.
  prefix,
  # Human-readable agent name, for the profile description.
  title,
  command ? name,
  # Extra nono grant flags (shell words, expanded by the launcher).
  grants,
  # Shell run before the sandbox starts.
  setup ? "",
}:

let
  # --- Networking under nono ----------------------------------------------
  #
  # nono's node-dev profile enables network_profile "developer": all egress
  # is routed through nono's local filtering proxy (it exports HTTP(S)_PROXY
  # and NODE_USE_ENV_PROXY=1 to the child, so Node honours it), only
  # allowlisted domains get CONNECT access, and direct connect(2) is denied
  # for everything but the proxy itself - including 127.0.0.1 and LAN hosts.
  # Per-invocation extras are passed by the launcher via <PREFIX>_* env vars
  # (limits are fixed at launch; prompts inside the agent can never extend
  # them).
  boxNetwork = {
    network_profile = "developer";
    # Multiplex concurrent LLM/subagent requests over one proxy connection.
    allow_http2 = true;
    # Domains allowed through the proxy on top of the built-in "developer"
    # allowlist (npm, GitHub, Anthropic, OpenRouter, cache.nixos.org, ...).
    # LAN HTTP(S) hosts go here too: IP literals and 192.168.* wildcards are
    # valid entries, traffic is tunnelled (no TLS interception on plain
    # hostname entries).
    allow_domain = [
      "*.nixos.org" # channels.nixos.org (flake registry), tarballs, ...
      "*.waays.eu"
      "*.waays.fr"
      "*.github.com"
      "*.gitlab.com"
      # pi-web-access (web_search) providers actually reachable without an
      # API key: zero-config Exa MCP (mcp.exa.ai) plus its direct API, and
      # the keyless fallbacks. Keyed providers (Brave, Tavily, Firecrawl,
      # Jina, Kagi, Serper, ...) are deliberately NOT allowed: without a key
      # in ~/.pi/agent/web-search.json they are never contacted. Add them
      # here (or per-invocation via <PREFIX>_ALLOW_DOMAINS) if keys are set up.
      "mcp.exa.ai"
      "api.exa.ai"
      "html.duckduckgo.com"
      "degoog.org"
      "api.keenable.ai"
    ];
    # Client-side proxy bypass for raw-TCP LAN targets. A no_proxy entry (IP
    # literal or *.domain; bare multi-label hostnames and CIDR are rejected)
    # sends matching traffic direct; connect_port must then permit the port
    # (Landlock V4+, kernel 6.7+). Needed for non-HTTP LAN services
    # (Ollama :11434, databases): the child has no DNS, so use IP literals.
    # Example: no_proxy = [ "192.168.1.50" ]; connect_port = [ 11434 ];
    no_proxy = [ ];
    connect_port = [ ];
    # Loopback TCP IPC (connect+bind), e.g. an HTTP MCP server on
    # 127.0.0.1:3333. Without entries even localhost connects are denied.
    open_port = [ ];
    # Ports the agent itself may listen on (bind only).
    listen_port = [ ];
  };
in
{
  # Installed to ~/.config/nono/profiles/<name>.json; home-manager writes it
  # from outside the sandbox (nono protects its config dir from children).
  profile = (pkgs.formats.json { }).generate "${name}.json" {
    extends = "node-dev";
    meta = {
      inherit name;
      description = "${title} (${name}-box): node-dev base plus network egress tuning";
    };
    network = boxNetwork;
  };

  # Runs the whole agent process under nono (Landlock), so limits also bind
  # extensions and child processes. Egress is proxied and filtered per the
  # profile above (see boxNetwork).
  # The --read paths are required on NixOS, nono's profiles do not cover them.
  # --allow-cwd grants the launch directory, hence the refusal of $HOME and its
  # parents.
  #
  # Per-invocation network extras (space-separated, repeatable, no rebuild):
  #   <PREFIX>_ALLOW_DOMAINS   egress through the proxy: hostnames, IP literals,
  #                          wildcards (192.168.*, *.home.lan), URL path globs
  #   <PREFIX>_CONNECT_PORTS   raw-TCP dials bypassing the proxy; pair with a
  #                          no_proxy entry in boxNetwork or traffic still
  #                          goes through the proxy and is dropped
  #   <PREFIX>_OPEN_PORTS      loopback TCP IPC (connect+bind)
  #   <PREFIX>_LISTEN_PORTS    ports the agent itself may bind
  #   <PREFIX>_UPSTREAM_PROXY  chain all egress through an upstream proxy
  #                          (host:port; e.g. a corporate proxy)
  launcher = pkgs.writeShellScriptBin "${name}-box" ''
    case "$HOME/" in
      "''${PWD%/}"/*)
        echo "${name}-box: refusing to grant $PWD, run it from a project directory" >&2
        exit 1
        ;;
    esac
    ${setup}

    netFlags=()
    for d in ''${${prefix}_ALLOW_DOMAINS:-}; do netFlags+=(--allow-domain "$d"); done
    for p in ''${${prefix}_CONNECT_PORTS:-}; do netFlags+=(--allow-connect-port "$p"); done
    for p in ''${${prefix}_OPEN_PORTS:-}; do netFlags+=(--open-port "$p"); done
    for p in ''${${prefix}_LISTEN_PORTS:-}; do netFlags+=(--listen-port "$p"); done
    if [ -n "''${${prefix}_UPSTREAM_PROXY:-}" ]; then
      netFlags+=(--upstream-proxy "''$${prefix}_UPSTREAM_PROXY")
    fi

    exec ${pkgs.nono}/bin/nono run \
      --profile "$HOME/.config/nono/profiles/${name}.json" \
      --allow-cwd \
      --read /nix/store --read /run/current-system \
      --read /etc/profiles --read /etc/static \
      ${grants} \
      "''${netFlags[@]}" \
      -- ${command} "$@"
  '';
}
