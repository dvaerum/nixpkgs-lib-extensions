{
  homeModules = [ { home.sessionPath = [ "uo-base" ]; } ];
  overlays = [ (final: prev: { uoPkg = "base"; }) ];
}
