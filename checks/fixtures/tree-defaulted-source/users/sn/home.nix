{ pkgs, ... }:
{
  home.username = "sn";
  home.homeDirectory = "/home/sn";
  home.stateVersion = "24.05";
  home.sessionVariables.DMA_PKGS = if pkgs ? hello then "supplied" else "odd";
}
