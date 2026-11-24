# Coding agents: one directory each, shared tooling here.
{ pkgs, ... }:

{
  imports = [
    ./claude
    ./pi
  ];

  home.packages = [ pkgs.rtk ];
}
