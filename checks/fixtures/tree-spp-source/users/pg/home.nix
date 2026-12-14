{ probeArg, ... }:
{
  home.username = "pg";
  home.homeDirectory = "/home/pg";
  home.stateVersion = "24.05";
  home.sessionVariables.PX_ARG = probeArg;
}
