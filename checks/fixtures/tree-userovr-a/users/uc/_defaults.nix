# Function form: the source's own `rootPath` and `inputs` reach a per-user
# overlay and module. The guards keep a wrong context a wrong VALUE (not a hard
# error) in checks/builders/tests/user-defaults-system-managed.nix.
{ inputs, rootPath, ... }:
{
  homeModules = [ ./path-module.nix ];
  overlays = [
    (final: prev: {
      uoFromInput = if inputs ? uoOnlyA then inputs.uoOnlyA.marker else "consumer-inputs";
      uoFromRoot =
        if builtins.pathExists (rootPath + "/marker.nix") then
          (import (rootPath + "/marker.nix")).pkgMarker
        else
          "consumer-root";
    })
  ];
}
