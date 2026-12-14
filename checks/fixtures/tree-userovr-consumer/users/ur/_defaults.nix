{
  extra = {
    homeModules = [ { home.sessionPath = [ "ud-extra" ]; } ];
    overlays = [
      (final: prev: {
        udPkg = "extra";
        udCount = (prev.udCount or 0) + 1;
      })
    ];
  };
}
