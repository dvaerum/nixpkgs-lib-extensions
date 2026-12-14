{ lib, ... }:
{
  options.programs.originSelf.enable = lib.mkEnableOption "origin self-module probe";
  config.home.sessionVariables.ORIGIN_SELF_MODULE = "yes";
}
