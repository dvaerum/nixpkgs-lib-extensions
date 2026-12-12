{ config, lib, ... }:
{
  options.services.portableProbe.greeting = lib.mkOption {
    type = lib.types.str;
    default = "";
  };
  config.home.sessionVariables.PORTABLE_GREETING = config.services.portableProbe.greeting;
}
