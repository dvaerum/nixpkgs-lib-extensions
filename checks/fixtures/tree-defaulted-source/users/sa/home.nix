{
  dmaOptional ? "none",
  ...
}:
{
  imports = [ ./nested.nix ];
  home.username = "sa";
  home.homeDirectory = "/home/sa";
  home.stateVersion = "24.05";
  home.sessionVariables.DMA_OPTIONAL = dmaOptional;
}
