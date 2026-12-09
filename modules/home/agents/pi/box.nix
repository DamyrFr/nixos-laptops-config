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
    # Extensions compile into $TMPDIR/jiti. Keep it private: plain `pi` runs
    # what is in /tmp/jiti outside the sandbox, so never grant that one.
    #
    # pi >= 1.8 no longer uses $TMPDIR for jiti's fs cache: it compiles
    # extensions into $XDG_CACHE_HOME/pi/jiti (~/.cache/pi/jiti), which the
    # sandbox does not grant -> EACCES on every extension load. Redirect it
    # into ~/.pi (already granted) and keep it private: never share
    # ~/.cache/pi/jiti with plain `pi` outside the sandbox.
    setup = ''
      export TMPDIR="$HOME/.pi/box-tmp"
      mkdir -p "$TMPDIR"
      export XDG_CACHE_HOME="$HOME/.pi/box-tmp/cache"
      mkdir -p "$XDG_CACHE_HOME"
    '';
  };
in
{
  home.packages = [ box.launcher ];
  home.file.".config/nono/profiles/pi.json".source = box.profile;
}
