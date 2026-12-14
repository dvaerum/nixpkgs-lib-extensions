{
  pkgs ? null,
  ...
}:
{
  home.username = "dm";
  home.homeDirectory = "/home/dm";
  home.stateVersion = "24.05";
  home.sessionVariables.DMA_PKGS = if pkgs == null then "default" else "supplied";
}
