{
  lib,
  pkgs,
  config,
  userArg,
  ...
}:
{
  # `userArg` comes from users/ua/_defaults.nix `specialArgs`; it decides an
  # `imports` entry, which only a spliced argument can do
  imports = lib.optional (userArg == "from-defaults") {
    home.sessionVariables.UO_IN_IMPORTS = "yes";
  };
  home.username = "ua";
  home.homeDirectory = "/home/ua";
  home.stateVersion = "24.05";
  home.sessionVariables.UO_ARG = userArg;
  # what this home itself sees, for the standalone/system-managed comparison
  # (a standalone home's `homeModules` come from _defaults.nix alone)
  home.sessionVariables.UOH_PKG = pkgs.uoPkg or "absent";
  home.sessionVariables.UOH_COUNT = toString (pkgs.uoCount or 0);
  home.sessionVariables.UOH_PATH = lib.concatStringsSep "," (
    lib.filter (lib.hasPrefix "uo-") config.home.sessionPath
  );
}
