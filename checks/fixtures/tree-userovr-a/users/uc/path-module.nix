# A module reached by path from users/uc/_defaults.nix: it gets the source's `rootPath`.
{ rootPath, ... }:
{
  home.sessionVariables.UO_ROOT = baseNameOf (toString rootPath);
}
