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
  # Private temp dir, relative to $HOME: exported as TMPDIR, and the only
  # place where the agent may create Unix sockets (see `boxSockets` below).
  tmpDir,
  # Extra nono security groups.
  groups ? [ ],
  # Extra nono grant flags (shell words, expanded by the launcher).
  grants,
  # Shell run before the sandbox starts.
  setup ? "",
  # --- Sandbox notice (see `notice` below) ---
  # Agent flag that appends text to its system prompt.
  promptFlag ? "--append-system-prompt",
  # Agent-specific writable paths, as shown to the agent.
  noticeFiles,
  # Extra agent-specific notice line (permission behaviour).
  noticeExtra ? "",
  # First arguments that are agent subcommands (`pi list`): no notice then,
  # the agent would read the flag before them as a prompt.
  subcommands ? [ ],
}:

let
  # --- Networking under nono ----------------------------------------------
  #
  # nono's node-dev profile enables network_profile "developer": all egress
  # is routed through nono's local filtering proxy (it exports HTTP(S)_PROXY
  # and NODE_USE_ENV_PROXY=1 to the child, so Node honours it), this
  # profile allows every host through it, and direct connect(2) is denied
  # for everything but the proxy itself and loopback - LAN hosts included.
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
    # Loopback TCP (connect+bind), every port: dev servers, MCP servers,
    # OAuth callbacks. This includes unauthenticated services of the host.
    # Landlock itself cannot match addresses; connects stay loopback-only
    # because nono's seccomp layer checks the destination in proxy mode, so
    # do not drop the proxy (network_profile/allow_domain) and keep this.
    # Binds are not address-checked: the agent can listen on 0.0.0.0 too.
    # A range cannot include port 0 (kernel-assigned port), still denied.
    open_port_range = [ [ 1 65535 ] ];
    # Ports the agent itself may listen on (bind only).
    listen_port = [ ];
  };

  # --- Unix sockets --------------------------------------------------------
  #
  # Neither the file grants nor the proxy rules cover connecting to a Unix
  # socket. Unmediated, a boxed agent reaches the user systemd manager
  # (`systemd-run --user`), Podman and libvirt, which all start processes
  # OUTSIDE the sandbox, and the SSH/GPG agents, which sign with keys the box
  # cannot read. So: default deny, plus this list. Never add the D-Bus,
  # systemd, Podman, libvirt, SSH/GPG agent or Zellij sockets.
  boxSockets = {
    # Nix builds and store queries; user/group lookups.
    unix_socket = [ "/nix/var/nix/daemon-socket/socket" "/run/nscd/socket" ];
    # Sockets the agent and its children create for themselves.
    unix_socket_subtree_bind = [ "$HOME/${tmpDir}" ];
  };

  # Fixed ports of boxNetwork, as shell words for the notice.
  ports = l: lib.concatMapStringsSep " " toString l;

  # --- Sandbox notice ------------------------------------------------------
  #
  # Appended to the agent's system prompt so it recognizes sandbox denials
  # and reports them instead of retrying or working around them. Purely
  # advisory: nono enforces the limits whatever the agent reads. Built by the
  # launcher from boxNetwork plus this run's <PREFIX>_* extras, so it states
  # the limits actually in force. Keep it short and factual.
  notice = ''
    You run inside a nono sandbox (${name}-box, Landlock). Its limits were fixed at launch; approving a permission prompt cannot extend them.
    - Files: writable are the launch directory ($PWD), ${noticeFiles} and $TMPDIR. The git repo root and its .git are readable. The rest of $HOME is not accessible; credentials, shell configs and history are denied, and some dangerous commands are blocked.
    - Network: HTTP(S) only, through the proxy in HTTPS_PROXY/HTTP_PROXY (any host; cloud metadata denied). No other direct TCP connects, except to loopback (127.0.0.1, any port), and no DNS. You may listen on any port except 0 (kernel-assigned): pick an explicit one, and bind to 127.0.0.1. Raw-TCP ports bypassing the proxy: $connectPorts.
    - Unix sockets: only the Nix daemon, nscd and sockets under $TMPDIR. D-Bus (systemctl, nmcli, notifications), Podman/Docker, libvirt, the SSH/GPG agents and the Wayland clipboard are unreachable, and sudo does not work: ask the user to run such commands and paste the output.
    - git push is blocked: commit locally and ask the user to push from outside the sandbox.
    ${lib.optionalString (noticeExtra != "") "- ${noticeExtra}\n"}- EACCES/EPERM, a refused connection or a blocked command means the sandbox stopped it. Do not retry it or work around it (other paths, scripts, raw sockets): tell the user what was blocked and what would allow it (a ${prefix}_* variable at launch, e.g. ${prefix}_CONNECT_PORTS, or a config change).'';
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
    filesystem = boxSockets;
    linux.af_unix_mediation = "pathname";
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
  #   <PREFIX>_OPEN_PORTS      loopback TCP IPC (connect+bind); redundant
  #                          while boxNetwork opens every loopback port
  #   <PREFIX>_LISTEN_PORTS    ports the agent itself may bind; same
  #   <PREFIX>_UPSTREAM_PROXY  chain all egress through an upstream proxy
  #                          (host:port; e.g. a corporate proxy)
  #
  # The sandbox notice (see `notice`) goes before the user's arguments,
  # except when the first one is an agent subcommand.
  launcher = pkgs.writeShellScriptBin "${name}-box" ''
    case "$HOME/" in
      "''${PWD%/}"/*)
        echo "${name}-box: refusing to grant $PWD, run it from a project directory" >&2
        exit 1
        ;;
    esac
    export ${prefix}=1
    # Private: nono grants /tmp write-only. TMPPREFIX is where zsh puts heredoc
    # files (default /tmp/zsh), which fails there. Created before nono starts:
    # grants need existing paths.
    export TMPDIR="$HOME/${tmpDir}"
    export TMPPREFIX="$TMPDIR/zsh"
    mkdir -p "$TMPDIR"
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

    # Normalized port list for the notice, "none" when empty.
    portList() { local s="$*"; echo "''${s:-none}"; }
    connectPorts="$(portList ${ports boxNetwork.connect_port} ''${${prefix}_CONNECT_PORTS:-})"
    promptArgs=(${promptFlag} "${notice}")
    ${lib.optionalString (subcommands != [ ]) ''
      case "''${1:-}" in ${lib.concatStringsSep "|" subcommands}) promptArgs=() ;; esac
    ''}
    exec ${pkgs.nono}/bin/nono run \
      --profile "$HOME/.config/nono/profiles/${name}.json" \
      --allow-cwd \
      --read /nix/store --read /run/current-system \
      --read /etc/profiles --read /etc/static \
      ${grants} \
      "''${repoFlags[@]}" "''${netFlags[@]}" \
      -- ${command} ${lib.escapeShellArgs args} "''${promptArgs[@]}" "$@"
  '';
}
