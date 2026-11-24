# Claude Code, with the rtk hook.
{ pkgs, lib, ... }:

{
  home.packages = [ pkgs.claude-code ];

  home.activation.rtkInit = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD ${pkgs.rtk}/bin/rtk init -g
  '';
}
