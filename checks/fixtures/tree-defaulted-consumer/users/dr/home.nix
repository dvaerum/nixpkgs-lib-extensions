{ dmaRequired, ... }:
{
  home.username = "dr";
  home.homeDirectory = "/home/dr";
  home.stateVersion = "24.05";
  home.sessionVariables.DMA_REQUIRED = dmaRequired;
}
