# `extra` adds to what the builder call passed; checks/builders/tests/user-defaults-extra.nix.
{
  extra = {
    homeModules = [ { home.sessionPath = [ "ud-extra" ]; } ];
    overlays = [
      (final: prev: {
        udPkg = "extra";
        udCount = (prev.udCount or 0) + 1;
      })
    ];
    specialArgs.extraArg = "e";
  };
}
