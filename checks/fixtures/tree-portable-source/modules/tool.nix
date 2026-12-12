# The package is the module's own option, defaulting to a derivation the
# module builds from whatever `pkgs` the home has -- no overlay involved.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.portable-tool;
in
{
  options.programs.portable-tool = {
    enable = lib.mkEnableOption "portable-tool";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./tool-package.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./tool-package.nix { }";
    };
  };
  config.home.packages = lib.mkIf cfg.enable [ cfg.package ];
}
