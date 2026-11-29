# Regression check for: a boot-time `nix-gc` that runs while
# the user's home is not yet mounted (encrypted home dataset unlocked at
# login) deletes the user's home-manager generation, even though the
# ~/.local/state/nix/profiles/home-manager-N-link symlinks reappear once the
# home is mounted.
#
# Mechanism: nix roots a user profile through an "auto" indirect root in
# /nix/var/nix/gcroots/auto that points at the symlink inside the home. When
# GC cannot lstat that symlink it logs "removing stale link", DROPS the auto
# root, and deletes the generation. Mounting the home later does not bring
# the root back -- only a new profile switch re-registers it.
#
# Generations go through the same GC with the home unmounted: one rooted only
# the way home-manager does it (the CONTROL, which must be deleted -- that is
# the bug, and the assertion keeps the test honest if nix ever changes), and
# a profile of three (an old one, the current one, one later pruned) rooted
# by the production `hm-system-gc-root` script: the kept ones must survive,
# and the pruned one must NOT be kept alive forever.
#
# An ext4 loop image stands in for the encrypted ZFS home dataset.
{ pkgs, myLib }:
let
  gcRootScript = import ../lib/nixos/internal/home-gc-root-script.nix { inherit pkgs; };
  system = pkgs.stdenv.hostPlatform.system;
  stub = pkgs.writeShellScriptBin "home-manager" "exit 0";
  generation = name: pkgs.runCommand "home-manager-generation-${name}" { } "echo ${name} > $out";
  unprotected = generation "unprotected";
  old = generation "old";
  current = generation "current";
  pruned = generation "pruned";
in
pkgs.testers.runNixOSTest {
  name = "gc-unmounted-home";

  nodes.machine =
    { ... }:
    {
      # the real module, for the per-user gcroots directory its tmpfiles
      # rule creates at boot; the stub only has to satisfy its inputs
      imports = [
        (myLib.homeManagerBootstrapModule {
          inputs = {
            home-manager = {
              outPath = toString stub;
              lib.homeManagerConfiguration = _: { };
              packages.${system}.home-manager = stub;
            };
            self.outPath = "/fake-flake";
          };
          inherit system;
          hostname = "vmhost";
          users.alice = ./example/users/alice;
          loginHomes = [ "alice" ];
        })
      ];
      users.users.alice = {
        isNormalUser = true;
        home = "/home/alice";
      };
      # in the VM's store, but referenced by nothing that GC treats as a root
      virtualisation.additionalPaths = [
        unprotected
        old
        current
        pruned
      ];
      nix.settings.experimental-features = [ "nix-command" ];
      environment.systemPackages = [ gcRootScript ];
    };

  testScript = ''
    profiles = "/home/alice/.local/state/nix/profiles"
    roots = "/nix/var/nix/gcroots/per-user/alice"

    def mount_home():
        machine.succeed("mkdir -p /home/alice && mount -o loop /var/lib/alice-home.img /home/alice")

    def as_alice(cmd):
        machine.succeed(f"su alice -c '{cmd}'")

    def gc_root():
        as_alice(f"hm-system-gc-root alice ${current} {profiles}")

    machine.wait_for_unit("multi-user.target")
    machine.succeed("truncate -s 64M /var/lib/alice-home.img && mkfs.ext4 -q /var/lib/alice-home.img")
    mount_home()
    machine.succeed("chown alice:users /home/alice")
    as_alice(f"mkdir -p {profiles}")

    # the CONTROL: rooted only by home-manager's own indirect roots
    as_alice(f"nix-env --profile {profiles}/control --set ${unprotected}")
    # the real profile: three generations, oldest first
    for path in ["${pruned}", "${old}", "${current}"]:
        as_alice(f"nix-env --profile {profiles}/home-manager --set {path}")
    machine.succeed(f"test -L {profiles}/home-manager-3-link")

    # what the home's activation step runs, as the user, with no
    # preparation of the per-user gcroots directory
    gc_root()
    for n in ["current", "1", "2", "3"]:
        machine.succeed(f"test -L {roots}/home-manager-{n}")

    # generation 1 is pruned from the profile (hm-auto-upgrade does this),
    # and the next activation drops its mirror
    as_alice(f"nix-env --profile {profiles}/home-manager --delete-generations 1")
    gc_root()
    machine.fail(f"test -e {roots}/home-manager-1")
    machine.succeed(f"test -L {roots}/home-manager-2 && test -L {roots}/home-manager-3")

    # boot-time GC while the home is not available yet
    machine.succeed("umount /home/alice")
    out = machine.succeed("nix-collect-garbage 2>&1")
    print(out)
    mount_home()

    assert "removing stale link" in out, "GC did not drop the auto roots"
    # the CONTROL: its link is back, its generation is gone -- THE BUG
    machine.succeed(f"test -L {profiles}/control-1-link")
    machine.fail("test -e ${unprotected}")
    # every kept generation survived, current and older alike
    machine.succeed("test -e ${current} && test -e ${old}")
    machine.succeed(f"test -e $(readlink {profiles}/home-manager-3-link)")
    machine.succeed(f"test -e $(readlink {profiles}/home-manager-2-link)")
    # the pruned one is NOT kept forever (only unmounted GC protection, not a leak)
    machine.fail("test -e ${pruned}")
  '';
}
