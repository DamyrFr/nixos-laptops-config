# Builds `<name>-box`, a launcher that runs a whole agent under nono, and its
# nono profile. Used by ./pi/box.nix and ./claude/box.nix.
{ pkgs, lib }:

{
  name,
  # Prefix of the per-invocation env vars; also exported as <prefix>=1.
  prefix,
  # Human-readable agent name, for the profile description.
  title,
  command ? name,
  # Extra arguments passed to the agent, before the user's own.
  args ? [ ],
  # Extra nono security groups.
  groups ? [ ],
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
  # and NODE_USE_ENV_PROXY=1 to the child, so Node honours it), this
  # profile allows every host through it, and direct connect(2) is denied
  # for everything but the proxy itself - including 127.0.0.1 and LAN hosts.
  # Per-invocation extras are passed by the launcher via <PREFIX>_* env vars
  # (limits are fixed at launch; prompts inside the agent can never extend
  # them).
  boxNetwork = {
    network_profile = "developer";
    # Multiplex concurrent LLM/subagent requests over one proxy connection.
    allow_http2 = true;
    # Any host: web pages, search providers, all of GitHub, and every host on
    # the LAN (names or IPs, any port). nono cannot limit this to GET: a "*"
    # entry with `endpoints` rejects every host. Still refused: cloud metadata
    # (169.254.169.254, nono's built-in deny list) and connections bypassing
    # the proxy. Use deny_domain to carve out exceptions.
    allow_domain = [ "*" ];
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
    # Git config files (git itself is in the store).
    groups.include = [ "git_config" ] ++ groups;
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
  #   <PREFIX>_ALLOW_DOMAINS   egress through the proxy; redundant while
  #                          boxNetwork allows "*"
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
    export ${prefix}=1
    ${setup}

    netFlags=()
    for d in ''${${prefix}_ALLOW_DOMAINS:-}; do netFlags+=(--allow-domain "$d"); done
    for p in ''${${prefix}_CONNECT_PORTS:-}; do netFlags+=(--allow-connect-port "$p"); done
    for p in ''${${prefix}_OPEN_PORTS:-}; do netFlags+=(--open-port "$p"); done
    for p in ''${${prefix}_LISTEN_PORTS:-}; do netFlags+=(--listen-port "$p"); done
    if [ -n "''${${prefix}_UPSTREAM_PROXY:-}" ]; then
      netFlags+=(--upstream-proxy "''$${prefix}_UPSTREAM_PROXY")
    fi

    # Read the whole repo when launched from a subdirectory or a worktree
    # (toplevel and shared .git), never $HOME or its parents.
    repoFlags=()
    for q in --show-toplevel --git-common-dir; do
      d="$(${pkgs.git}/bin/git rev-parse --path-format=absolute "$q" 2>/dev/null)" || continue
      case "$HOME/" in "''${d%/}"/*) continue ;; esac
      repoFlags+=(--read "$d")
    done

    exec ${pkgs.nono}/bin/nono run \
      --profile "$HOME/.config/nono/profiles/${name}.json" \
      --allow-cwd \
      --read /nix/store --read /run/current-system \
      --read /etc/profiles --read /etc/static \
      ${grants} \
      "''${repoFlags[@]}" "''${netFlags[@]}" \
      -- ${command} ${lib.escapeShellArgs args} "$@"
  '';
}
