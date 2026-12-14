# bare replaces the call's value, then `extra` adds to the bare one
{
  homeModules = [ { home.sessionPath = [ "ud-bare" ]; } ];
  extra.homeModules = [ { home.sessionPath = [ "ud-extra" ]; } ];
}
