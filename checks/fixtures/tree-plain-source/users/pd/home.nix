{ probeArg, ... }:
{
  home.username = "pd";
  home.homeDirectory = "/home/pd";
  home.stateVersion = "24.05";
  home.sessionVariables.PX_ARG = probeArg;
}
