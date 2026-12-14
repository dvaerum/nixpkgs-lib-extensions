# A bare key replaces the call's value.
{
  homeModules = [ { home.sessionPath = [ "ud-bare" ]; } ];
  overlays = [
    (final: prev: {
      udPkg = "bare";
      udCount = (prev.udCount or 0) + 1;
    })
  ];
}
