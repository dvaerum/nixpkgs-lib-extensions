{ pkgs, ... }:
{
  home.username = "dn";
  home.homeDirectory = "/home/dn";
  home.stateVersion = "24.05";
  home.sessionVariables.DMA_PKGS = if pkgs ? hello then "supplied" else "odd";
}
