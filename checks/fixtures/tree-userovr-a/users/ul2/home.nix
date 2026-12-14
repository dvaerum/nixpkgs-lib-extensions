{
  lib,
  pkgs,
  config,

  ...
}:
{
  home.username = "ul2";
  home.homeDirectory = "/home/ul2";
  home.stateVersion = "24.05";
  home.sessionVariables.UDH_PATH = lib.concatStringsSep "," (
    lib.sort lib.lessThan (lib.filter (lib.hasPrefix "ud-") config.home.sessionPath)
  );
  home.sessionVariables.UDH_PKG = pkgs.udPkg or "absent";
  home.sessionVariables.UDH_COUNT = toString (pkgs.udCount or 0);
}
