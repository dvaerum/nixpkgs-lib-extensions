# WRONG for a home evaluated by more than one mechanism: `pkgs.unstable`
# exists only where the builder was given an overlay defining it.
{ pkgs, ... }:
{
  home.stateVersion = "24.05";
  home.packages = [ pkgs.unstable.hello ];
}
