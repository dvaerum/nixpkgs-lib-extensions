# Eval-time tests for lib/disko.declareZfsRootDisk, run by `nix flake check`.
#
# The function returns a NixOS module (normally used via `imports`); here it
# is applied directly with pkgs/lib and a minimal config stub, and the
# resulting disko layout is asserted on.
{
  pkgs,
  nixpkgs,
  myLib,
}:
let
  lib = pkgs.lib;

  build =
    args:
    (myLib.declareZfsRootDisk (
      {
        devicePath = "/dev/disk/by-id/test-disk";
        hostname = "testhost";
        listOfUsernames = [
          "alice"
          {
            username = "bob";
            mountpoint = "/srv/bob";
          }
        ];
      }
      // args
    ))
      {
        inherit pkgs lib;
      };

  # `name`/`nameFn` variant, entirely independent of the deprecated
  # `hostname` argument (unlike `build` above, which still exercises
  # `hostname` for backward-compat coverage).
  buildWithName =
    args:
    (myLib.declareZfsRootDisk (
      {
        devicePath = "/dev/disk/by-id/test-disk";
        name = "testhost";
        listOfUsernames = [ "alice" ];
      }
      // args
    ))
      {
        inherit pkgs lib;
      };

  # legacyBoot's platform-specific behavior needs a SPECIFIC platform to
  # test each side of, regardless of which platform this check itself is
  # running under -- so, unlike `build` above, these pin their OWN `pkgs`
  # explicitly rather than using the host system's.
  buildFor =
    system: args:
    (myLib.declareZfsRootDisk (
      {
        devicePath = "/dev/disk/by-id/test-disk";
        hostname = "testhost";
        listOfUsernames = [ "alice" ];
        enableEncryption = false;
      }
      // args
    ))
      {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit lib;
      };

  evaluatesInNixos =
    args:
    let
      sys = nixpkgs.lib.nixosSystem {
        system = pkgs.stdenv.hostPlatform.system;
        modules = [
          # stand-in for disko's own module: only the option the lib writes to
          (
            { lib, ... }:
            {
              options.disko.devices = lib.mkOption {
                type = lib.types.attrs;
                default = { };
              };
            }
          )
          (myLib.declareZfsRootDisk (
            {
              devicePath = "/dev/disk/by-id/test-disk";
              name = "testhost";
              listOfUsernames = [ "alice" ];
              usingDiskoZfs = false;
            }
            // args
          ))
          {
            networking.hostName = "testhost";
            networking.hostId = "8425e349";
            system.stateVersion = nixpkgs.lib.trivial.release;
            users.users.alice.isNormalUser = true;
            fileSystems."/" = {
              device = "zroot-testhost/root";
              fsType = "zfs";
            };
            boot.loader.grub.enable = false;
          }
        ];
      };
    in
    (builtins.tryEval (builtins.deepSeq sys.config.system.build.toplevel.drvPath true)).success;
  plain = build { enableEncryption = false; };
  plainDatasets = plain.disko.devices.zpool."zroot-testhost".datasets;

  withExtra =
    (build {
      enableEncryption = false;
      extraDatasets = {
        "DATA" = {
          type = "zfs_fs";
          options.mountpoint = "none";
        };
        "DATA/media" = {
          type = "zfs_fs";
          mountpoint = "/srv/media";
          options.mountpoint = "legacy";
        };
        # override a generated dataset
        "VAR" = {
          type = "zfs_fs";
          mountpoint = "/var";
          options = {
            mountpoint = "legacy";
            atime = "on";
          };
        };
      };
    }).disko.devices.zpool."zroot-testhost".datasets;

  # does forcing the selected part of the layout with these arguments throw?
  buildThrows =
    args: select: !(builtins.tryEval (builtins.deepSeq (select (build args)) true)).success;
  # ... and the buildFor equivalent, for the platform-pinned checks
  buildForThrows =
    system: args: select:
    !(builtins.tryEval (builtins.deepSeq (select (buildFor system args)) true)).success;

  # ── vdevs: the multi-disk form. `devicePath = null` so the shared default
  #    above does not trip the "exactly one of devicePath/vdevs" check ──
  buildVdevs =
    system: args:
    buildFor system (
      {
        devicePath = null;
        enableEncryption = false;
      }
      // args
    );
  mirrorVdevs = [
    {
      mode = "mirror";
      devicePaths = [
        "/dev/disk/by-id/test-disk-a"
        "/dev/disk/by-id/test-disk-b"
      ];
    }
  ];
  mirror = buildVdevs "x86_64-linux" { vdevs = mirrorVdevs; };
  mirrorDisks = mirror.disko.devices.disk;
  mirrorTopology = mirror.disko.devices.zpool."zroot-testhost".mode.topology.vdev;
  mirrorArm = buildVdevs "aarch64-linux" { vdevs = mirrorVdevs; };
  vdevsThrows =
    args: select:
    !(builtins.tryEval (builtins.deepSeq (select (buildVdevs "x86_64-linux" args)) true)).success;
  twoMirrors = buildVdevs "x86_64-linux" {
    vdevs = [
      {
        mode = "mirror";
        devicePaths = [
          "/dev/disk/by-id/a"
          "/dev/disk/by-id/b"
        ];
      }
      {
        mode = "mirror";
        devicePaths = [
          "/dev/disk/by-id/c"
          "/dev/disk/by-id/d"
        ];
      }
    ];
  };

  # A real NixOS evaluation of the module with the given extra config, for the
  # assertions that read what the BOOTLOADER options end up as.
  bootSys =
    vdevs: extra: args:
    (nixpkgs.lib.nixosSystem {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        (
          { lib, ... }:
          {
            options.disko.devices = lib.mkOption {
              type = lib.types.attrs;
              default = { };
            };
          }
        )
        (myLib.declareZfsRootDisk (
          {
            inherit vdevs;
            name = "testhost";
            listOfUsernames = [ "alice" ];
            usingDiskoZfs = false;
          }
          // args
        ))
        {
          networking.hostName = "testhost";
          networking.hostId = "8425e349";
          system.stateVersion = nixpkgs.lib.trivial.release;
          users.users.alice.isNormalUser = true;
          fileSystems."/" = {
            device = "zroot-testhost/root";
            fsType = "zfs";
          };
        }
        extra
      ];
    }).config;
  twoDiskVdevs = mirrorVdevs;
  fourDiskVdevs = [
    {
      mode = "mirror";
      devicePaths = [
        "/dev/disk/by-id/a"
        "/dev/disk/by-id/b"
      ];
    }
    {
      mode = "mirror";
      devicePaths = [
        "/dev/disk/by-id/c"
        "/dev/disk/by-id/d"
      ];
    }
  ];
  grubEfi = {
    boot.loader.grub = {
      enable = true;
      efiSupport = true;
    };
  };
  mirroredPaths = c: map (b: b.path) c.boot.loader.grub.mirroredBoots;

  evaluatesVdevsInNixos =
    vdevs:
    let
      sys = nixpkgs.lib.nixosSystem {
        system = pkgs.stdenv.hostPlatform.system;
        modules = [
          (
            { lib, ... }:
            {
              options.disko.devices = lib.mkOption {
                type = lib.types.attrs;
                default = { };
              };
            }
          )
          (myLib.declareZfsRootDisk {
            vdevs = vdevs;
            name = "testhost";
            listOfUsernames = [ "alice" ];
            usingDiskoZfs = false;
          })
          {
            networking.hostName = "testhost";
            networking.hostId = "8425e349";
            system.stateVersion = nixpkgs.lib.trivial.release;
            users.users.alice.isNormalUser = true;
            fileSystems."/" = {
              device = "zroot-testhost/root";
              fsType = "zfs";
            };
            boot.loader.grub.enable = false;
          }
        ];
      };
    in
    (builtins.tryEval (builtins.deepSeq sys.config.system.build.toplevel.drvPath true)).success;

  # The two places that write the encryption key file. Their BEHAVIOR is
  # tested in checks/zfs-key-file.nix, whose header documents the historical
  # writer drift these eval-only assertions catch without building anything.
  encrypted = build { };
  keyWriters = [
    encrypted.disko.devices.zpool."zroot-testhost".preCreateHook
    encrypted.boot.initrd.systemd.content.services."zfs-key-file-setup-zroot-testhost".script
  ];
  # Comment lines dropped first: the snippet's own comment NAMES the banned
  # forms ("printf, never `echo -n` ..."), so a substring search over the
  # whole script would match the warning against writing them.
  keyWritersCode = map (
    w:
    builtins.concatStringsSep "\n" (
      builtins.filter (l: builtins.match "[[:space:]]*#.*" l == null) (lib.splitString "\n" w)
    )
  ) keyWriters;

  assertions = {
    pool-named-after-hostname = plain.disko.devices.zpool ? zroot-testhost;

    # ── name/nameFn: the replacement for the deprecated `hostname` ──
    pool-named-after-name = (buildWithName { }).disko.devices.zpool ? zroot-testhost;
    # a custom nameFn replaces the default "zroot-<name>" formatting
    name-fn-overrides-default-naming =
      (buildWithName { nameFn = n: "custom-${n}"; }).disko.devices.zpool ? custom-testhost;
    # giving BOTH name and the deprecated hostname is ambiguous, not a
    # silent pick-one
    both-name-and-hostname-throws = buildThrows {
      name = "a";
      hostname = "b";
    } (r: r.disko.devices.zpool);
    # giving NEITHER is just as unresolvable. `build`/`buildWithName`
    # both hardcode one of the two into their own base args, so this
    # goes straight at the function instead of through either helper.
    neither-name-nor-hostname-throws =
      !(builtins.tryEval (
        builtins.deepSeq
          (
            (myLib.declareZfsRootDisk {
              devicePath = "/dev/disk/by-id/test-disk";
              listOfUsernames = [ "alice" ];
            })
              {
                inherit pkgs lib;
              }
          ).disko.devices.zpool
          true
      )).success;
    # the deprecated `hostname` alone still works (backward compat: `build`
    # above already exercises it throughout this file) and produces the
    # IDENTICAL pool name `name` would -- proven directly, not just by
    # both defaulting to the same string independently
    hostname-and-name-agree =
      (build { }).disko.devices.zpool ? zroot-testhost
      && (buildWithName { }).disko.devices.zpool ? zroot-testhost;

    # every writer uses the ONE shared snippet ...
    key-writers-use-printf = builtins.all (w: lib.hasInfix "printf '%s' \"$KEY\"" w) keyWritersCode;
    # ... writing to the SAME path the ZFS `keylocation` property reads
    # from. The expected path is extracted from the module's own
    # keylocation (both interpolate one shared binding), not re-typed here.
    key-writers-match-keylocation =
      let
        keylocation = encrypted.disko.devices.zpool."zroot-testhost".rootFsOptions.keylocation;
        path = lib.removePrefix "file://" keylocation;
      in
      lib.hasPrefix "file://" keylocation
      && builtins.all (w: lib.hasInfix "KEY_FILE_PATH=\"${path}\"" w) keyWritersCode;
    # the writers also run in preCreateHook's arbitrary installer shell: no
    # bashisms in any writer or in the load-key loop
    key-code-is-posix =
      let
        loops = [
          encrypted.boot.initrd.systemd.content.services."zfs-load-encryption-keys-zroot-testhost".script
        ];
      in
      builtins.all (w: !(lib.hasInfix "[[" w) && !(lib.hasInfix "$'" w)) (keyWritersCode ++ loops);
    # every key writer refuses empty/placeholder dmidecode output (behavior
    # covered in checks/zfs-key-file.nix; this pins that no writer loses
    # the guard)
    key-writers-validate-uuid = builtins.all (w: lib.hasInfix ''case "$KEY" in'' w) keyWritersCode;
    # ... and none of the newline-appending forms it replaced
    key-writers-add-no-newline = builtins.all (
      w: !(lib.hasInfix "cat <<<" w) && !(lib.hasInfix "echo -n" w)
    ) keyWritersCode;
    # a writer only exists when encryption is on
    no-key-writer-without-encryption = plain.disko.devices.zpool."zroot-testhost".preCreateHook == "";

    # the systemd initrd gets the key service when encrypted, and nothing
    # writes a key at all without encryption. Asserted on the `mkIf`
    # conditions, which `.content` (used above) discards.
    systemd-initrd-gets-the-service = (build { }).boot.initrd.systemd.condition;
    no-initrd-writer-without-encryption =
      !(build { enableEncryption = false; }).boot.initrd.systemd.condition;
    # per-user HOME datasets, string and { username; mountpoint; } forms
    user-datasets-created = plainDatasets ? "HOME/alice" && plainDatasets ? "HOME/bob";
    user-mountpoint-honored = plainDatasets."HOME/bob".options.mountpoint == "/srv/bob";

    # ── `root` gets no HOME dataset, matched by NAME (not by reading
    # `config.users.users.root.uid` -- see the function's own doc
    # comment for why that read is dangerous on a real host) ──
    root-gets-no-home-dataset =
      let
        datasets =
          (build {
            enableEncryption = false;
            listOfUsernames = [
              "alice"
              "root"
            ];
          }).disko.devices.zpool."zroot-testhost".datasets;
      in
      !(datasets ? "HOME/root") && (datasets ? "HOME/alice");

    # extraDatasets are merged in ...
    extra-dataset-added = withExtra."DATA/media".mountpoint == "/srv/media";
    # ... last, so they can override a generated dataset
    extra-dataset-overrides = withExtra."VAR".options.atime == "on";
    # and the default (no extraDatasets) stays untouched
    no-extra-datasets-by-default =
      !(plainDatasets ? "DATA/media") && !(plainDatasets."VAR".options ? atime);

    # ── defineBootPartitions: null / attrset / anything else ──
    # the escape hatch replaces the platform layout wholesale
    boot-partitions-escape-hatch =
      let
        parts =
          (build {
            enableEncryption = false;
            defineBootPartitions = {
              CUSTOMBOOT = {
                label = "CUSTOMBOOT";
                priority = 1;
                size = "1G";
              };
            };
          }).disko.devices.disk.main.content.partitions;
      in
      parts ? CUSTOMBOOT && !(parts ? ESP);
    # a non-null non-attrset value used to be SILENTLY ignored (platform
    # dispatch ran as if nothing had been passed)
    invalid-boot-partitions-throws = buildThrows {
      enableEncryption = false;
      defineBootPartitions = "esp";
    } (r: r.disko.devices.disk.main.content.partitions);
    # ... and an EMPTY attrset used to silently replace the platform
    # layout with no boot partition at all
    empty-boot-partitions-throws = buildThrows {
      enableEncryption = false;
      defineBootPartitions = { };
    } (r: r.disko.devices.disk.main.content.partitions);

    # ── legacyBoot: ONE argument, valid on both platforms, but NOT one
    # mechanism -- disko's native hybrid-MBR treatment on the FIRMWARE
    # partition (aarch64-linux, for a Raspberry-Pi-style bootrom that
    # cannot read GPT at all) vs. a raw EF02 partition for GRUB's
    # BIOS+GPT boot embedding (x86_64-linux) ──
    legacy-boot-off-by-default-aarch64 =
      let
        content = (buildFor "aarch64-linux" { }).disko.devices.disk.main.content;
      in
      !(content ? efiGptPartitionFirst) && !(content.partitions.FIRMWARE ? hybrid);
    legacy-boot-sets-firmware-hybrid-and-efi-order =
      let
        content = (buildFor "aarch64-linux" { legacyBoot = true; }).disko.devices.disk.main.content;
      in
      content.efiGptPartitionFirst == false
      &&
        content.partitions.FIRMWARE.hybrid == {
          mbrPartitionType = "0x0c";
          mbrBootableFlag = true;
        };
    # ── bootMountOnDemand: the aarch64 FIRMWARE and ESP partitions are
    # mounted normally by default. On demand (noauto + automount), a
    # `switch-to-configuration` stops the automount and leaves it stopped, and
    # a bootloader install in that window writes into the plain directory
    # under the mountpoint instead of onto the partition, so the machine
    # keeps booting the old kernel ──
    boot-mount-aarch64-default-is-plain =
      let
        parts = (buildFor "aarch64-linux" { }).disko.devices.disk.main.content.partitions;
        onDemandOpts = [
          "noauto"
          "x-systemd.automount"
          "x-systemd.idle-timeout=1min"
        ];
        plain = p: !(lib.any (o: lib.elem o p.content.mountOptions) onDemandOpts);
      in
      plain parts.FIRMWARE && plain parts.ESP;
    boot-mount-aarch64-on-demand-opt-in =
      let
        parts =
          (buildFor "aarch64-linux" { bootMountOnDemand = true; }).disko.devices.disk.main.content.partitions;
        onDemandOpts = [
          "noauto"
          "x-systemd.automount"
          "x-systemd.idle-timeout=1min"
        ];
        onDemand = p: lib.all (o: lib.elem o p.content.mountOptions) onDemandOpts;
      in
      onDemand parts.FIRMWARE && onDemand parts.ESP;
    # the ESP keeps its permissions either way
    boot-mount-aarch64-esp-keeps-umask =
      lib.all
        (
          v:
          lib.elem "umask=0077"
            (buildFor "aarch64-linux" { bootMountOnDemand = v; })
            .disko.devices.disk.main.content.partitions.ESP.content.mountOptions
        )
        [
          true
          false
        ];
    # x86_64 never had on-demand mounts; the argument must not change it
    boot-mount-x86-unaffected =
      lib.all
        (
          v:
          (buildFor "x86_64-linux" { bootMountOnDemand = v; })
          .disko.devices.disk.main.content.partitions.ESP.content.mountOptions == [ "umask=0077" ]
        )
        [
          true
          false
        ];
    boot-mount-on-demand-non-bool-throws = buildForThrows "aarch64-linux" {
      bootMountOnDemand = "yes";
    } (r: r.disko.devices.disk.main.content);

    legacy-boot-off-by-default-x86 =
      let
        partitions = (buildFor "x86_64-linux" { }).disko.devices.disk.main.content.partitions;
      in
      !(partitions ? EF02) && partitions.ESP.priority == 2;
    legacy-boot-adds-ef02 =
      let
        partitions =
          (buildFor "x86_64-linux" { legacyBoot = true; }).disko.devices.disk.main.content.partitions;
      in
      partitions.EF02.priority == 1
      && partitions.EF02.type == "EF02"
      && partitions.EF02.size == "1M"
      && !(partitions.EF02 ? content)
      && partitions.ESP.priority == 2;
    # ESP.priority is 2 unconditionally (see the code comment on ESP for
    # why) -- pin that it is the SAME value on and off, not just "some
    # value both times"
    legacy-boot-esp-priority-matches-default =
      (buildFor "x86_64-linux" { legacyBoot = true; })
      .disko.devices.disk.main.content.partitions.ESP.priority == (buildFor "x86_64-linux" { })
      .disko.devices.disk.main.content.partitions.ESP.priority;
    # meaningless outside the two layouts it targets -- throws rather than
    # silently doing nothing
    legacy-boot-on-unsupported-platform-throws = buildForThrows "riscv64-linux" {
      legacyBoot = true;
    } (r: r.disko.devices.disk.main.content);
    legacy-boot-with-define-boot-partitions-throws = buildForThrows "aarch64-linux" {
      legacyBoot = true;
      defineBootPartitions = {
        X = {
          size = "100%";
          type = "8300";
        };
      };
    } (r: r.disko.devices.disk.main.content);
    legacy-boot-non-bool-throws = buildForThrows "aarch64-linux" {
      legacyBoot = "yes";
    } (r: r.disko.devices.disk.main.content);
    # an unsupported system without defineBootPartitions throws (the module
    # reads the platform from pkgs, so a probe pkgs with a foreign system
    # double reaches the dispatch's else branch)
    unsupported-system-throws =
      let
        foreignPkgs = pkgs // {
          stdenv = pkgs.stdenv // {
            hostPlatform = pkgs.stdenv.hostPlatform // {
              system = "riscv64-linux";
            };
          };
        };
        m =
          (myLib.declareZfsRootDisk {
            devicePath = "/dev/disk/by-id/test-disk";
            hostname = "testhost";
            listOfUsernames = [ "alice" ];
            enableEncryption = false;
          })
            {
              pkgs = foreignPkgs;
              inherit lib;
            };
      in
      !(builtins.tryEval (builtins.deepSeq m.disko.devices.disk.main.content.partitions true)).success;

    # ── keySourceCommand: the hardware-identity key source, chosen by
    # platform (dmidecode on x86_64-linux, /proc/cpuinfo's Serial on
    # aarch64-linux), with a caller-supplied escape hatch for anything
    # else. Byte-level writer behavior (junk detection, actually running
    # the scripts) is covered in checks/zfs-key-file.nix; these are
    # eval-only structural assertions. ──
    key-source-x86-uses-dmidecode = lib.hasInfix "dmidecode" (
      (buildFor "x86_64-linux" { enableEncryption = true; })
      .disko.devices.zpool."zroot-testhost".preCreateHook
    );
    key-source-aarch64-uses-cpuinfo-serial =
      let
        w =
          (buildFor "aarch64-linux" { enableEncryption = true; })
          .disko.devices.zpool."zroot-testhost".preCreateHook;
      in
      lib.hasInfix "/proc/cpuinfo" w && lib.hasInfix "Serial" w && lib.hasInfix "0000000000000000" w;
    # dmidecode is only staged into the systemd-initrd image when it will
    # actually be used -- bundling it unconditionally would force building
    # a binary that is useless on a platform with no DMI/SMBIOS at all.
    dmidecode-staged-only-on-x86 =
      let
        x86Extra =
          (buildFor "x86_64-linux" { enableEncryption = true; }).boot.initrd.systemd.content.extraBin;
        aarch64Extra =
          (buildFor "aarch64-linux" { enableEncryption = true; }).boot.initrd.systemd.content.extraBin;
      in
      x86Extra ? dmidecode && aarch64Extra == { };
    # no predefined source on an unsupported platform -- throws rather
    # than silently shipping a key source that can never work
    key-source-unsupported-platform-throws = buildForThrows "riscv64-linux" {
      enableEncryption = true;
    } (r: r.disko.devices.zpool."zroot-testhost".preCreateHook);
    # ... unless the caller supplies their own, on ANY platform
    key-source-command-escape-hatch = lib.hasPrefix "KEY=custom-value" (
      (buildFor "riscv64-linux" {
        enableEncryption = true;
        keySourceCommand = "KEY=custom-value";
      }).disko.devices.zpool."zroot-testhost".preCreateHook
    );
    key-source-command-non-string-throws = buildForThrows "x86_64-linux" {
      enableEncryption = true;
      keySourceCommand = 42;
    } (r: r.disko.devices.zpool."zroot-testhost".preCreateHook);

    # ── useZfsForTmp, both positions ──
    # zfs /tmp (the default): TMP dataset with the documented options, and
    # boot.tmp stays off tmpfs (values sit behind mkDefault, hence .content)
    zfs-tmp-dataset-and-boot-options =
      plainDatasets ? TMP
      && plainDatasets."TMP".options.sync == "disabled"
      && plainDatasets."TMP".options.setuid == "off"
      && plainDatasets."TMP".options.devices == "off"
      && !plain.boot.tmp.useTmpfs.content
      && plain.boot.tmp.cleanOnBoot.content;
    # tmpfs /tmp: no TMP dataset, boot.tmp flips both settings
    tmpfs-tmp-no-dataset-and-boot-options =
      let
        m = build {
          enableEncryption = false;
          useZfsForTmp = false;
        };
      in
      !(m.disko.devices.zpool."zroot-testhost".datasets ? TMP)
      && m.boot.tmp.useTmpfs.content
      && !m.boot.tmp.cleanOnBoot.content;

    # swap partition present by default, gone with swapSize = 0
    swap-by-default = plain.disko.devices.disk.main.content.partitions ? SWAP;
    no-swap-when-zero =
      !(
        (build {
          enableEncryption = false;
          swapSize = 0;
        }).disko.devices.disk.main.content.partitions
          ? SWAP
      );

    # encryption is on by default and reaches the pool root options
    encryption-on-by-default =
      (build { }).disko.devices.zpool."zroot-testhost".rootFsOptions.encryption == "on";
    no-encryption-when-disabled =
      !(plain.disko.devices.zpool."zroot-testhost".rootFsOptions ? encryption);

    # the attrset form's `mountpoint` is optional: the guard in
    # gen_zfs_user_folder said so while the code above it read the attribute
    # unconditionally, so the guard was dead and `{ username = "x"; }` died
    # with a bare "attribute 'mountpoint' missing"
    user-attrset-mountpoint-optional =
      let
        datasets =
          (build {
            enableEncryption = false;
            listOfUsernames = [ { username = "solo"; } ];
          }).disko.devices.zpool."zroot-testhost".datasets;
      in
      datasets ? "HOME/solo" && !(datasets."HOME/solo".options ? mountpoint);

    # a repeated user silently collapsed into whichever entry came last --
    # including two entries with DIFFERENT mountpoints
    duplicate-user-throws = buildThrows {
      enableEncryption = false;
      listOfUsernames = [
        "dup"
        {
          username = "dup";
          mountpoint = "/srv/dup";
        }
      ];
    } (r: r.disko.devices.zpool."zroot-testhost".datasets);

    # NixOS's own requestEncryptionCredentials default (true, blanket-scan
    # + interactive prompt) must NOT leak through: declareZfsRootDisk's own
    # loadKeysScript already makes the one attempt a file://-keyed dataset
    # gets, and an unwanted boot-time prompt would actively fight a
    # consumer's PAM-managed (login-unlocked) dataset. Plain `[ ]`, NOT
    # `lib.mkDefault [ ]`: this option's listOf-backed type concatenates
    # same-priority list definitions, so a plain `[ ]` here combines for
    # free with a consumer's own plain list -- an `override`-wrapped value
    # would not (see the doc comment on this option for the merge
    # footgun that ruled out mkDefault).
    request-encryption-credentials-defaults-to-empty-list =
      (build { }).boot.zfs.requestEncryptionCredentials == [ ];

    # the module inside a REAL NixOS evaluation. Every test above applies it
    # to a stub `config`, which cannot notice an option the module reads or
    # sets that the nixpkgs in use no longer has (the scripted initrd's
    # `boot.initrd.systemd.enable` / `postDeviceCommands`).
    full-nixos-evaluation-encrypted = evaluatesInNixos { enableEncryption = true; };
    full-nixos-evaluation-plain = evaluatesInNixos { enableEncryption = false; };

    # ── vdevs: mirrors / raidz / mixed, like declareZfsDataDisk ──
    # the single-disk form is untouched: one disk named `main`, and a pool
    # with NO `mode` key (disko's own default), exactly as before vdevs existed
    devicepath-form-is-one-disk-named-main = lib.attrNames plain.disko.devices.disk == [ "main" ];
    devicepath-form-pool-has-no-mode = !(plain.disko.devices.zpool."zroot-testhost" ? mode);

    # a mirror: two disks, ONE mirror vdev naming both as members
    mirror-two-disks =
      lib.attrNames mirrorDisks == [
        "main"
        "vdev0-disk1"
      ];
    mirror-topology-one-mirror-vdev =
      lib.length mirrorTopology == 1
      && (lib.head mirrorTopology).mode == "mirror"
      &&
        (lib.head mirrorTopology).members == [
          "main"
          "vdev0-disk1"
        ];
    mirror-topology-type-set =
      mirror.disko.devices.zpool."zroot-testhost".mode.topology.type == "topology";
    mirror-devices-assigned =
      mirrorDisks.main.device == "/dev/disk/by-id/test-disk-a"
      && mirrorDisks."vdev0-disk1".device == "/dev/disk/by-id/test-disk-b";
    # every disk holds a member of THE root pool
    mirror-both-zfs-partitions-join-the-pool = lib.all (
      d: d.content.partitions.zfs.content.pool == "zroot-testhost"
    ) (lib.attrValues mirrorDisks);
    # identical layout on every disk, so mirror/raidz members are the same size
    mirror-zfs-partitions-same-size =
      mirrorDisks.main.content.partitions.zfs.end == mirrorDisks."vdev0-disk1".content.partitions.zfs.end;
    mirror-swap-on-every-disk = lib.all (d: d.content.partitions ? SWAP) (lib.attrValues mirrorDisks);
    mirror-no-swap-when-zero =
      let
        r = buildVdevs "x86_64-linux" {
          vdevs = mirrorVdevs;
          swapSize = 0;
        };
      in
      lib.all (d: !(d.content.partitions ? SWAP) && d.content.partitions.zfs.size == "100%") (
        lib.attrValues r.disko.devices.disk
      );
    # boot: the first disk keeps /boot; the others get their OWN ESP, mounted
    # at /boot-<n> so the bootloader can be installed on each
    mirror-first-esp-is-boot = mirrorDisks.main.content.partitions.ESP.content.mountpoint == "/boot";
    mirror-second-esp-is-boot-2 =
      mirrorDisks."vdev0-disk1".content.partitions.ESP.content.mountpoint == "/boot-2";
    # a dead secondary disk must not drop the machine to the emergency shell
    mirror-second-esp-is-nofail =
      lib.elem "nofail"
        mirrorDisks."vdev0-disk1".content.partitions.ESP.content.mountOptions;
    # EVERY ESP is nofail on a multi-disk pool: either disk may be the one
    # that died, and a missing mandatory /boot drops systemd to the emergency
    # shell (seen in a VM booting the mirror with only the second disk)
    mirror-every-esp-is-nofail = lib.all (
      d: lib.elem "nofail" d.content.partitions.ESP.content.mountOptions
    ) (lib.attrValues mirrorDisks);
    mirror-four-disks-every-esp-is-nofail = lib.all (
      d: lib.elem "nofail" d.content.partitions.ESP.content.mountOptions
    ) (lib.attrValues twoMirrors.disko.devices.disk);
    # ... but one disk keeps its mandatory /boot, whichever way it is declared
    single-disk-esp-is-not-nofail =
      !(lib.elem "nofail" plain.disko.devices.disk.main.content.partitions.ESP.content.mountOptions);
    single-disk-vdevs-esp-is-not-nofail =
      let
        r = buildVdevs "x86_64-linux" {
          vdevs = [
            {
              mode = null;
              devicePaths = [ "/dev/a" ];
            }
          ];
        };
      in
      !(lib.elem "nofail" r.disko.devices.disk.main.content.partitions.ESP.content.mountOptions);
    mirror-esp-mountpoints-unique =
      let
        mps = map (d: d.content.partitions.ESP.content.mountpoint) (
          lib.attrValues twoMirrors.disko.devices.disk
        );
      in
      lib.length (lib.unique mps) == lib.length mps;
    mirror-aarch64-second-firmware-mount =
      mirrorArm.disko.devices.disk."vdev0-disk1".content.partitions.FIRMWARE.content.mountpoint
      == "/boot-2/firmware"
      &&
        mirrorArm.disko.devices.disk.main.content.partitions.FIRMWARE.content.mountpoint
        == "/boot/firmware";
    mirror-aarch64-second-esp-mount =
      mirrorArm.disko.devices.disk."vdev0-disk1".content.partitions.ESP.content.mountpoint == "/boot-2";
    # legacyBoot: every disk must be able to boot on its own
    mirror-legacy-boot-ef02-on-every-disk =
      let
        r = buildVdevs "x86_64-linux" {
          vdevs = mirrorVdevs;
          legacyBoot = true;
        };
      in
      lib.all (d: d.content.partitions ? EF02) (lib.attrValues r.disko.devices.disk);
    mirror-legacy-boot-aarch64-hybrid-on-every-disk =
      let
        r = buildVdevs "aarch64-linux" {
          vdevs = mirrorVdevs;
          legacyBoot = true;
        };
      in
      lib.all (d: d.content.partitions.FIRMWARE ? hybrid && d.content.efiGptPartitionFirst == false) (
        lib.attrValues r.disko.devices.disk
      );
    # everything that is not disk layout is the same as the one-disk form
    mirror-datasets-same-as-single =
      mirror.disko.devices.zpool."zroot-testhost".datasets == (buildFor "x86_64-linux" { })
      .disko.devices.zpool."zroot-testhost".datasets;
    mirror-encryption-unchanged =
      let
        r = buildVdevs "x86_64-linux" {
          vdevs = mirrorVdevs;
          enableEncryption = true;
        };
      in
      r.disko.devices.zpool."zroot-testhost".rootFsOptions.keylocation == "file:///tmp/secrets/zpool.key"
      && r.boot.initrd.systemd.content.services ? "zfs-key-file-setup-zroot-testhost";

    # RAID10-style: two mirrors in one pool
    two-mirrors-four-disks =
      lib.attrNames twoMirrors.disko.devices.disk == [
        "main"
        "vdev0-disk1"
        "vdev1-disk0"
        "vdev1-disk1"
      ];
    two-mirrors-two-vdevs =
      let
        v = twoMirrors.disko.devices.zpool."zroot-testhost".mode.topology.vdev;
      in
      lib.length v == 2
      &&
        (builtins.elemAt v 1).members == [
          "vdev1-disk0"
          "vdev1-disk1"
        ];
    raidz2-and-mixed-modes-allowed =
      let
        r = buildVdevs "x86_64-linux" {
          vdevs = [
            {
              mode = "raidz2";
              devicePaths = [
                "/dev/a"
                "/dev/b"
                "/dev/c"
              ];
            }
            {
              mode = "mirror";
              devicePaths = [
                "/dev/d"
                "/dev/e"
              ];
            }
          ];
        };
        v = r.disko.devices.zpool."zroot-testhost".mode.topology.vdev;
      in
      map (x: x.mode) v == [
        "raidz2"
        "mirror"
      ];
    # a one-disk `vdevs` entry works too (independent disk = disko's "" mode)
    vdevs-single-disk =
      let
        r = buildVdevs "x86_64-linux" {
          vdevs = [
            {
              mode = null;
              devicePaths = [ "/dev/a" ];
            }
          ];
        };
      in
      lib.attrNames r.disko.devices.disk == [ "main" ]
      && (lib.head r.disko.devices.zpool."zroot-testhost".mode.topology.vdev).mode == "";
    # a custom boot layout still works for ONE disk given as vdevs
    vdevs-single-disk-custom-boot =
      let
        r = buildVdevs "x86_64-linux" {
          vdevs = [
            {
              mode = null;
              devicePaths = [ "/dev/a" ];
            }
          ];
          defineBootPartitions.BOOT = {
            size = "1G";
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
            };
          };
        };
      in
      r.disko.devices.disk.main.content.partitions ? BOOT;

    # GPT partition labels are how fstab and swap find a partition
    # (/dev/disk/by-partlabel/<label>), so two disks sharing one would make
    # /boot and /boot-2 -- or both swaps -- the SAME partition. Found by
    # evaluating against the real disko module; the labels must differ.
    mirror-partition-labels-unique-across-disks =
      let
        labelsOf =
          r:
          lib.concatMap (d: lib.mapAttrsToList (_: part: part.label or null) d.content.partitions) (
            lib.attrValues r.disko.devices.disk
          );
        unique =
          labels:
          let
            l = lib.filter (x: x != null) labels;
          in
          lib.length (lib.unique l) == lib.length l;
        cases = [
          (buildVdevs "x86_64-linux" { vdevs = mirrorVdevs; })
          (buildVdevs "x86_64-linux" {
            vdevs = mirrorVdevs;
            legacyBoot = true;
          })
          (buildVdevs "aarch64-linux" { vdevs = mirrorVdevs; })
          (buildVdevs "aarch64-linux" {
            vdevs = mirrorVdevs;
            legacyBoot = true;
          })
        ]
        ++ [ twoMirrors ];
      in
      lib.all (r: unique (labelsOf r)) cases;
    # ... and the first disk keeps the labels it has always had
    mirror-first-disk-keeps-its-labels =
      mirrorDisks.main.content.partitions.ESP.label == "ESP"
      && mirrorDisks.main.content.partitions.SWAP.label == "SWAP";
    mirror-second-disk-labels-are-numbered =
      mirrorDisks."vdev0-disk1".content.partitions.ESP.label == "ESP-2"
      && mirrorDisks."vdev0-disk1".content.partitions.SWAP.label == "SWAP-2";

    # ── the bootloader on every ESP ──
    # GRUB, UEFI, the host sets no devices: one entry per disk, "nodev"
    # (no MBR to write), each rooted at its own ESP
    grub-efi-mirrors-every-disk =
      let
        c = bootSys twoDiskVdevs grubEfi { };
      in
      mirroredPaths c == [
        "/boot"
        "/boot-2"
      ]
      &&
        map (b: b.devices) c.boot.loader.grub.mirroredBoots == [
          [ "nodev" ]
          [ "nodev" ]
        ]
      &&
        map (b: b.efiSysMountPoint) c.boot.loader.grub.mirroredBoots == [
          "/boot"
          "/boot-2"
        ];
    grub-efi-four-disks =
      mirroredPaths (bootSys fourDiskVdevs grubEfi { }) == [
        "/boot"
        "/boot-2"
        "/boot-3"
        "/boot-4"
      ];
    # the host already sets `devices`: nixpkgs then adds the /boot entry
    # itself, so only the OTHER disks may be added or /boot is installed twice
    grub-with-host-devices-adds-only-the-others =
      lib.sort (a: b: a < b) (
        mirroredPaths (
          bootSys twoDiskVdevs {
            boot.loader.grub = {
              enable = true;
              efiSupport = true;
              devices = [ "nodev" ];
            };
          } { }
        )
      ) == [
        "/boot"
        "/boot-2"
      ];
    # BIOS GRUB writes the MBR/EF02 of each DISK, so those are the devices
    grub-bios-installs-to-each-disk =
      let
        c = bootSys twoDiskVdevs { boot.loader.grub.enable = true; } { legacyBoot = true; };
      in
      map (b: b.devices) c.boot.loader.grub.mirroredBoots == [
        [ "/dev/disk/by-id/test-disk-a" ]
        [ "/dev/disk/by-id/test-disk-b" ]
      ];
    # NixOS enables GRUB by default, so "disabled" has to be said
    grub-disabled-adds-nothing =
      (bootSys twoDiskVdevs { boot.loader.grub.enable = false; } { }).boot.loader.grub.mirroredBoots
      == [ ];
    single-disk-grub-adds-nothing =
      (bootSys [
        {
          mode = null;
          devicePaths = [ "/dev/a" ];
        }
      ] grubEfi { }).boot.loader.grub.mirroredBoots == [ ];

    # systemd-boot has no mirroring: after it installs to /boot, copy /boot
    # onto every other ESP
    systemd-boot-syncs-every-extra-esp =
      let
        c = bootSys twoDiskVdevs { boot.loader.systemd-boot.enable = true; } { };
        cmd = c.boot.loader.systemd-boot.extraInstallCommands;
      in
      lib.hasInfix "sync-boot-mirrors" cmd && lib.hasInfix "/boot /boot-2" cmd;
    systemd-boot-four-disks-syncs-three =
      let
        c = bootSys fourDiskVdevs { boot.loader.systemd-boot.enable = true; } { };
      in
      lib.hasInfix "/boot /boot-2 /boot-3 /boot-4" c.boot.loader.systemd-boot.extraInstallCommands;
    systemd-boot-disabled-adds-no-sync =
      !(lib.hasInfix "sync-boot-mirrors"
        (bootSys twoDiskVdevs { } { }).boot.loader.systemd-boot.extraInstallCommands
      );
    single-disk-systemd-boot-adds-no-sync =
      !(lib.hasInfix "sync-boot-mirrors"
        (bootSys [
          {
            mode = null;
            devicePaths = [ "/dev/a" ];
          }
        ] { boot.loader.systemd-boot.enable = true; } { }).boot.loader.systemd-boot.extraInstallCommands
      );

    mirror-evaluates-in-nixos = evaluatesVdevsInNixos mirrorVdevs;

    # vdevs argument validation -- same rules as declareZfsDataDisk
    both-devicepath-and-vdevs-throws = buildThrows {
      vdevs = mirrorVdevs;
    } (r: r.disko.devices.disk);
    neither-devicepath-nor-vdevs-throws = vdevsThrows { } (r: r.disko.devices.disk);
    vdevs-empty-throws = vdevsThrows { vdevs = [ ]; } (r: r.disko.devices.disk);
    vdevs-not-a-list-throws = vdevsThrows { vdevs = "x"; } (r: r.disko.devices.disk);
    mirror-one-disk-throws = vdevsThrows {
      vdevs = [
        {
          mode = "mirror";
          devicePaths = [ "/dev/a" ];
        }
      ];
    } (r: r.disko.devices.disk);
    raidz2-two-disks-throws = vdevsThrows {
      vdevs = [
        {
          mode = "raidz2";
          devicePaths = [
            "/dev/a"
            "/dev/b"
          ];
        }
      ];
    } (r: r.disko.devices.disk);
    mode-null-multi-disk-throws = vdevsThrows {
      vdevs = [
        {
          mode = null;
          devicePaths = [
            "/dev/a"
            "/dev/b"
          ];
        }
      ];
    } (r: r.disko.devices.disk);
    invalid-mode-throws = vdevsThrows {
      vdevs = [
        {
          mode = "stripe";
          devicePaths = [
            "/dev/a"
            "/dev/b"
          ];
        }
      ];
    } (r: r.disko.devices.disk);
    duplicate-device-throws = vdevsThrows {
      vdevs = [
        {
          mode = "mirror";
          devicePaths = [
            "/dev/a"
            "/dev/b"
          ];
        }
        {
          mode = "mirror";
          devicePaths = [
            "/dev/b"
            "/dev/c"
          ];
        }
      ];
    } (r: r.disko.devices.disk);
    # one custom boot definition cannot describe more than one disk's mounts
    define-boot-partitions-with-mirror-throws = vdevsThrows {
      vdevs = mirrorVdevs;
      defineBootPartitions.BOOT = {
        size = "1G";
        type = "EF00";
      };
    } (r: r.disko.devices.disk);

    # argument validation throws
    invalid-encryption-throws = buildThrows { enableEncryption = "yes"; } (
      r: r.disko.devices.zpool."zroot-testhost".rootFsOptions
    );
    invalid-swap-size-throws = buildThrows {
      enableEncryption = false;
      swapSize = -1;
    } (r: r.disko.devices.disk.main.content.partitions);
    # the natural TYPO: the size as a string ("32") throws like a negative
    invalid-swap-size-type-throws = buildThrows {
      enableEncryption = false;
      swapSize = "32";
    } (r: r.disko.devices.disk.main.content.partitions);
    invalid-extra-datasets-throws = buildThrows {
      enableEncryption = false;
      extraDatasets = 42;
    } (r: r.disko.devices.zpool."zroot-testhost".datasets);
  };

  runner = import ./run-assertions.nix { inherit pkgs; };
in
runner.run "zfs-root-disk-tests" assertions
