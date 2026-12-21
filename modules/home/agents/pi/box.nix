# pi-box: Pi sandboxed under nono (see ../mk-box.nix).
{ pkgs, lib, ... }:

let
  box = import ../mk-box.nix { inherit pkgs lib; } {
    name = "pi";
    prefix = "PI_BOX"; # PI_BOX=1 is read by box-authorizer.ts
    title = "Pi coding agent";
    # ~/.npm is npm's cache: without write access, `npm install` (pi package
    # installs) fails with EACCES inside the sandbox.
    grants = ''--allow "$HOME/.pi" --allow "$HOME/.npm"'';
    # Sandbox notice (see ../mk-box.nix). No double quotes: it is embedded in
    # a double-quoted shell string.
    noticeFiles = "~/.pi, ~/.npm";
    noticeExtra = "Pi's permission gate allows basic access and actions without prompting; only hard denies (sudo, force push, destructive infra verbs, secret paths) and git push remain, and the sandbox is the real limit.";
    # `pi <subcommand>` would read a preceding flag's value as a prompt.
    subcommands = [ "install" "remove" "uninstall" "update" "list" "config" "auth" "mcp" ];
    # Extensions compile into $TMPDIR/jiti. Keep it private: plain `pi` runs
    # what is in /tmp/jiti outside the sandbox, so never grant that one.
    #
    # pi >= 1.8 no longer uses $TMPDIR for jiti's fs cache: it compiles
    # extensions into $XDG_CACHE_HOME/pi/jiti (~/.cache/pi/jiti), which the
    # sandbox does not grant -> EACCES on every extension load. Redirect it
    # into ~/.pi (already granted) and keep it private: never share
    # ~/.cache/pi/jiti with plain `pi` outside the sandbox.
    #
    # ~/.pi is writable inside the sandbox, so a boxed session could replace
    # the permission-policy symlinks with its own files (taking effect on the
    # next start). This runs outside the sandbox, before every launch: refuse
    # to start unless each guard file exists and points into the nix store;
    # a rebuild (home-manager activation) restores them.
    setup = ''
      export TMPDIR="$HOME/.pi/box-tmp"
      mkdir -p "$TMPDIR"
      export XDG_CACHE_HOME="$HOME/.pi/box-tmp/cache"
      mkdir -p "$XDG_CACHE_HOME"
      for f in extensions/box-authorizer.ts lib/no-push.mjs extensions/pi-permission-system/config.json; do
        p="$HOME/.pi/agent/$f"
        if [ ! -L "$p" ]; then
          echo "pi-box: $p is missing or not a symlink (tampered or not activated); run a rebuild to restore it" >&2
          exit 1
        fi
        case "$(readlink -f "$p")" in
          /nix/store/*) ;;
          *) echo "pi-box: $p does not point into /nix/store; run a rebuild to restore it" >&2; exit 1 ;;
        esac
      done
    '';
  };
in
{
  home.packages = [ box.launcher ];
  home.file.".config/nono/profiles/pi.json".source = box.profile;
}
