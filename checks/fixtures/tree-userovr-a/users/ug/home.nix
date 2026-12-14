{
  lib,
  pkgs,
  config,
  ...
}@args:
{
  home.username = "ug";
  home.homeDirectory = "/home/ug";
  home.stateVersion = "24.05";
  home.sessionVariables.UDH_PATH = lib.concatStringsSep "," (
    lib.sort lib.lessThan (lib.filter (lib.hasPrefix "ud-") config.home.sessionPath)
  );
  home.sessionVariables.UDH_PKG = pkgs.udPkg or "absent";
  home.sessionVariables.UDH_COUNT = toString (pkgs.udCount or 0);
  home.sessionVariables.UDH_ARGS = "${args.callArg or "none"}+${args.extraArg or "none"}";
}
