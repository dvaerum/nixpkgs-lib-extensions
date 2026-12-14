{
  rootPath ? "/default-root",
  inputs ? { },
  dmaSupplied ? "default",
  dmaHostArg ? "default",
  username ? "default",
  ...
}:
{
  home.username = "sb";
  home.homeDirectory = "/home/sb";
  home.stateVersion = "24.05";
  home.sessionVariables.DMA_ROOT = baseNameOf (toString rootPath);
  home.sessionVariables.DMA_INPUTS = if inputs ? nixpkgs then "supplied" else "default";
  home.sessionVariables.DMA_SUPPLIED = dmaSupplied;
  home.sessionVariables.DMA_HOST_ARG = dmaHostArg;
  home.sessionVariables.DMA_USERNAME = username;
}
