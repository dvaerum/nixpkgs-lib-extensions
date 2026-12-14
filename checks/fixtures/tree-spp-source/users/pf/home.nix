{ probeArg, ... }:
{
  home.username = "pf";
  home.homeDirectory = "/home/pf";
  home.stateVersion = "24.05";
  home.sessionVariables.PX_ARG = probeArg;
}
