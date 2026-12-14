{ userArg, ... }:
{
  home.username = "uz";
  home.homeDirectory = "/home/uz";
  home.stateVersion = "24.05";
  home.sessionVariables.UO_ARG = userArg;
}
