{
  pkgs ? null,
  ...
}:
{
  home.username = "sm";
  home.homeDirectory = "/home/sm";
  home.stateVersion = "24.05";
  home.sessionVariables.DMA_PKGS = if pkgs == null then "default" else "supplied";
}
