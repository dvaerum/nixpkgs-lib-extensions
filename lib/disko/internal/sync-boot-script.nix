{ pkgs }:
pkgs.writeShellApplication {
  name = "sync-boot-mirrors";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.rsync
    pkgs.util-linux
  ];
  text = builtins.readFile ../scripts/sync-boot-mirrors.sh;
}
