{
  homeModules = [ { home.sessionPath = [ "px-defaults" ]; } ];
  overlays = [
    (final: prev: {
      pxDefaults = "yes";
      pxCount = (prev.pxCount or 0) + 1;
    })
  ];
  specialArgs.probeArg = "from-defaults";
}
