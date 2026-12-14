# Per-user arguments of a system-managed home. checks/builders/tests/user-defaults-system-managed.nix.
{
  homeModules = [
    {
      home.sessionPath = [ "uo-user" ];
      home.sessionVariables.UO_MODULE = "yes";
    }
  ];
  overlays = [
    (final: prev: {
      uoPkg = "user";
      uoSeen = prev.uoPkg or "none";
      uoCount = (prev.uoCount or 0) + 1;
    })
  ];
  specialArgs.userArg = "from-defaults";
}
