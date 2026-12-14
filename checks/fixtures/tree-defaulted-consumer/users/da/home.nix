{
  dmaOptional ? "none",
  dmaFromCtx,
  ...
}:
{
  imports = [ ./nested.nix ];
  home.username = "da";
  home.homeDirectory = "/home/da";
  home.stateVersion = "24.05";
  home.sessionVariables.DMA_OPTIONAL = dmaOptional;
  home.sessionVariables.DMA_CTX = dmaFromCtx;
}
