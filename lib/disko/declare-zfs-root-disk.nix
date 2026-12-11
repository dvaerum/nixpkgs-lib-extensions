# Per lib/default.nix's `{ lib, self, ... }` calling convention (see there).
{ ... }:
{
  /**
    Declare a complete ZFS root disk as a NixOS module: a GPT (GUID
    Partition Table) partition layout -- a boot partition (ESP on
    x86_64-linux, FIRMWARE + ESP on aarch64-linux), an optional swap
    partition, and one partition holding the ZFS pool -- the
    `zroot-<hostname>` pool itself, and the standard ZFS datasets inside
    it (root, /var, /var/log, /nix/store, /home, optional /tmp) plus one
    HOME dataset per user in `listOfUsernames` EXCEPT `root` (which
    never gets one -- see `listOfUsernames` below), with optional
    encryption keyed to the machine's hardware identity. (A ZFS "pool"
    is the whole allocated block of storage; a "dataset" is a
    mountable sub-filesystem inside it -- roughly ZFS's equivalent of
    a partition, but resizable and nestable.)

    Prerequisites: the disko NixOS module must be imported (it provides
    the `disko.devices` options -- automatic when disko is a flake input
    of a `mkNixosSystem` setup), and ZFS requires `networking.hostId` to
    be set (an 8-hex-digit ID ZFS uses to tell "my own pool, imported
    normally" apart from "a pool still marked in-use by some OTHER,
    possibly still-running machine").

    THREAT MODEL: keying the pool to the machine's hardware identity
    protects a SEPARATED disk -- pulled for RMA (a warranty
    return/replacement), resold, or discarded -- whose new holder does
    not also hold the machine. It is near-zero protection against
    whole-machine theft: the value is readable from the BIOS setup
    screen, chassis stickers and service tags, IPMI (a server's
    built-in remote-management interface, readable independently of the
    running OS) on `x86_64-linux`, or, on either platform, any live-USB
    boot of the very machine holding the disk. This is a deliberate
    trade-off: auto-unlock with no TPM (Trusted Platform Module)
    involved, not full-disk-encryption-grade secrecy.

    RECOVERY: record the hardware identity value somewhere off-machine
    at install time -- `dmidecode --string system-uuid` on
    `x86_64-linux`, or the `Serial` field of `/proc/cpuinfo` on
    `aarch64-linux` (see `keySourceCommand` below for any other
    platform). After a hardware swap the pool no longer auto-unlocks,
    and boot does NOT prompt for a passphrase either: this function sets
    `boot.zfs.requestEncryptionCredentials = [ ]`, opting out of NixOS's
    own "prompt for anything still locked" default. Recovery is manual:
    boot from a rescue/live medium (a bootable USB/CD running a live
    Linux, independent of the installed system), import the pool (ZFS's
    term for attaching a pool it doesn't yet know about), and
    `zfs load-key -L prompt <dataset>` with the OLD hardware's identity
    value as the passphrase, for every affected dataset, then re-key
    them to the new hardware's value.

    PARTITIONS: one GPT disk, holding (in on-disk order) the boot
    partition(s), the ZFS pool partition, then SWAP last if `swapSize` is
    nonzero. That order comes from disko's own `priority` field, where a
    SMALLER number is created earlier on the disk. The ESP is always
    `2`; slot `1` is taken by whatever must precede it -- `EF02` on
    x86_64 with `legacyBoot`, `FIRMWARE` on aarch64 -- and is simply
    unused otherwise. The ZFS partition is `10`, SWAP `100`. The ZFS partition's own SIZE is what actually
    reserves SWAP's space, despite coming first on disk: with a nonzero
    `swapSize` it ends `swapSize` GiB before the end of the disk
    (`end = "-${swapSize}G"`), leaving exactly that much free for SWAP to
    occupy afterward; with `swapSize = 0` it simply takes the rest of the
    disk (`size = "100%"`) and no SWAP partition exists at all. SWAP
    itself uses `randomEncryption` -- a fresh random key generated at
    every boot, so its content is unrecoverable across reboots by design;
    this also means hibernation (suspend-to-disk) is not supported.

    The boot partition(s) (skipped entirely by `defineBootPartitions`,
    see below) differ by platform, because the firmware that has to find
    them differs:

    - `x86_64-linux`: one 2 GiB `ESP` partition (GPT type code `EF00`,
      the standard EFI System Partition marker), formatted `vfat`,
      mounted at `/boot` -- what a normal UEFI firmware boots from.
    - `aarch64-linux`: TWO 2 GiB `vfat` partitions, both mounted
      normally (see `bootMountOnDemand` for the on-demand alternative): a
      `FIRMWARE` partition (GPT type code `0700`,
      "Microsoft basic data" -- used here because that is the generic
      FAT marker a Raspberry-Pi-style bootrom scans for, not because it
      is Windows-specific), mounted at `/boot/firmware`, plus a second,
      ordinary `ESP` partition (type `EF00`) mounted at `/boot` for a
      UEFI-capable bootloader (U-Boot, systemd-boot) to chain into once
      the bootrom itself has run. This two-partition layout is shaped
      for Raspberry-Pi-class boards specifically -- a generic aarch64
      UEFI server or VM has no bootrom expecting a `FIRMWARE` partition
      at all, and should pass its own `defineBootPartitions` (typically
      just a single `ESP`, as on `x86_64-linux`) instead of the default.
    - any other platform has no predefined layout at all and THROWS
      unless `defineBootPartitions` is given.

    `defineBootPartitions` (see Arguments below) replaces this whole
    dispatch with an attrset of partition definitions of your own, valid
    on any platform -- use it to change the predefined layout above, or
    to support a platform this function does not predefine one for. A
    further opt-in argument, `legacyBoot`, splices an ADDITION into (not a
    replacement of) the predefined layout above, so it throws if combined
    with `defineBootPartitions` -- there is nothing predefined left to
    splice into. It is ONE argument, valid on both predefined platforms,
    but NOT one mechanism: despite both existing to support a "legacy"
    boot path, `legacyBoot` does two unrelated things for two unrelated
    firmwares, chosen by platform:

    - `aarch64-linux`: registers the `FIRMWARE` partition as ALSO an
      entry in a hybrid MBR table (disko's own native mechanism,
      `sgdisk -h` under the hood) -- for a Raspberry-Pi-style bootrom,
      which cannot read GPT at all and instead reads the MBR partition
      table directly to find its FAT boot partition.
    - `x86_64-linux`: adds a third, raw 1 MiB `EF02` partition (no
      filesystem, never mounted) before `ESP` -- GRUB's own BIOS+GPT boot
      mechanism, which finds this partition by its type code and embeds
      its boot code directly into it. Unlike the aarch64-linux behavior,
      this never touches the MBR partition table at all; GRUB reads GPT
      normally once its embedded code has run.

    MIRRORS AND OTHER MULTI-DISK POOLS: pass `vdevs` instead of
    `devicePath` (exactly one of the two) for a pool of several disks --
    the same `{ mode ? null; devicePaths; }` list, with the same checks,
    as `declareZfsDataDisk`: mirrors, `raidz`/`raidz1`/`raidz2`/`raidz3`,
    and several vdevs (e.g. two mirrors) in one pool. Everything that is
    not disk layout -- datasets, encryption, key file, initrd units -- is
    identical to the one-disk form, and `devicePath` itself behaves
    exactly as before. Every disk gets the same layout (boot partition,
    ZFS partition, swap), so mirror and raidz members are the same size;
    that means `swapSize` is PER DISK. The first disk is named `main`, as
    in the one-disk form (so a host can move from `devicePath` to a
    mirror without its partition labels changing); the others are
    `vdev<i>-disk<j>`.

    What a mirrored ROOT needs that a data pool does not is a bootable
    copy per disk, so the machine still boots when ANY disk dies. The
    predefined layout gives disk 1 `/boot` as always, and disk N its own
    ESP, labelled `ESP-N` and mounted at `/boot-N`. Every ESP is `nofail`
    once there is more than one disk -- either may be the one that died,
    and a missing mandatory `/boot` drops boot to the emergency shell. The
    bootloader is then put on each of them, for whichever of these is
    enabled (nothing is added for any other):

    - GRUB: one `boot.loader.grub.mirroredBoots` entry per disk. UEFI
      (`efiSupport`) writes no MBR, so `devices = [ "nodev" ]`; BIOS
      installs onto each disk itself (give it `legacyBoot` for the `EF02`
      partition GRUB embeds into). If the host sets `boot.loader.grub.devices`
      nixpkgs already adds the `/boot` entry, so only the other disks are
      added.
    - systemd-boot: it installs to one ESP only, so after it runs
      (`extraInstallCommands`) `/boot` is copied onto every `/boot-N`. A
      `/boot-N` that is not mounted -- its disk is missing -- is skipped
      with a warning rather than failing the rebuild; any other failure
      still fails it.

    GRUB's installer does not check that a mirror is mounted, and nothing
    here can make it: rebuilding while a disk is missing writes that
    disk's boot files into the empty directory on the root filesystem,
    which the real partition then shadows once the disk is back. After
    re-attaching or replacing a disk, rebuild with all disks present so
    every ESP is current. (systemd-boot is not affected: it refuses to
    install when `/boot` is not mounted, and the sync skips a missing
    mirror.)

    Either way, booting from the survivor needs the firmware to fall back
    to the removable-media path (`EFI/BOOT/BOOTX64.EFI`, which both
    bootloaders write) once the boot entry for the dead disk is gone. A
    degraded pool also takes longer to import: NixOS waits for a DEGRADED
    pool before continuing. `defineBootPartitions` cannot be combined with
    more than one disk -- one definition has one set of mountpoints -- and
    throws.

    Operational notes live next to the implementation in
    `lib/disko/README.md` -- including the manual `gdisk` sequence for
    rebuilding the aarch64 hybrid MBR by hand when a disk is replaced,
    which is the one procedure here that cannot be expressed
    declaratively.

    # Example

    ```nix
    # use in `imports`; the returned module receives config/pkgs/lib itself
    # extLib = inputs.nixpkgs-lib-extensions.lib
    imports = [
      (extLib.declareZfsRootDisk {
        devicePath = "/dev/disk/by-id/nvme-WDC_PC_SN479_WEFWOER-512G-1233_23425X589324";
        listOfUsernames = [
          "foo"
          { username = "bar"; mountpoint = "/home/bar2"; }
        ];
        name = "myhost";
        enableEncryption = false;
        usingDiskoZfs = false;
      })
    ];
    ```

    A mirrored root pool (see MIRRORS AND OTHER MULTI-DISK POOLS above):

    ```nix
    imports = [
      (extLib.declareZfsRootDisk {
        vdevs = [
          {
            mode = "mirror";
            devicePaths = [
              "/dev/disk/by-id/nvme-disk-a"
              "/dev/disk/by-id/nvme-disk-b"
            ];
          }
        ];
        listOfUsernames = [ "foo" ];
        name = "myhost";
        usingDiskoZfs = false;
      })
    ];
    ```

    Two mirrors in one pool (RAID10-style) -- `vdevs` takes the same list
    as `declareZfsDataDisk`:

    ```nix
    vdevs = [
      { mode = "mirror"; devicePaths = [ "/dev/disk/by-id/a" "/dev/disk/by-id/b" ]; }
      { mode = "mirror"; devicePaths = [ "/dev/disk/by-id/c" "/dev/disk/by-id/d" ]; }
    ];
    ```

    Or one raidz2 vdev:

    ```nix
    vdevs = [
      { mode = "raidz2"; devicePaths = [ "/dev/disk/by-id/a" "/dev/disk/by-id/b" "/dev/disk/by-id/c" ]; }
    ];
    ```

    The host config that goes with a mirrored root -- the bootloader is put
    on every disk for whichever of these is enabled:

    ```nix
    # systemd-boot: /boot is copied to /boot-2, /boot-3, ... after each install
    boot.loader.systemd-boot.enable = true;

    # GRUB, UEFI: one entry per disk is added for you; leave `devices` unset
    boot.loader.grub = { enable = true; efiSupport = true; };

    # GRUB, BIOS: also pass `legacyBoot = true` to declareZfsRootDisk
    boot.loader.grub.enable = true;
    ```

    # Type

    ```
    declareZfsRootDisk :: Attribute -> Module
    ```

    # Arguments

    devicePath
    : The absolute path to the device. The single-disk form; give either
    : this or `vdevs`, not both.

    vdevs
    : A list of `{ mode ? null; devicePaths; }` vdev groups, for a pool of
    : several disks. Identical to `declareZfsDataDisk`'s `vdevs` -- see its
    : Arguments entry for the modes and the minimum number of devices each
    : needs -- and checked by the same code. See MIRRORS AND OTHER
    : MULTI-DISK POOLS above for the boot partitions this adds.

    name
    : Names the pool: `nameFn name` (default `zroot-<name>`). Typically
    : the hostname, but this function never reads `config.networking.hostName`
    : itself -- pass whatever identifies this host's root pool.

    nameFn
    : Formats `name` into the pool name. Default `name: "zroot-${name}"`.
    : Override it to use a different naming convention.

    hostname
    : DEPRECATED alias for `name` -- use `name` (and `nameFn`, if you need
    : a different pool-naming convention) instead. Still accepted, with a
    : warning, for existing callers; throws if both `name` and `hostname`
    : are given.

    enableEncryption
    : Whether the pool should be encrypted. Default `true`.
    : The key is derived from the machine's hardware identity: on
    : `x86_64-linux`, `dmidecode --string system-uuid`; on
    : `aarch64-linux`, the `Serial` field of `/proc/cpuinfo`. Record the
    : relevant one off-machine; see the THREAT MODEL and RECOVERY
    : paragraphs above for what this protects against and what a
    : hardware swap costs. See `keySourceCommand` below to use a
    : different source, or to support another platform.

    swapSize
    : Set the size (in GiB, gibibytes -- 1024^3 bytes) of the SWAP
    : partition. Default is `32`.
    : Set it to `0` to disable having a SWAP partition. With `vdevs` this is
    : per disk.

    useZfsForTmp
    : Select if `/tmp` should be a zfs dataset with
    : `sync=disabled`, `setuid=off` and `devices=off` or
    : if it should be `tmpfs`. Default `true` (zfs dataset).

    listOfUsernames
    : A list of `string` or `attribute` element (may be mixed).
    : The `string` element is: <USERNAME>.
    : The `attribute` element is: { username = "<USERNAME>"; mountpoint = "<MOUNTPOINT>"; }
    : `root` never gets a `HOME/root` dataset even if listed -- matched
    : by NAME, not by reading its uid from `config.users.users` (that
    : cross-namespace read, from inside a `disko.devices` option
    : definition, once caused a genuine infinite recursion on a real
    : host). To exclude any OTHER system/service account, simply leave
    : it out of this list -- there is no uid-based auto-detection
    : beyond `root`. To force a `HOME/root` dataset anyway, add it
    : directly via `extraDatasets` instead.

    defineBootPartitions
    : Defines boot partitions for systems that are not `x86_64-linux` or `aarch64-linux`,
    : or when boot partitions must be overwritten. Default `null` (use the
    : predefined layout for the two supported platforms). Throws with more
    : than one disk.

    bootMountOnDemand
    : `aarch64-linux` only (accepted and ignored on `x86_64-linux`, which
    : always mounts its ESP normally). `false` (default) mounts `FIRMWARE`
    : and `ESP` like any other filesystem. `true` mounts them ON DEMAND
    : (`noauto` + `x-systemd.automount` + a one-minute idle timeout), so
    : the FAT partitions are almost never mounted and a power cut cannot
    : leave a dirty one. The cost: a `switch-to-configuration` stops the
    : automount units and leaves them stopped until the next boot, and a
    : bootloader install in that window writes into the plain directory
    : under the mountpoint instead of onto the partition. The machine
    : then keeps booting the old kernel, and an auto-upgrade policy that
    : reboots for a kernel change reboots it again, forever. Must be a
    : `boolean`. Default `false`.

    legacyBoot
    : One argument, valid on both `aarch64-linux` and `x86_64-linux`, but
    : NOT one mechanism: on `aarch64-linux` it registers the `FIRMWARE`
    : partition in a hybrid MBR table, for a Raspberry-Pi-style bootrom
    : that cannot read GPT at all; on `x86_64-linux` it adds a raw `EF02`
    : partition for GRUB's BIOS+GPT boot embedding instead -- see the
    : PARTITIONS section above. Throws if combined with
    : `defineBootPartitions`, or on any other platform. Default `false`.

    keySourceCommand
    : Overrides where the encryption key comes from. Default `null` (use
    : the predefined per-platform source described under
    : `enableEncryption` above: `dmidecode` on `x86_64-linux`,
    : `/proc/cpuinfo`'s `Serial` on `aarch64-linux`). A string replaces
    : that dispatch entirely, on ANY platform: a POSIX-sh snippet (no
    : `[[`, no `$'...'` -- it also runs in `preCreateHook`, in an
    : arbitrary installer environment) that sets the shell variable `KEY` to the
    : key material. Use it to support a platform with no predefined
    : source, or to key the pool to something other than this function's
    : default choice. `enableEncryption = true` on a platform that is
    : neither `x86_64-linux` nor `aarch64-linux` throws unless this is
    : given -- there is no predefined source to fall back to.

    extraDatasets
    : An attribute set of additional zfs datasets, merged into the generated ones.
    : Keys are dataset paths relative to the pool root (like the generated
    : `ROOT/NixOS` or `HOME/<username>`), values are disko dataset definitions.
    : Parent datasets are not created implicitly -- declare them too.
    : Merged last, so it can also override a generated dataset.
    : Example: { "DATA" = { type = "zfs_fs"; options.mountpoint = "none"; };
    :            "DATA/media" = { type = "zfs_fs"; mountpoint = "/srv/media"; options.mountpoint = "legacy"; }; }

    usingDiskoZfs
    : Required -- `true` or `false`, whether your flake also imports
    : numtide/disko-zfs's NixOS module. No default: this function cannot
    : safely detect it (see the throw this triggers if left unset for
    : why), so you state it explicitly. When `true` and
    : `disko.zfs.enable = true`, adds the four properties disko-zfs must
    : never try to reconcile (`keylocation`, `encryption`, `keyformat`,
    : `nixos:*`) to `disko.zfs.settings.ignoredProperties`.
  */
  declareZfsRootDisk =
    {
      devicePath ? null,
      vdevs ? null,
      name ? null,
      hostname ? null,
      nameFn ? (n: "zroot-${n}"),
      enableEncryption ? true,
      keySourceCommand ? null,
      swapSize ? 32,
      useZfsForTmp ? true,
      listOfUsernames,
      defineBootPartitions ? null,
      legacyBoot ? false,
      bootMountOnDemand ? false,
      extraDatasets ? { },
      usingDiskoZfs ? null,
    }:
    # Returns a module function (valid in `imports`) so `pkgs` & `lib` come
    # from the module arguments instead of having to be passed in.
    {
      pkgs,
      lib,
      ...
    }:
    let
      hardwareKey = import ./internal/hardware-key.nix { inherit lib pkgs; };
      vdevsLib = import ./internal/vdevs.nix { inherit lib; };

      # No safe way to auto-detect whether the consumer's flake also
      # imports numtide/disko-zfs's NixOS module -- confirmed by direct
      # testing: checking `options` for it either throws "the option
      # `disko.zfs` does not exist" (regardless of the check's own result)
      # or recurses infinitely (forcing `options` this early in the
      # fixpoint loops back through this very function's own call site).
      # So the caller states it explicitly instead of this function
      # guessing.
      checkedUsingDiskoZfs =
        if usingDiskoZfs == null then
          throw "declareZfsRootDisk: `usingDiskoZfs` must be `true` or `false` -- set `true` if your flake also imports numtide/disko-zfs's NixOS module, `false` otherwise. There is no way for this function to detect that on its own (see the comment above this throw)."
        else
          usingDiskoZfs;

      # `hostname` is a deprecated alias for `name`: both naming the same
      # thing would silently pick one arbitrarily, so it throws instead.
      # `lib.warn` only fires on the accepted (one-argument) path.
      resolvedName =
        if name != null && hostname != null then
          throw "declareZfsRootDisk: both `name` and the deprecated `hostname` were given -- pass only `name` (see `hostname`'s Arguments entry)."
        else if name != null then
          name
        else if hostname != null then
          lib.warn "declareZfsRootDisk: the `hostname` argument is deprecated -- use `name` instead (and `nameFn` if you need a different pool-naming convention; the default `nameFn` already reproduces `zroot-${hostname}`)." hostname
        else
          throw "declareZfsRootDisk: either `name` or the deprecated `hostname` must be given.";

      zrootName = nameFn resolvedName;

      # THE key file path. The ZFS `keylocation` property and every writer
      # interpolate this one binding, so the location ZFS reads from and the
      # place the writers put the key cannot drift apart.
      keyFilePath = "/tmp/secrets/zpool.key";

      encryptionAttributes =
        if (lib.isBool enableEncryption) then
          (lib.optionalAttrs enableEncryption {
            encryption = "on";
            keyformat = "passphrase";
            keylocation = "file://${keyFilePath}";
          })
        else
          throw "The argument `enableEncryption` must be of type `boolean`";

      # The encryption key file is written in TWO places -- at pool
      # creation (preCreateHook) and at boot by the initrd's key-file
      # service. The writer itself, the junk-value validation, and the per-platform key
      # source dispatch are shared with declareZfsDataDisk (identical
      # scheme, deliberately unsalted -- see the THREAT MODEL section
      # above); see lib/disko/internal/hardware-key.nix.
      writeKeyFile = hardwareKey.writeKeyFile keyFilePath;

      # The load-key loop run by the initrd's key-loading service.
      loadKeysScript = ''
        zfs list -rHo name,keylocation,keystatus -t volume,filesystem | \
        while IFS="$(printf '\t')" read -r dataset keylocation keystatus; do
          if [ "$keystatus" != "unavailable" ]; then
            continue
          fi
          case "$keylocation" in
            none|prompt ) ;;
            # `|| echo`, never a bare failure: one dataset that cannot be
            # unlocked must not abort the loop and leave the REST locked
            # too. But say which one -- silently swallowing this is what
            # turned a wrong key into an unexplained sysroot.mount
            # timeout. Nothing prompts for it afterward (see
            # requestEncryptionCredentials below): this is the ONLY
            # attempt a `file://`-keyed dataset gets.
            * ) zfs load-key "$dataset" \
                  || echo "zfs-load-encryption-keys: could not load the key for $dataset (keylocation=$keylocation); it stays locked" >&2 ;;
          esac
        done
      '';

      checkedSwapSize =
        if (lib.isInt swapSize && swapSize >= 0) then
          swapSize
        else
          throw "The argument `swapSize` must be an integer >= 0 (GiB); 0 disables the SWAP partition";

      checkedKeySourceCommand = hardwareKey.checkedKeySourceCommand "declareZfsRootDisk" keySourceCommand;

      # Chooses where `KEY` comes from: `keySourceCommand` if given (ANY
      # platform, caller's own snippet, used verbatim); otherwise the
      # predefined per-platform source. `dmidecodeInvocation` -- the ONE
      # thing that still varies by SITE rather than by platform -- is
      # threaded in by each of the two call sites below rather than
      # hardcoded in the shared helper: preCreateHook runs in an arbitrary
      # live-installer environment and needs a `which`-guarded fallback to
      # `nix run`, while the systemd initrd's service relies on `extraBin`
      # staging `dmidecode` onto PATH -- collapsing these into one shared
      # string would either lose preCreateHook's fallback or hand the initrd
      # an invocation that cannot work there.
      keySourceFor =
        dmidecodeInvocation:
        hardwareKey.keySourceFor {
          functionName = "declareZfsRootDisk";
          inherit keySourceCommand dmidecodeInvocation;
        };

      # `legacyBoot` only means anything against the predefined per-platform
      # layout below -- a `defineBootPartitions` override replaces that
      # layout wholesale, so there is nothing for it to attach to. Checked
      # against the ARGUMENTS, not the final partitions attrset: this is
      # about which layout is in effect, not about probing what ended up
      # in it. The platform dispatch below reads it twice, independently,
      # for two unrelated purposes -- see the PARTITIONS section of this
      # function's doc comment.
      checkedLegacyBoot =
        if !(lib.isBool legacyBoot) then
          throw "The argument `legacyBoot` must be a `boolean`, but is a value of type `${builtins.typeOf legacyBoot}`"
        else if legacyBoot && defineBootPartitions != null then
          throw "declareZfsRootDisk: `legacyBoot = true` has no effect once `defineBootPartitions` replaces the predefined layout -- add the equivalent partition(s) to your own layout instead (see the PARTITIONS section of this function's doc comment)."
        else if
          legacyBoot
          && !(lib.elem pkgs.stdenv.hostPlatform.system [
            "aarch64-linux"
            "x86_64-linux"
          ])
        then
          throw "declareZfsRootDisk: `legacyBoot = true` is only meaningful for the aarch64-linux and x86_64-linux default layouts -- `${pkgs.stdenv.hostPlatform.system}` has no predefined boot partition(s) for it to extend."
        else
          legacyBoot;

      # Only the aarch64-linux layout has on-demand boot mounts to turn on;
      # x86_64-linux always mounts its ESP normally, so there the argument is
      # accepted and ignored rather than thrown on (a shared host config can
      # set it for every platform).
      checkedBootMountOnDemand =
        if !(lib.isBool bootMountOnDemand) then
          throw "The argument `bootMountOnDemand` must be a `boolean`, but is a value of type `${builtins.typeOf bootMountOnDemand}`"
        else
          bootMountOnDemand;
      onDemandBootMountOptions = lib.optionals checkedBootMountOnDemand [
        "noauto"
        "x-systemd.automount"
        "x-systemd.idle-timeout=1min"
      ];

      # See `extraDatasets` in the Arguments section above for the shape and
      # merge semantics; this just type-checks it.
      checkedExtraDatasets =
        if (lib.isAttrs extraDatasets) then
          extraDatasets
        else
          throw "The argument `extraDatasets` must be of type `attrset` (dataset path -> disko dataset definition)";

      /**
        Generate a zfs filesystem for a user

        # Example

        ```nix
        genZfsUserFolder "foo"
        =>
        { name = "HOME/foo"; value = { type = "zfs_fs"; ... }; }
        ```

        # Type

        ```
        genZfsUserFolder :: String | Attribute -> Attribute
        ```

        # Arguments

        userSetting
        : Takes a value of the `string` or `attribute` type.
        : The `string` element is: <USERNAME>.
        : The `attribute` element is: { username = "<USERNAME>"; mountpoint = "<MOUNTPOINT>"; }
      */
      genZfsUserFolder = (
        userSetting:
        let
          user =
            if (lib.isString userSetting) then
              { name = userSetting; }
            else if (lib.isAttrs userSetting && (lib.hasAttr "username" userSetting)) then
              # `mountpoint` is OPTIONAL -- the guard further down already
              # says so, but reading it unconditionally here made that guard
              # dead code and turned `{ username = "bar"; }` into a bare
              # "attribute 'mountpoint' missing" that named neither
              # listOfUsernames nor declareZfsRootDisk.
              {
                name = userSetting.username;
              }
              // lib.optionalAttrs (lib.hasAttr "mountpoint" userSetting) {
                inherit (userSetting) mountpoint;
              }
            else
              (throw "The element in `listOfUsernames` can either be a `string` or `attrset` ({ username = ...; mountpoint = ...; })");
          # `root` never gets a HOME dataset: NixOS always gives it
          # uid 0 (a platform invariant, not something read from THIS
          # host's config), so it is matched by NAME here rather than
          # by reading `config.users.users.root.uid` -- doing that
          # from inside a `disko.devices` option definition once
          # caused a genuine infinite recursion on a real host (not
          # the isolated eval-only test harness): `disko.devices`
          # reading `config.users.users` creates a cross-namespace
          # edge that, on that host, closed into a cycle through
          # NixOS's own networkd/resolved/iscsi-initiator modules.
          # A caller who wants some OTHER system account excluded
          # too simply leaves it out of `listOfUsernames` -- this
          # function does not auto-detect reserved uids beyond root.
        in
        if user.name == "root" then
          null
        else
          {
            name = "HOME/${user.name}";
            value = {
              type = "zfs_fs";
              options =
                (lib.optionalAttrs (lib.hasAttr "mountpoint" user) { inherit (user) mountpoint; })
                // encryptionAttributes;
              # By adding encryption attributes to the user folder filesystem,
              # it will make it possible to switch to use the password of the user as the passphrase.
            };
          }
      );

      # A bare `listOfUsernames = "foo"` -- the natural typo, since a lone
      # string is a legal ELEMENT -- otherwise reached forEach and produced
      # Nix's own "expected a list but found a string", which names neither
      # the argument nor this function and cannot be caught by tryEval.
      checkedListOfUsernames =
        if lib.isList listOfUsernames then
          listOfUsernames
        else
          throw "declareZfsRootDisk: `listOfUsernames` must be a list, but is a value of type `${builtins.typeOf listOfUsernames}`. A single user is still a list: `listOfUsernames = [ \"foo\" ];`.";

      # listToAttrs keeps the LAST entry for a repeated key, so two entries
      # for the same user -- with different mountpoints, say -- would have
      # silently collapsed into whichever came last. `genZfsUserFolder`
      # returns `null` for a system account, filtered out here.
      zfsUserFolders = lib.filter (e: e != null) (
        lib.lists.forEach checkedListOfUsernames genZfsUserFolder
      );
      duplicateUserDatasets =
        let
          names = map (e: e.name) zfsUserFolders;
        in
        lib.unique (lib.filter (n: lib.count (m: m == n) names > 1) names);
      zfsFilesystemsForUsers =
        if duplicateUserDatasets == [ ] then
          lib.listToAttrs zfsUserFolders
        else
          throw "declareZfsRootDisk: `listOfUsernames` names the same user more than once (${
            lib.concatStringsSep ", " (map (n: lib.removePrefix "HOME/" n) duplicateUserDatasets)
          }); only the last entry would have survived.";

      zrootGeneralDatasets = {
        "ROOT" = {
          type = "zfs_fs";
          options = {
            mountpoint = "none";
          };
        };
        "ROOT/NixOS" = {
          type = "zfs_fs";
          mountpoint = "/";
          options = {
            mountpoint = "legacy";
          };
        };
        "HOME" = {
          type = "zfs_fs";
          options = {
            mountpoint = "/home";
            canmount = "on";
          };
        };
        "VAR" = {
          type = "zfs_fs";
          mountpoint = "/var";
          options = {
            mountpoint = "legacy";
          };
        };
        "VAR/log" = {
          type = "zfs_fs";
          mountpoint = "/var/log";
          options = {
            mountpoint = "legacy";
          };
        };
        "NIX_STORE" = {
          type = "zfs_fs";
          mountpoint = "/nix/store";
          options = {
            mountpoint = "legacy";
          };
        };
      };

      tmpDataset = lib.optionalAttrs useZfsForTmp {
        "TMP" = {
          type = "zfs_fs";
          mountpoint = "/tmp";
          options = {
            mountpoint = "legacy";
            sync = "disabled";
            setuid = "off";
            devices = "off";
          };
        };
      };

      # The disks of the pool, in order. `devicePath` is the single-disk form
      # and keeps producing exactly what it always did: one disk named
      # `main` and a pool with no `mode`. `vdevs` is the multi-disk form
      # (same shape as declareZfsDataDisk's). The very first disk is ALSO
      # called `main` there, so its partition labels (`disk-main-ESP`, ...)
      # -- which fstab and the bootloader refer to -- do not change when a
      # one-disk host is later converted to a mirror; every other disk is
      # `vdev<i>-disk<j>`.
      vdevsWithDiskNames = lib.imap0 (
        i: v:
        v
        // {
          diskNames = lib.imap0 (
            j: _: if i == 0 && j == 0 then "main" else "vdev${toString i}-disk${toString j}"
          ) v.devicePaths;
        }
      ) (vdevsLib.checkVdevs "declareZfsRootDisk" vdevs);

      # `number` is 1-based and picks the disk's boot mountpoints (see
      # `bootMountpoint`).
      checkedDisks =
        let
          disks =
            if devicePath != null && vdevs != null then
              throw "declareZfsRootDisk: both `devicePath` and `vdevs` were given -- pass only one (`devicePath` for a single disk, `vdevs` for a mirror, raidz or several disks)."
            else if devicePath != null then
              [
                {
                  diskName = "main";
                  inherit devicePath;
                }
              ]
            else if vdevs != null then
              lib.concatMap (
                v:
                lib.zipListsWith (diskName: path: {
                  inherit diskName;
                  devicePath = path;
                }) v.diskNames v.devicePaths
              ) vdevsWithDiskNames
            else
              throw "declareZfsRootDisk: either `devicePath` (one disk) or `vdevs` (a mirror, raidz or several disks) must be given.";
        in
        # One definition cannot name the right mountpoint for each disk: its
        # `/boot` would be claimed once per disk.
        if lib.length disks > 1 && defineBootPartitions != null then
          throw "declareZfsRootDisk: `defineBootPartitions` cannot be combined with more than one disk -- it is a single set of partitions with fixed mountpoints, which every disk would repeat. Use the predefined boot layout (it gives each extra disk its own `/boot-<n>`), or declare one disk."
        else
          lib.imap1 (number: d: d // { inherit number; }) disks;

      # One disk's definition. Every disk gets the same layout, so the ZFS
      # partitions of a mirror or raidz are the same size.
      diskDefinitionFor =
        { devicePath, number, ... }:
        {
          device = devicePath;
          type = "disk";

          # Force-evaluates here, UNCONDITIONALLY of platform: the
          # `defineBootPartitions` branch below never itself references
          # `checkedLegacyBoot` (it replaces the layout wholesale,
          # ignoring the platform dispatch entirely), so
          # `legacyBoot = true` combined with `defineBootPartitions`
          # would otherwise never reach its own validation at all --
          # silently producing a config that looks fine but never had
          # the argument checked.
          content =
            builtins.seq checkedLegacyBoot {
              type = "gpt";

              partitions = {
                zfs = {
                  priority = 10;
                  content = {
                    type = "zfs";
                    pool = "${zrootName}";
                  };
                }
                // (
                  if checkedSwapSize == 0 then { size = "100%"; } else { end = "-${toString checkedSwapSize}G"; }
                );
              }
              // (lib.optionalAttrs (checkedSwapSize > 0) {
                SWAP = {
                  label = labelFor number "SWAP";
                  priority = 100;
                  size = "${toString checkedSwapSize}G";
                  content = {
                    type = "swap";
                    randomEncryption = true;
                  };
                };
              })
              // (
                # null -> platform dispatch below; attrset -> used as-is;
                # anything else used to be SILENTLY ignored (the platform
                # layout ran as if nothing had been passed)
                if defineBootPartitions != null && !(lib.isAttrs defineBootPartitions) then
                  throw "The argument `defineBootPartitions` must be `null` (use the predefined layout) or an attrset of partition definitions, but is a value of type `${builtins.typeOf defineBootPartitions}`"
                else if defineBootPartitions == { } then
                  throw "The argument `defineBootPartitions` is an empty attrset, which would replace the platform layout with NO boot partition. Pass `null` for the predefined platform layout, or a non-empty set of partition definitions."
                else if (lib.isAttrs defineBootPartitions) then
                  defineBootPartitions
                else if (pkgs.stdenv.hostPlatform.system == "x86_64-linux") then
                  {
                    # priority 2 unconditionally, whether or not EF02 below
                    # exists: a gap in the priority SEQUENCE (nothing at 1)
                    # is harmless -- disko only reads it as a sort key -- and
                    # this way ESP's own definition never has to change
                    # depending on `legacyBoot`. Verified this is
                    # not just inert in theory: the generated `_create`
                    # script (the actual sgdisk commands disko runs) is
                    # byte-for-byte identical whether ESP is priority 1 or 2,
                    # since its `start = "2MiB"` already pins its real
                    # position regardless of the priority number.
                    ESP = {
                      label = labelFor number "ESP";
                      priority = 2;
                      type = "EF00"; # GPT partition-type code for an EFI System Partition
                      start = "2MiB";
                      size = "2G";
                      content = {
                        type = "filesystem";
                        format = "vfat";
                        mountpoint = bootMountpoint number "";
                        mountOptions = [ "umask=0077" ] ++ extraBootMountOptions number;
                      };
                    };
                  }
                  # A raw, unformatted `EF02` partition for GRUB's own
                  # BIOS+GPT boot mechanism: `grub-install` finds it by type
                  # code and embeds its `core.img` directly into it (no
                  # filesystem, never mounted) -- distinct from, and
                  # unrelated to, the `hybrid`/`efiGptPartitionFirst`
                  # mechanism below. 1M matches disko's own
                  # `example/hybrid.nix`. Lands in the gap ESP's
                  # `start = "2MiB"` already leaves before it -- verified via
                  # disko's actual generated sgdisk commands, not just size
                  # arithmetic.
                  // (lib.optionalAttrs checkedLegacyBoot {
                    EF02 = {
                      label = labelFor number "EF02";
                      priority = 1;
                      type = "EF02";
                      size = "1M";
                    };
                  })
                else if (pkgs.stdenv.hostPlatform.system == "aarch64-linux") then
                  {
                    FIRMWARE = {
                      priority = 1;
                      label = labelFor number "FIRMWARE";

                      type = "0700"; # Microsoft basic data
                      # attributes = [
                      #   0 # Required Partition
                      # ];

                      start = "2MiB";
                      size = "2G";
                      content = {
                        type = "filesystem";
                        format = "vfat";
                        mountpoint = bootMountpoint number "/firmware";
                        mountOptions = [ "noatime" ] ++ onDemandBootMountOptions;
                      };
                    }
                    # disko's own native hybrid-MBR mechanism (sgdisk's `-h`
                    # flag under the hood): registers this GPT partition as
                    # ALSO an MBR table entry, type `0x0c` (FAT32 LBA) with
                    # the bootable/active flag set -- a Raspberry-Pi-style
                    # bootrom cannot read GPT at all and needs exactly this
                    # to find `config.txt`/`kernel.img`. `mbrBootableFlag =
                    # true` is deliberately hard-coded, NOT disko's own
                    # `example/hybrid-mbr.nix` (which uses `false`, for a
                    # Tow-Boot/UEFI chainloading setup, a different boot
                    # path): verified on real Raspberry Pi 3 hardware with
                    # the RPi's own plain firmware boot (no UEFI layer) that
                    # the flag must be SET for this exact scenario.
                    // (lib.optionalAttrs checkedLegacyBoot {
                      hybrid = {
                        mbrPartitionType = "0x0c";
                        mbrBootableFlag = true;
                      };
                    });

                    ESP = {
                      label = labelFor number "ESP";
                      priority = 2;
                      type = "EF00"; # GPT partition-type code for an EFI System Partition
                      # attributes = [
                      #   2 # Legacy BIOS Bootable, for U-Boot to find extlinux config
                      # ];
                      size = "2G";
                      content = {
                        type = "filesystem";
                        format = "vfat";
                        mountpoint = bootMountpoint number "";
                        mountOptions = [ "noatime" ] ++ onDemandBootMountOptions ++ [ "umask=0077" ];
                      };
                    };
                  }
                else
                  throw ''
                    Boot partitions are not defined.
                    Boot partitions are only pre-defined for `x86_64-linux` and `aarch64-linux`
                    systems, not for `${pkgs.stdenv.hostPlatform.system}`.
                    Use the argument `defineBootPartitions` to define boot partitions.
                  ''
              );
            }
            # `efiGptPartitionFirst = false` puts the 0xEE protective entry
            # AFTER the hybridized partition(s) in the MBR table instead of
            # disko's own default (before them) -- required for a
            # Raspberry-Pi-style bootrom, which only finds its boot
            # partition if it is the FIRST MBR entry. See the `hybrid`
            # block on FIRMWARE above for the rest of this mechanism. Only
            # meaningful on aarch64-linux: `legacyBoot` on x86_64-linux
            # never sets any partition's `.hybrid`, so this would be inert
            # there anyway, but gating on the platform too keeps this
            # option scoped to the mechanism it actually belongs to.
            // (lib.optionalAttrs (checkedLegacyBoot && pkgs.stdenv.hostPlatform.system == "aarch64-linux") {
              efiGptPartitionFirst = false;
            });
        };

      # Only the multi-disk form names a topology; the single-disk form
      # leaves `mode` unset exactly as it always did. `type = "topology"` is
      # required, see declareZfsDataDisk.
      poolTopology = lib.optionalAttrs (vdevs != null) {
        mode.topology = {
          type = "topology";
          vdev = map (v: {
            mode = vdevsLib.diskoModeFor v.mode;
            members = v.diskNames;
          }) vdevsWithDiskNames;
        };
      };

      # A GPT partition label is how fstab and swap find a partition
      # (/dev/disk/by-partlabel/<label>), so it must be unique across disks:
      # with two `ESP`s, /boot and /boot-2 resolve to whichever udev saw
      # last. Disk 1 keeps the bare label it always had.
      labelFor = number: base: if number == 1 then base else "${base}-${toString number}";

      # Disk 1 keeps `/boot`; disk N gets `/boot-N`, so every disk carries
      # its own bootable copy the bootloader can be installed on.
      bootMountpoint =
        number: sub: if number == 1 then "/boot${sub}" else "/boot-${toString number}${sub}";
      # With more than one disk, any of them may be the one that died, so no
      # ESP may stop the machine booting: a missing mandatory mount drops
      # systemd to the emergency shell, which is exactly the failure a mirror
      # is there to survive (confirmed in a VM booting with only the second
      # disk). A single disk keeps its mandatory /boot.
      extraBootMountOptions =
        _number:
        lib.optionals (lib.length checkedDisks > 1) [
          "nofail"
          "x-systemd.device-timeout=10s"
        ];

      # What puts a bootloader on every ESP, so the machine boots from any
      # surviving disk. Only for more than one disk: the single-disk form
      # adds nothing. It acts only for a bootloader that is enabled, and
      # needs the host's config for that, hence a nested module.
      mirrorBootModule =
        { config, pkgs, ... }:
        let
          grub = config.boot.loader.grub;
          primary = lib.head checkedDisks;
          others = lib.tail checkedDisks;
          pathOf = d: bootMountpoint d.number "";
        in
        {
          _file = ./declare-zfs-root-disk.nix;

          # GRUB mirrors natively. UEFI writes no MBR ("nodev"); BIOS
          # installs onto each disk. nixpkgs adds the /boot entry itself
          # whenever the host sets `grub.devices`, so then only the other
          # disks are added -- both would install to /boot twice.
          boot.loader.grub.mirroredBoots = lib.mkIf grub.enable (
            map (d: {
              path = pathOf d;
              efiSysMountPoint = pathOf d;
              devices = if grub.efiSupport then [ "nodev" ] else [ d.devicePath ];
            }) (lib.optional (grub.devices == [ ]) primary ++ others)
          );

          # systemd-boot installs to one ESP only; copy it to the others.
          boot.loader.systemd-boot.extraInstallCommands = lib.mkIf config.boot.loader.systemd-boot.enable ''
            ${
              lib.getExe (import ./internal/sync-boot-script.nix { inherit pkgs; })
            } ${pathOf primary} ${lib.escapeShellArgs (map pathOf others)}
          '';
        };

    in
    {
      # Attributes this file in error messages, instead of whichever
      # configuration.nix called the function.
      _file = ./declare-zfs-root-disk.nix;

      imports =
        lib.optional checkedUsingDiskoZfs ./internal/disko-zfs-ignored-properties.nix
        ++ lib.optional (lib.length checkedDisks > 1) mirrorBootModule;

      boot = {
        supportedFilesystems = [ "zfs" ];

        zfs = {
          devNodes = lib.mkDefault "/dev/disk/by-partuuid";
          forceImportRoot = lib.mkDefault true;

          # NOT NixOS's own default (true): that's a blanket boot-time
          # prompt for anything locked, which is redundant here --
          # loadKeysScript above already makes the one non-interactive
          # attempt any `file://`-keyed dataset gets -- and actively wrong
          # for a consumer's PAM-unlocked (login-time) dataset, which
          # shouldn't also get a boot prompt.
          #
          # Plain `[ ]`, not `lib.mkDefault [ ]`: a consumer's own plain
          # `requestEncryptionCredentials = [ "pool/ds" ]` concatenates
          # with ours for free; `lib.mkDefault` on THEIR side would not
          # (NixOS only concatenates same-priority list defs, and plain
          # always outranks mkDefault) -- add datasets here as a plain
          # list, not via mkDefault.
          requestEncryptionCredentials = [ ];
        };

        tmp = {
          useTmpfs = lib.mkDefault (!useZfsForTmp);
          cleanOnBoot = lib.mkDefault useZfsForTmp;
        };
      };

      # encryption keys via initrd services
      boot.initrd.systemd = lib.mkIf enableEncryption {
        # Only staged when it will actually be used: unconditionally
        # bundling `dmidecode` would force building/embedding a binary
        # that is useless on aarch64-linux (no DMI/SMBIOS on ARM SBCs at
        # all) into every such initrd.
        extraBin = lib.optionalAttrs (
          checkedKeySourceCommand == null && pkgs.stdenv.hostPlatform.system == "x86_64-linux"
        ) { dmidecode = "${pkgs.dmidecode}/bin/dmidecode"; };

        services."zfs-key-file-setup-${zrootName}" =
          let
            ks = keySourceFor ''
              KEY="$(dmidecode --string system-uuid | tr -d '\n')"
            '';
          in
          {
            description = "Create ZFS encryption key file from the machine's hardware identity";
            unitConfig.DefaultDependencies = false;
            wantedBy = [ "zfs-import-${zrootName}.service" ];
            before = [ "zfs-import-${zrootName}.service" ];
            after = [ "systemd-modules-load.service" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            script = ''
              ${ks.script}
              ${writeKeyFile ks.junkPatterns}
            '';
          };

        services."zfs-load-encryption-keys-${zrootName}" = {
          description = "Load ZFS encryption keys for all datasets";
          unitConfig.DefaultDependencies = false;
          wantedBy = [
            "zfs-import.target"
            "sysroot.mount"
          ];
          after = [
            "zfs-key-file-setup-${zrootName}.service"
            "zfs-import-${zrootName}.service"
          ];
          before = [
            "zfs-import.target"
            "sysroot.mount"
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = loadKeysScript;
        };
      };

      security.pam.zfs = lib.mkIf enableEncryption {
        enable = true;
        homes = lib.mkDefault "${zrootName}/HOME";
      };

      services.zfs.autoScrub.enable = lib.mkDefault true;
      services.zfs.trim.enable = lib.mkDefault true;

      systemd.services.systemd-journal-flush.after = [
        "zfs-import.target"
        "zfs-mount.service"
      ];

      disko.devices = {
        disk = lib.listToAttrs (
          map (d: {
            name = d.diskName;
            value = diskDefinitionFor d;
          }) checkedDisks
        );

        zpool = {
          "${zrootName}" = poolTopology // {
            type = "zpool";

            # Workaround: cannot import 'zroot': I/O error in disko tests
            options = {
              cachefile = "none";
              ashift = "12";
              #           compatibility = "grub2";
            };

            rootFsOptions = {
              compression = "lz4";
              # "posixacl" is a valid alias for this ZFS property, but `zfs
              # get` always reports the canonical name ("posix") back
              # regardless -- declaring the alias instead of the canonical
              # form made disko-zfs's plain string diff never converge
              # (confirmed live: `zfs set acltype=posixacl` succeeds, then
              # the very next dry-activate proposes the identical command
              # again, forever).
              acltype = "posix";
              xattr = "sa";
              atime = "off";
              mountpoint = "none";
              canmount = "off";
            }
            // encryptionAttributes;

            datasets = zrootGeneralDatasets // zfsFilesystemsForUsers // tmpDataset // checkedExtraDatasets;

            preCreateHook = lib.optionalString enableEncryption (
              let
                ks = keySourceFor ''
                  ${hardwareKey.liveInstallerDmidecodeInvocation}
                '';
              in
              ''
                ${ks.script}
                ${writeKeyFile ks.junkPatterns}
              ''
            );

            postMountHook = ''
              # First mount after "/" is mounted (doing installation)
              if [[ "$(zfs get -H -o value mounted ${zrootName}/ROOT/NixOS)" == "yes" ]]; then
                # Mount all datasets which are not set to (mountpoint=) legacy or none and are not already mounted
                zfs list -H -o name,mountpoint,mounted,canmount | awk '$2 != "legacy" && $2 != "none" && $3 != "yes" && $4 == "on" {print $1}' | xargs --no-run-if-empty -n 1 -t zfs mount -vR
              fi
            '';
          };
        };
      };

    };
}
