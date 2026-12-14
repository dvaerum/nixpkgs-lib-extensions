# Proves `users/<u>/_defaults.nix` gets the SAME `rootPath` override
# home.nix/configuration.nix already get: its `contextFor`
# (hosts-args.nix) would otherwise pass the CONSUMER's own rootPath --
# same bug class as every OTHER place a discovered user's own file
# resolves `rootPath`.
{ rootPath, ... }:
{
  homeModules = [ (rootPath + /marker/default.nix) ];
}
