{ dmaRequired, ... }:
{
  home.username = "sr";
  home.homeDirectory = "/home/sr";
  home.stateVersion = "24.05";
  home.sessionVariables.DMA_REQUIRED = dmaRequired;
}
