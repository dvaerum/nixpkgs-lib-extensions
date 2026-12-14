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
      uoCount = (prev.uoCount or 0) + 1;
    })
  ];
  specialArgs.userArg = "from-consumer-defaults";
  allowedUnfreePackages = [ "uo-unfree" ];
}
