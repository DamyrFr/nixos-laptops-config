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
    setup = ''
      export TMPDIR="$HOME/.pi/box-tmp"
      mkdir -p "$TMPDIR"
    '';
  };
in
{
  home.packages = [ box.launcher ];
  home.file.".config/nono/profiles/pi.json".source = box.profile;
}
