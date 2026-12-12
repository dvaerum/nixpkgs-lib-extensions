{ pkgs, ... }:
{
  home.stateVersion = "24.05";
  home.packages = [ pkgs.portable-tool ];
}
