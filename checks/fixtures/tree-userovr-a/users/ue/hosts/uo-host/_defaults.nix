# `extra` adds to the base file's list, a bare key replaces it.
{
  extra.homeModules = [ { home.sessionPath = [ "uo-host-layer" ]; } ];
  overlays = [ (final: prev: { uoPkg = "host-layer"; }) ];
}
