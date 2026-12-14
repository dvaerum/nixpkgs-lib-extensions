{ probeArg, ... }:
{
  home.username = "pe";
  home.homeDirectory = "/home/pe";
  home.stateVersion = "24.05";
  home.sessionVariables.PX_ARG = probeArg;
}
