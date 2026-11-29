# The wrapper that roots the current home-manager generation outside the
# home. Shared by the standalone-home module (mk-home.nix) and
# checks/gc-unmounted-home-vm.nix, so the test runs the production script.
{ pkgs }:
pkgs.writeShellApplication {
  name = "hm-system-gc-root";
  runtimeInputs = [ pkgs.coreutils ];
  text = builtins.readFile ../scripts/home-manager-system-gc-root.sh;
}
