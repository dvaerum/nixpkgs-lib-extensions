# A module passed by PATH to a source's builder: it needs the source's `rootPath`.
# checks/builders/tests/source-recorded-args.nix.
{ rootPath, ... }:
{
  home.sessionVariables.REC_ROOT = baseNameOf (toString rootPath);
}
