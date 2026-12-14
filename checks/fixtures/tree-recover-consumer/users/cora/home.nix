{ lib, ... }@args:
{
  home.username = "cora";
  home.homeDirectory = "/home/cora";
  home.stateVersion = "24.05";
  # reports which extra module arguments reached this home
  home.sessionVariables = {
    RECOVER_HAS_PORTS = if args ? servicePorts then "yes" else "no";
    RECOVER_HAS_TOOL = if args ? tool then "yes" else "no";
    RECOVER_DOMAIN = args.domain or "none";
    RECOVER_INPUTS = if (args.inputs or { }) ? leakMarker then "source's" else "consumer's";
    RECOVER_NESTED_KEYS = lib.concatStringsSep "," (builtins.attrNames (args.nested or { }));
    RECOVER_LIST_LEN = toString (builtins.length ((args.nested or { }).list or [ ]));
  };
}
