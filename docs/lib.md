# Library reference

Generated from the doc comments in `lib/` -- do not edit by hand;
run `nix run .#gen-docs` after changing a doc comment. New to the
builders? Start with the
[getting-started guide](getting-started.md).

## Contents

- [attrsets](#attrsets)
  - [`lib.attrsets.recursiveMerge`](#libattrsetsrecursivemerge)
- [disko](#disko)
  - [`lib.disko.declareZfsDataDisk`](#libdiskodeclarezfsdatadisk)
  - [`lib.disko.declareZfsRootDisk`](#libdiskodeclarezfsrootdisk)
- [imports](#imports)
  - [`lib.imports.discoverPatches`](#libimportsdiscoverpatches)
  - [`lib.imports.importIfNix`](#libimportsimportifnix)
  - [`lib.imports.importIfNixOr`](#libimportsimportifnixor)
  - [`lib.imports.readIfPlain`](#libimportsreadifplain)
  - [`lib.imports.readIfPlainOr`](#libimportsreadifplainor)
- [nixos](#nixos)
  - [`lib.nixos.buildConfigurations`](#libnixosbuildconfigurations)
  - [`lib.nixos.buildHomeConfigurations`](#libnixosbuildhomeconfigurations)
  - [`lib.nixos.buildNixosConfigurations`](#libnixosbuildnixosconfigurations)
  - [`lib.nixos.checksForConfigurations`](#libnixoschecksforconfigurations)
  - [`lib.nixos.discoverUserRegistry`](#libnixosdiscoveruserregistry)
  - [`lib.nixos.homeManagerAutoUpgradeModule`](#libnixoshomemanagerautoupgrademodule)
  - [`lib.nixos.homeManagerBootstrapModule`](#libnixoshomemanagerbootstrapmodule)
  - [`lib.nixos.mkHomeConfiguration`](#libnixosmkhomeconfiguration)
  - [`lib.nixos.mkNixosSystem`](#libnixosmknixossystem)
  - [`lib.nixos.normalUserModule`](#libnixosnormalusermodule)
  - [`lib.nixos.systemAutoUpgradeModule`](#libnixossystemautoupgrademodule)
  - [`lib.nixos.systemGarbageCollectModule`](#libnixossystemgarbagecollectmodule)
- [strings](#strings)
  - [`lib.strings.stringToTitle`](#libstringsstringtotitle)
  - [`lib.strings.renderMustache`](#libstringsrendermustache)
- [systemd](#systemd)
  - [`lib.systemd.detachedRun`](#libsystemddetachedrun)
  - [`lib.systemd.interceptingWrapper`](#libsystemdinterceptingwrapper)

# attrsets


## `lib.attrsets.recursiveMerge`

Recursively merge a list of attribute sets.

Merge strategy:
- Single value: use as-is
- All lists: concatenate and deduplicate
- All attrsets: recursively merge
- Mixed types: last value wins (rightmost)

Note that list deduplication only fires when a key occurs in TWO or
more of the merged sets: a key occurring in a single set is taken
verbatim, duplicates inside its list included.

### Type
```
recursiveMerge :: [AttrSet] -> AttrSet
```

### Arguments
- **attrList**
  List of attribute sets to merge

### Example
```nix
recursiveMerge [
  { a = 1; b = { x = 1; }; c = [ 1 2 ]; }
  { a = 2; b = { y = 2; }; c = [ 2 3 ]; }
]
=> { a = 2; b = { x = 1; y = 2; }; c = [ 1 2 3 ]; }

recursiveMerge [
  { users = { alice = { shell = "bash"; }; }; }
  { users = { bob = { shell = "zsh"; }; }; }
]
=> { users = { alice = { shell = "bash"; }; bob = { shell = "zsh"; }; }; }

recursiveMerge [
  { tags = [ "web" "prod" ]; }
  { tags = [ "prod" "critical" ]; }
]
=> { tags = [ "web" "prod" "critical" ]; }
```


---

# disko


## `lib.disko.declareZfsDataDisk`

Declare a non-root ZFS data pool as a NixOS module: one or more disks,
partitioned and assigned to one pool -- `nameFn name` (default
`zdata-<name>`) -- with a configurable vdev topology (single disks,
mirrors, or raidz, mixed freely within one pool), a single `DATA`
dataset mounted at `poolMountpoint`, and optional encryption keyed to
the machine's hardware identity, exactly like `declareZfsRootDisk`.
(See that function's own doc comment for the shared hardware-identity
scheme and its THREAT MODEL -- both functions use the identical,
deliberately unsalted derivation.)

Prerequisites: same as `declareZfsRootDisk` -- the disko NixOS module
imported, and `networking.hostId` set. Unlike the root disk, this pool
is NOT required for the system to boot at all: it is imported during
regular (post-initrd) boot via `boot.zfs.extraPools`, which this
function wires up itself, alongside `boot.zfs.forceImportAll = true`.
NixOS's own `zfs-import-<pool>.service` already performs the actual
key-load automatically for any locked dataset whose `keylocation` is
a file (`boot.zfs.requestEncryptionCredentials` defaults to `true`),
so this function only needs to make sure a valid key FILE exists
before that unit runs -- it does not reimplement key-loading itself.

THREAT MODEL: identical to `declareZfsRootDisk` -- see that function's
doc comment. One data-pool-specific addition: a pool built from
multiple `vdevs` is only as resilient as its WEAKEST vdev -- ZFS
requires every top-level vdev to stay healthy for the pool to stay
importable at all, so mixing e.g. a small mirror and a large raidz1 in
one pool means the pool's overall failure risk is the SUM of each
vdev's own risk, not just whichever vdev happens to hold the data you
care about.

KEY MIGRATION: `keyFilePath` names where the encryption key should
ultimately live (e.g. a sops-managed secret), but pool CREATION always
uses the ephemeral default (`/run/zfs-data-disk-secrets/zpool.key`,
hardware-derived, regenerated every boot) regardless of what
`keyFilePath` is set to --
the pool must be creatable during an unattended install (e.g.
`nixos-anywhere`), before any secrets machinery necessarily exists on
the target machine. Once `keyFilePath` names something other than
that ephemeral default AND a real file exists there (e.g. sops has
since been provisioned), the NEXT boot migrates the pool onto it
permanently: `zfs change-key` adopts that file's content as the
pool's real key and repoints `keylocation` at it. From then on the
pool no longer depends on the hardware-derived key at all. Migration
is idempotent -- it reads the pool's OWN live `keylocation` property
each boot, not a separate stamp, so there is nothing to fall out of
sync with reality. Leaving `keyFilePath` at its default never
migrates: the pool stays on the ephemeral hardware-derived key
indefinitely, exactly like `declareZfsRootDisk`.

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
imports = [
  (extLib.declareZfsDataDisk {
    name = "bulk";
    vdevs = [
      {
        mode = "mirror";
        devicePaths = [
          "/dev/disk/by-id/ata-bulk-1"
          "/dev/disk/by-id/ata-bulk-2"
        ];
      }
    ];
    enableEncryption = true;
    usingDiskoZfs = false;
  })
];
```

### Type

```
declareZfsDataDisk :: Attribute -> Module
```

### Arguments

- **name**
  Names the pool: `nameFn name` (default `zdata-<name>`).

- **nameFn**
  Formats `name` into the pool name. Default `name: "zdata-${name}"`.

- **vdevs**
  A list of `{ mode ? null; devicePaths; }` vdev groups, each becoming
  one real ZFS vdev in the pool. `mode = null` means an independent,
  unmirrored single disk -- it requires EXACTLY one `devicePaths`
  entry (list N disks as N separate `mode = null` entries instead of
  one entry with N paths; ZFS has no "grouped stripe" vdev type, and
  `null` with more than one path would silently produce N independent
  vdevs anyway -- this function makes that explicit instead).
  `mode = "mirror"` (or `"raidz"`/`"raidz1"`) needs at least 2;
  `"raidz2"` needs at least 3; `"raidz3"` needs at least 4 -- disko
  itself does not enforce these minimums, so this function throws
  instead of letting a too-small raidz surface as an opaque `zpool
  create` failure. Multiple vdevs of DIFFERENT modes in one `vdevs`
  list are allowed (ZFS permits it), though see the THREAT MODEL
  paragraph above for why that is not necessarily a good idea.

- **enableEncryption**
  Whether the pool should be encrypted. Default `true`. See the KEY
  MIGRATION paragraph above and `keyFilePath`/`keySourceCommand`
  below.

- **keyFilePath**
  Default `"/run/zfs-data-disk-secrets/zpool.key"` -- deliberately NOT
  `declareZfsRootDisk`'s own `/tmp/secrets/zpool.key`: that path is
  safe for root only because root's key-write and key-load both
  happen inside the initrd's own throwaway `/tmp`, before
  `switch_root`. This function's key-write and NixOS's own automatic
  key-load happen in the REAL, post-switch_root system, where `/tmp`
  may itself be a real ZFS mount (e.g. a host with `useZfsForTmp =
  true` on its root disk) that mounts later in boot than this
  function's key-writer runs -- confirmed on a real deployment: the
  key file was written, then silently shadowed once the real `/tmp`
  mounted on top of it, so `zfs-import-<pool>.service`'s own
  automatic key-load found nothing there. `/run` is always tmpfs,
  mounted essentially at the start of boot, so it carries no such
  race regardless of the host's own `/tmp` configuration. Leaving
  `keyFilePath` unset never migrates (see KEY MIGRATION above): the
  pool stays on the ephemeral hardware-derived key at that exact path
  forever. Set it to a real, persistent path (e.g. a sops secret) to
  migrate onto it once that file exists. This function is entirely
  secrets-manager-agnostic -- it never reads sops or anything else
  itself, `keyFilePath` is just a path it compares against and, once
  migrated, hands to `zfs change-key`.

- **keySourceCommand**
  Overrides where the EPHEMERAL default key comes from (the
  hardware-identity dispatch `declareZfsRootDisk` also uses:
  `dmidecode` on x86_64-linux, `/proc/cpuinfo`'s `Serial` on
  aarch64-linux). Default `null` (use that predefined dispatch). Has
  no effect on a key already migrated to `keyFilePath` -- see KEY
  MIGRATION above.

- **poolMountpoint**
  Where the pool's single `DATA` dataset mounts. Default `"/data"`.
  `null` gives `DATA` no mountpoint at all (`options.mountpoint =
  "none";`) -- a pure parent for datasets you add via `extraDatasets`,
  the same idiom `declareZfsRootDisk`'s own `ROOT` dataset uses.

- **extraDatasets**
  Identical mechanism to `declareZfsRootDisk`'s own `extraDatasets`:
  an attribute set of additional zfs datasets, merged in last (so it
  can also override `DATA` itself). Parent datasets are not created
  implicitly -- declare them too.

- **usingDiskoZfs**
  Identical to `declareZfsRootDisk`'s own `usingDiskoZfs` -- required,
  no default, see its doc entry.




## `lib.disko.declareZfsRootDisk`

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

### Example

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

### Type

```
declareZfsRootDisk :: Attribute -> Module
```

### Arguments

- **devicePath**
  The absolute path to the device. The single-disk form; give either
  this or `vdevs`, not both.

- **vdevs**
  A list of `{ mode ? null; devicePaths; }` vdev groups, for a pool of
  several disks. Identical to `declareZfsDataDisk`'s `vdevs` -- see its
  Arguments entry for the modes and the minimum number of devices each
  needs -- and checked by the same code. See MIRRORS AND OTHER
  MULTI-DISK POOLS above for the boot partitions this adds.

- **name**
  Names the pool: `nameFn name` (default `zroot-<name>`). Typically
  the hostname, but this function never reads `config.networking.hostName`
  itself -- pass whatever identifies this host's root pool.

- **nameFn**
  Formats `name` into the pool name. Default `name: "zroot-${name}"`.
  Override it to use a different naming convention.

- **hostname**
  DEPRECATED alias for `name` -- use `name` (and `nameFn`, if you need
  a different pool-naming convention) instead. Still accepted, with a
  warning, for existing callers; throws if both `name` and `hostname`
  are given.

- **enableEncryption**
  Whether the pool should be encrypted. Default `true`.
  The key is derived from the machine's hardware identity: on
  `x86_64-linux`, `dmidecode --string system-uuid`; on
  `aarch64-linux`, the `Serial` field of `/proc/cpuinfo`. Record the
  relevant one off-machine; see the THREAT MODEL and RECOVERY
  paragraphs above for what this protects against and what a
  hardware swap costs. See `keySourceCommand` below to use a
  different source, or to support another platform.

- **swapSize**
  Set the size (in GiB, gibibytes -- 1024^3 bytes) of the SWAP
  partition. Default is `32`.
  Set it to `0` to disable having a SWAP partition. With `vdevs` this is
  per disk.

- **useZfsForTmp**
  Select if `/tmp` should be a zfs dataset with
  `sync=disabled`, `setuid=off` and `devices=off` or
  if it should be `tmpfs`. Default `true` (zfs dataset).

- **listOfUsernames**
  A list of `string` or `attribute` element (may be mixed).
  The `string` element is: <USERNAME>.
  The `attribute` element is: { username = "<USERNAME>"; mountpoint = "<MOUNTPOINT>"; }
  `root` never gets a `HOME/root` dataset even if listed -- matched
  by NAME, not by reading its uid from `config.users.users` (that
  cross-namespace read, from inside a `disko.devices` option
  definition, once caused a genuine infinite recursion on a real
  host). To exclude any OTHER system/service account, simply leave
  it out of this list -- there is no uid-based auto-detection
  beyond `root`. To force a `HOME/root` dataset anyway, add it
  directly via `extraDatasets` instead.

- **defineBootPartitions**
  Defines boot partitions for systems that are not `x86_64-linux` or `aarch64-linux`,
  or when boot partitions must be overwritten. Default `null` (use the
  predefined layout for the two supported platforms). Throws with more
  than one disk.

- **bootMountOnDemand**
  `aarch64-linux` only (accepted and ignored on `x86_64-linux`, which
  always mounts its ESP normally). `false` (default) mounts `FIRMWARE`
  and `ESP` like any other filesystem. `true` mounts them ON DEMAND
  (`noauto` + `x-systemd.automount` + a one-minute idle timeout), so
  the FAT partitions are almost never mounted and a power cut cannot
  leave a dirty one. The cost: a `switch-to-configuration` stops the
  automount units and leaves them stopped until the next boot, and a
  bootloader install in that window writes into the plain directory
  under the mountpoint instead of onto the partition. The machine
  then keeps booting the old kernel, and an auto-upgrade policy that
  reboots for a kernel change reboots it again, forever. Must be a
  `boolean`. Default `false`.

- **legacyBoot**
  One argument, valid on both `aarch64-linux` and `x86_64-linux`, but
  NOT one mechanism: on `aarch64-linux` it registers the `FIRMWARE`
  partition in a hybrid MBR table, for a Raspberry-Pi-style bootrom
  that cannot read GPT at all; on `x86_64-linux` it adds a raw `EF02`
  partition for GRUB's BIOS+GPT boot embedding instead -- see the
  PARTITIONS section above. Throws if combined with
  `defineBootPartitions`, or on any other platform. Default `false`.

- **keySourceCommand**
  Overrides where the encryption key comes from. Default `null` (use
  the predefined per-platform source described under
  `enableEncryption` above: `dmidecode` on `x86_64-linux`,
  `/proc/cpuinfo`'s `Serial` on `aarch64-linux`). A string replaces
  that dispatch entirely, on ANY platform: a POSIX-sh snippet (no
  `[[`, no `$'...'` -- it also runs in `preCreateHook`, in an
  arbitrary installer environment) that sets the shell variable `KEY` to the
  key material. Use it to support a platform with no predefined
  source, or to key the pool to something other than this function's
  default choice. `enableEncryption = true` on a platform that is
  neither `x86_64-linux` nor `aarch64-linux` throws unless this is
  given -- there is no predefined source to fall back to.

- **extraDatasets**
  An attribute set of additional zfs datasets, merged into the generated ones.
  Keys are dataset paths relative to the pool root (like the generated
  `ROOT/NixOS` or `HOME/<username>`), values are disko dataset definitions.
  Parent datasets are not created implicitly -- declare them too.
  Merged last, so it can also override a generated dataset.
  Example: { "DATA" = { type = "zfs_fs"; options.mountpoint = "none"; };
             "DATA/media" = { type = "zfs_fs"; mountpoint = "/srv/media"; options.mountpoint = "legacy"; }; }

- **usingDiskoZfs**
  Required -- `true` or `false`, whether your flake also imports
  numtide/disko-zfs's NixOS module. No default: this function cannot
  safely detect it (see the throw this triggers if left unset for
  why), so you state it explicitly. When `true` and
  `disko.zfs.enable = true`, adds the four properties disko-zfs must
  never try to reconcile (`keylocation`, `encryption`, `keyformat`,
  `nixos:*`) to `disko.zfs.settings.ignoredProperties`.


---

# imports


## `lib.imports.discoverPatches`

Auto-discover a directory of nixpkgs patches, classified by filename,
for the builders' `patches` argument (fed to `pkgs.applyPatches` --
see `mkNixosSystem`'s doc comment). Returns a plain list.

You will usually NOT call this directly: a `patches` list element
that is a directory auto-expands through it already (see
`mkNixosSystem`'s `patches` argument) -- `patches = [ ./patches ];`
is enough, mixed with explicit `.patch` paths or derivations if
wanted. Call it yourself only for something the builder's own
expansion cannot do, e.g. filtering the discovered list before use:
`patches = builtins.filter keep (discoverPatches pkgs ./patches);`.

| Filename                                  | Effect |
| ------------------------------------------ | ------ |
| `<name>.patch`                             | A local unified-diff patch, used as-is. |
| `<name>.nix`                               | A REMOTE patch: the file must evaluate to a function `pkgs: <derivation>` -- the common form is `pkgs.fetchpatch { url = ...; hash = ...; }` against an upstream PR's `.diff` URL. Called with `pkgs`, and the resulting derivation is used as the patch. |
| anything ending in `.disabled`             | Ignored, no warning -- e.g. `<name>.patch.disabled` or `<name>.nix.disabled` keeps a known-good copy around without deleting it or applying it. |
| `*.md`                                     | Ignored, no warning -- documentation (a README explaining the convention, say). |
| anything else                              | Ignored, WITH an evaluation warning naming the exact file -- a skipped file is never a silent mystery. |

A stray subdirectory, or a symlink to one, is treated the same as an
unrecognized filename: warned and skipped. A symlink to a REGULAR file
is resolved and classified by what it points at, same rule as
`importIfNixOr`/`readIfPlainOr` -- so a symlinked `.patch`/`.nix` file
is picked up like its target. A DANGLING symlink is not specially
detected (Nix has no cheap, non-crashing way to tell "broken link"
apart from "links to a regular file" -- see the code comment on
`resolvedType`): it is treated as regular and only fails once the
patch is actually used, as a plain Nix error naming the missing path
rather than a warning naming the symlink.

Applied in LEXICOGRAPHIC filename order (`builtins.attrNames`'s own
sort over `readDir`'s entries) -- `.patch` and `.nix` entries
interleave by name, so prefix filenames with `10-`, `50-`, `99-`,
etc. when application order matters.

A missing directory is NOT an error: it is treated the same as an
empty one (`[ ]`) -- a repo with no patches at all should not need to
create an empty directory just to call this.

### Example

```nix
# the usual way -- no call needed, the builder expands the directory itself
patches = [ ./patches ];

# calling it directly, only needed for something the builder's own
# expansion cannot do, e.g. filtering:
# extLib = inputs.nixpkgs-lib-extensions.lib
patches = builtins.filter (p: builtins.baseNameOf (toString p) != "flaky.patch") (
  extLib.discoverPatches pkgs ./patches
);
```

```
patches/
  10-foundational.patch
  50-feature.nix              # pkgs: pkgs.fetchpatch { url = ...; hash = ...; }
  99-cleanup.patch.disabled   # ignored
  README.md                  # ignored
  notes.txt                  # WARNS: unrecognized filename
```

### Type

```
discoverPatches :: pkgs -> Path -> [ Path | Derivation ]
```

### Arguments

- **pkgs**
  The package set passed to each `.nix` remote-patch file (`import file pkgs`).

- **dir**
  The directory to scan. Non-existent is treated as empty, not an error.




## `lib.imports.importIfNix`

Import a path only when it contains valid, importable Nix; otherwise
return `{ }` (a harmless no-op module) with a warning naming the
reason. Exactly `importIfNixOr` with the default fixed to `{ }` -- see
that function for the full semantics; use it directly to provide your
own fallback value.

Because the fallback is always the plain attrset `{ }`, this function
is for module-shaped or plain-attrset content only -- fine for
`imports = [ (extLib.importIfNix builderPkgs ./private.nix) ]`, where
the module system applies whatever comes back either way. If `path` is
expected to be a FUNCTION you call yourself, `{ }` is not callable and
that call throws on the fallback branch; use `importIfNixOr` instead,
with a `default` shaped to match.

### Example

```nix
# CI-safe secrets: locally imported, an encrypted blob on CI becomes
# { }. `extLib` and `builderPkgs` are both specialArgs this library's
# builders provide; inside an `imports` list use `builderPkgs`, never
# the `pkgs` module argument (see the `pkgs` argument below).
{ extLib, builderPkgs, ... }:
{
  imports = [
    (extLib.importIfNix builderPkgs ./private.nix)
  ];
}

# elsewhere -- outside an imports list, any package set will do
# extLib = inputs.nixpkgs-lib-extensions.lib
# warns: unsupported extension
extLib.importIfNix pkgs ./README.md
=> { }
# warns: does not exist
extLib.importIfNix pkgs ./missing.nix
=> { }
# some-dir has a default.nix
extLib.importIfNix pkgs ./some-dir
=> <the imported value>
```

### Type

```
importIfNix :: pkgs -> Path -> Any | { }
```

### Arguments

- **pkgs**
  A package set used to build the validity probe (IFD). In an
  `imports` list it must not be the `pkgs` module argument; modules
  reached through this library's builders get `builderPkgs` for
  exactly that -- see `importIfNixOr`'s `pkgs` argument for the
  mechanism and for what to pass when you are not using them.

- **path**
  The path (or absolute path string) to inspect and maybe import.




## `lib.imports.importIfNixOr`

Import a path only when it contains valid, importable Nix; otherwise
return `default` instead of aborting evaluation. `importIfNix` is the
same function with the default fixed to `{ }`.

The import is BARE -- `import path`, nothing applied. Dropped into a
NixOS/home-manager module's `imports` list, that is exactly what you
want: if `path`'s content is a module FUNCTION
(`{ config, pkgs, lib, ... }: { ... }`), the module system applies it
itself and already supplies `config`/`pkgs`/`lib` plus any specialArgs
the builders wire in (`inputs`, `extLib`, `rootPath`, `builderPkgs`) -- no extra
plumbing needed here. Calling the RESULT yourself instead (outside a
module context) needs `default` to match the shape `path` is expected
to have -- see `default` below.

Made for setups where secret files are encrypted in the remote repo
(e.g. via git-crypt -- see `readIfPlainOr`'s doc comment for what it
does to a checkout without the decryption key): locally `private.nix`
is plain Nix and gets imported;
on a CI checkout the same path is an encrypted blob, which fails the
validity probe and becomes the (non-secret) default -- so the same
configuration evaluates in both places.

Accepted: a regular file with the `.nix` suffix whose content parses as
Nix, or a directory whose `default.nix` does. Symlinks are followed
and classified by what they resolve to (a link to a valid `.nix` file
imports like its target). A DANGLING link is NOT handled:
`builtins.pathExists` returns true for one, so it passes the guard
and then aborts evaluation, uncatchably, when the path is realized --
see `discoverPatches` for why Nix cannot detect one. Everything else
yields `default` WITH an evaluation warning naming the reason (missing
path, unsupported file extension, directory without default.nix, or
content that is not valid Nix) -- a skipped import is never a silent
mystery.
When scanning directories, filter names by the `.nix` suffix first so
intentionally skipped files do not warn.

Content validity cannot be checked in pure evaluation, so the probe
runs `nix-instantiate --parse` in a small derivation --
import-from-derivation, built during evaluation on the evaluating
machine (`preferLocalBuild`, no substitution) and cached per file
content. IFD is REQUIRED for any call that REACHES the probe -- an
existing `.nix` file, or a directory with a `default.nix` -- and such
a call fails under `--no-allow-import-from-derivation` (the builders'
`patches` argument shares this constraint). The cheap guards run
first, so a missing path or an unsupported extension still returns
the default there, warning as usual.

All three pure-eval escape routes were tried against upstream Nix
2.34.8 and every one aborts past `builtins.tryEval`, which catches
only `throw`/`assert`: `import` of an unparseable file, `import` of
ciphertext, and `readFile` of it (`error: the contents of the file
... cannot be represented as a Nix string`). Of the 118 builtins Nix
exposes, `readFile` is the only one that reads content and it refuses
those bytes; `hashFile` reads any bytes but returns only a whole-file
digest, and nothing offers a byte-range read. So the verdict needs a
process, a process needs a derivation, and a derivation needs a
package set -- which is where the `pkgs` argument below comes from,
and why `builderPkgs` has to exist at all.

Determinate Nix (a fork -- upstream's tree has no wasm anywhere) has
`builtins.wasm`, whose `read_file` host function is documented as
handling exactly the files `builtins.readFile` refuses: the check
could run during evaluation with no derivation, no package set and no
`builderPkgs`, the module supplied as inline text (`wat`) rather than
a committed binary. Unused here because it sits behind the
`wasm-builtin` experimental feature on a fork this library's
consumers do not run, so the IFD path has to stay anyway -- and while
`readIfPlainOr`'s magic-byte test ports over directly, THIS function's
parse verdict would need a Nix parser compiled to WASM.
Feature-detecting `builtins ? wasm` could bypass the probe where
available -- it could never replace it.

Only an actual parse REJECTION counts as invalid content: when
nix-instantiate fails for any other reason (a crash, a killed
process), the function THROWS instead of quietly returning `default`
-- that is a broken probe, not an encrypted file. If the probe
derivation itself fails to build, evaluation aborts with that build
error (IFD cannot continue past it). And the verdict comes from the
`pkgs.nix` parser rather than the evaluating Nix, so a parser-version
skew between the two can (rarely) let a file pass the probe and still
fail the actual `import`, or reject what the evaluator would accept.

### Example

```nix
# in a module reached through this library's builders -- `extLib` and
# `builderPkgs` are both specialArgs they provide
{ extLib, builderPkgs, ... }:
{
  imports = [ (extLib.importIfNix builderPkgs ./private.nix) ];
}
# locally (key present)   => ./private.nix is imported as a module
# on CI (still encrypted) => { } (warns)
```

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
# outside a module, where any package set will do:
extLib.importIfNixOr pkgs ./private.nix {
  tester = 1212;
}
# locally  => <the imported value>
# on CI    => { tester = 1212; } (warns)
```

### Type

```
importIfNixOr :: pkgs -> Path -> Any -> Any
```

### Arguments

- **pkgs**
  A package set used to build the validity probe (IFD).
  Inside an `imports` list, this must NOT be the `pkgs` module
  argument. The probe has to be BUILT to decide what gets imported,
  building it forces the package set, and the module argument resolves
  through the very config fixed point the imports list is being
  assembled for -- "infinite recursion encountered", which the module
  system diagnoses as "you probably reference `config` in `imports`".
  Modules reached through this library's builders get `builderPkgs`
  for exactly this: the set the builder hands to the module system,
  with its `overlays` and nixpkgs `patches` applied, reached without
  going through `config`. (A module-level `nixpkgs.overlays` composes
  onto `pkgs` and not onto this, so the two are not always equal --
  for a parse probe that difference does not matter.) A hand-rolled
  `import inputs.nixpkgs { ... }` at the call site also escapes the
  recursion, but probes with a nixpkgs the host is not built from.
  Anywhere OTHER than an `imports` list -- an option value in a module
  body, or a plain expression outside the module system -- the ordinary
  `pkgs` is fine.

- **path**
  The path (or absolute path string) to inspect and maybe import.

- **default**
  The value returned (with a warning) when `path` is not importable.
  If you plan to CALL the resolved value yourself (rather than let a
  module system apply it), give `default` the SAME shape as what a
  valid `path` would produce -- e.g. a function of the same arity --
  so applying arguments works the same way whether the valid or the
  fallback branch fired. Mismatched shapes only fail on the fallback
  path, so this can look fine locally and break only on CI, where the
  encrypted file actually takes that branch.




## `lib.imports.readIfPlain`

Read a path as plain text only when it is not still git-crypt
ciphertext; otherwise return `""` with a warning naming the reason.
Exactly `readIfPlainOr` with the default fixed to `""` -- see that
function for the full semantics; use it directly to provide your own
fallback value (e.g. when an empty string is itself a meaningful,
ambiguous result).

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
# CI-safe secrets: locally read, an
# encrypted blob on CI becomes ""
services.foo.apiToken = extLib.readIfPlain pkgs ./token.txt;
```

### Type

```
readIfPlain :: pkgs -> Path -> String
```

### Arguments

- **pkgs**
  A package set used to build the header-check probe (IFD). The
  ordinary `pkgs` module argument is fine: this returns a string, so
  its callers are option values in a module body, never `imports`
  entries -- see `importIfNixOr`'s `pkgs` argument for that case.

- **path**
  The path (or absolute path string) to inspect and maybe read.




## `lib.imports.readIfPlainOr`

Read a path as plain text, but only when it is NOT still git-crypt
ciphertext; otherwise return `default` instead of aborting evaluation.
`readIfPlain` is the same function with the default fixed to `""`.

Companion to `importIfNixOr`/`importIfNix` for files that are not Nix
-- a plain secret, token, or config value protected by git-crypt
(which encrypts individual files in a git repo transparently -- a
checkout without the decryption key sees raw ciphertext instead of
the file's real content). Locally (key present) git-crypt's smudge
filter has already replaced the working-tree file with real
plaintext, and this returns it as a string. On a checkout without the
key, the working-tree file is still git-crypt's raw ciphertext --
`builtins.readFile` on that would likely THROW (its bytes are not
valid UTF-8) rather than return usable garbage, so the ciphertext is
detected BEFORE ever calling `readFile` on it.

Detection does not depend on the plaintext's content being valid Nix
(there may be none to parse): a git-crypt-encrypted file always
begins with the same fixed 10-byte header (a NUL byte, `GITCRYPT`,
another NUL byte), whatever the plaintext underneath actually is.
That header is checked byte-for-byte in a small derivation
(import-from-derivation, `preferLocalBuild`) -- IFD, like
`importIfNixOr`'s parse probe, just testing a fixed magic value
instead of running a Nix parser. Being only a magic-value test, this
is the one of the two that a pure in-evaluation byte read would
replace outright; see `importIfNixOr`'s own discussion of why no such
read exists in upstream Nix and what would provide one.

Accepted: a regular file whose first bytes are not that header.
Symlinks are followed and classified by what they resolve to (a link
to such a file reads like its target). A DANGLING link is NOT
handled: `builtins.pathExists` returns true for one, so it passes the
guard and then aborts evaluation, uncatchably, when the path is
realized -- see `discoverPatches` for why Nix cannot detect one.

Everything else -- a missing path, a directory, or genuine git-crypt
ciphertext -- yields `default` WITH an evaluation warning naming the
reason, so a skipped read is never a silent mystery.

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
extLib.readIfPlainOr pkgs ./api-token.txt ""
# locally (key present)    => "sk-abc123...\n"
# on CI (still encrypted)  => "" (warns)
```

### Type

```
readIfPlainOr :: pkgs -> Path -> String -> String
```

### Arguments

- **pkgs**
  A package set used to build the header-check probe (IFD).
  The ordinary `pkgs` module argument is fine here: this function
  returns a STRING, so its callers are option values in a module body,
  never `imports` entries -- the one place forcing `pkgs` recurses.
  See `importIfNixOr`'s `pkgs` argument for that case.

- **path**
  The path (or absolute path string) to inspect and maybe read.

- **default**
  The value returned (with a warning) when `path` is still
  git-crypt ciphertext, missing, or not a regular file.


---

# nixos


## `lib.nixos.buildConfigurations`

Build a whole flake's `nixosConfigurations` AND `homeConfigurations`
from ONE hosts attrset, in one call — the entry point most consuming
flakes want.

`buildNixosConfigurations` and the home half produce the
two halves separately and are still available; this function is the
two of them over a single shared plan. Prefer it, for two reasons
beyond brevity:

- The login bootstrap NEEDS both halves. A user in `loginHomes` has
  their home activated on first login from
  `<loginFlakeRef>#<user>@<host>`, so a flake that exports only
  `nixosConfigurations` fails at RUNTIME, on that user's first login,
  with "flake ... does not provide attribute homeConfigurations...".
  Producing both together removes the possibility.
- One plan means one evaluation context. Calling both build functions
  by hand computes the expensive host-independent core twice from the
  same `_defaults` (Nix memoises `import <path>`, never its
  application), so a fleet pays for two full nixpkgs evaluations.

Laziness makes producing both free: a flake output nobody forces is
never evaluated, so a setup with no login users pays nothing for the
`homeConfigurations` half.

A host-less home's `system` (no `users/<u>/hosts/<h>/` directory to
take one from) resolves from `users/<u>/_defaults.nix`, else this
hosts attrset's own `_defaults.system`, else building it throws
rather than guessing; a `"<user>@<host>"` home's `system` is the
declared host's, and a user file disagreeing with it throws too,
naming both -- see `mkNixosSystem`'s own reference for the full
mechanism and what else such a file may set.

### Example

```nix
# a complete flake outputs function:
# extLib = inputs.nixpkgs-lib-extensions.lib
outputs =
  { nixpkgs-lib-extensions, ... }@inputs:
  nixpkgs-lib-extensions.lib.buildConfigurations {
    _defaults = {
      inherit inputs;
      system = "x86_64-linux";
      loginHomes = [ "alice" ];
    };
    laptop = { };
    server = { users = [ ]; };
  };
=>
{
  nixosConfigurations = { laptop = <nixosSystem>; server = <nixosSystem>; };
  homeConfigurations = { alice = <homeManagerConfiguration>; };
}
```

### Type

```
buildConfigurations ::
  { <hostname> = Attribute; }
  -> { nixosConfigurations = { <hostname> = NixosSystem; };
       homeConfigurations = { "<user>" | "<user>@<hostname>" = HomeManagerConfiguration; }; }
```

### Arguments

- **hosts**
  The same attrset `buildNixosConfigurations` accepts — same
  allowlists, same `_defaults`/`_groups` semantics. See there for the
  full key reference. (`buildHomeConfigurations` does NOT take this
  shape: it is a flat argument set and rejects `_defaults`.)




## `lib.nixos.buildHomeConfigurations`

Build the home-manager configurations of every user in the `users/`
tree, in one call: a FLAT argument set (no `hosts` attrset, no
`_defaults`), keyed by user.

Two shapes of key come out, and a user can produce both:

- `"<user>"` -- the host-less home, built from that user's own
  `users/<user>/` files. Usable on any machine, including one this
  flake has never heard of.
- `"<user>@<host>"` -- one per `users/<user>/hosts/<host>/` override
  directory, that home with the override merged on top.

Every user with a `home.nix` gets an output; `loginHomes` does not
gate this (it selects which homes a NixOS system leaves to the login
bootstrap instead of building in, which is a `mkNixosSystem`
concern). Outputs are lazy, so ones nobody builds cost nothing.

A FLAT argument set means one `system` for the whole call -- fine
when every home targets the same architecture, but a host-less home
(the first bullet above) has no `hosts/<h>/` directory to take one
from otherwise. `users/<user>/_defaults.nix` (and its
`users/<user>/hosts/<h>/_defaults.nix` companion) exists for exactly
that: a per-user override of `system` and a handful of other
home-scoped arguments, read from the tree instead of the call. See
`mkNixosSystem`'s own reference for the full list of what it may set
and how the two files layer.

This is the entry point for a home-manager-only flake. Because it has
no declared host list, it discovers the host dimension from the tree
alone -- so it emits `"<user>@<host>"` for EVERY override directory
found, including hosts no NixOS system in your flake declares. Use
`buildConfigurations` when you build systems too: it plans the hosts
once and emits homes only for hosts that plan declares.

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
# with users/alice/home.nix, users/frank/home.nix and
# users/frank/hosts/laptop/home.nix on disk:
extLib.buildHomeConfigurations {
  inherit inputs system;
}
=>
{ "alice"        = <homeManagerConfiguration>;   # usable anywhere
  "frank"        = <homeManagerConfiguration>;   # ditto
  "frank@laptop" = <homeManagerConfiguration>; } # + the laptop override
```

### Type

```
buildHomeConfigurations ::
  Attribute -> { "<user>" | "<user>@<hostname>" = HomeManagerConfiguration; }
```

### Arguments

- **(arguments)**
  The same flat argument set `mkHomeConfiguration` takes. `username`
  is rejected -- this builds every user in the tree, not one -- while
  `hostname` is accepted and ignored, since each home's host comes
  from the tree. In
  practice: `inputs`, `system`, and any of `rootPath`/`loginFlakeRef`
  (where to read the tree), `homeModules`, `specialArgs`, `overlays`,
  `nixpkgsConfig`, `traceDiscoveredUsers`, ... -- validated against
  the same allowlist, so a typo throws.




## `lib.nixos.buildNixosConfigurations`

Build several NixOS systems in one call: applies
`mkNixosSystem` to every value of `hosts`, with the
attribute key as the hostname. The result has the same keys, so it can
be assigned to a flake's `nixosConfigurations` output directly.
Duplicate hostnames are impossible by construction (attrset keys are
unique); an entry that also sets a *conflicting* inner `hostname`
throws.

The reserved key `_defaults` (never a hostname -- a hostname cannot
START with `_`) provides arguments for every host. Merging is
per-argument and a host entry wins entirely: no deep-merging of lists
or attrsets. For "shared base plus per-host extras" put the addition in
that host's `extra` slot instead -- ONE rule for every argument: a bare
key REPLACES the default, `extra.<key>` ADDS to it (lists concatenate,
attrsets merge with `extra` winning a conflict).

EXCEPT for the users-tree-DISCOVERY role of `rootPath`, `loginFlakeRef`
and `traceDiscoveredUsers`: the whole plan scans the tree ONCE, from
`_defaults`' values of these three ALONE (a `_groups` entry's values
are NOT consulted either), and shares that single result across every
host -- a host's own override of any of them still merges normally
into its arguments (so it still reaches, say, the `hosts/<hostname>.nix`
lookup or the login-bootstrap's own target, unaffected), but has NO
effect on which users/`configuration.nix`/`home.nix` are discovered
for it, or on whether the discovery trace prints. A host needing a
genuinely DIFFERENT tree needs `mkNixosSystem` called directly for
it instead -- a plan cannot give two hosts two different trees.

A second reserved key, `_groups`, holds OPTIONAL per-group defaults: a
host declaring `group = "<name>";` receives `_groups.<name>` merged
BETWEEN `_defaults` and its own entry, later layers winning per
argument. Each group entry takes the same argument names as
`_defaults` plus an `extra` slot that ADDS to the `_defaults` values
(same rule as a host's `extra`); it cannot set `group` itself -- its
attribute name IS the group. When `_groups` is present, every host's
`group` must name one of its entries (unknown names throw); without
`_groups`, `group` is a free-form classification.

Users are declared by the `users/` directory tree (see
`mkNixosSystem`'s own `users` argument), not by an attrset here; a
host's `users` key only SELECTS which of them apply to it.

### Example

```nix
# in your flake:
# extLib = inputs.nixpkgs-lib-extensions.lib
nixosConfigurations = extLib.buildNixosConfigurations {
  _defaults = {
    inherit inputs system;
    modules = [ ./common/base.nix ];
  };
  # each host's config is found by convention:
  # ./hosts/<hostname>.nix or
  # ./hosts/<hostname>/configuration.nix
  laptop = {
    # ADDS to _defaults.modules instead of replacing it
    extra.modules = [ ./common/laptop-extras.nix ];
  };
  server = {
    # none of the users/ tree applies to this host
    users = [ ];
  };
};
=>
{ laptop = <nixosSystem>; server = <nixosSystem>; }
```

### Type

```
buildNixosConfigurations ::
  { <hostname> = Attribute; } -> { <hostname> = NixosSystem; }
```

### Arguments

- **hosts**
  Attribute set mapping hostnames to `mkNixosSystem`
  argument sets. The key provides `hostname`, so entries do not set
  it themselves. Host entry keys are checked against the same
  allowlist as `_defaults` plus the per-host-only keys (`extra`, and a
  redundant `hostname` equal to the attribute key); anything else
  throws, so typos and leftover arguments fail loudly. `extra` accepts
  the same argument names, and its keys are checked the same way.

- **_defaults**
  Optional reserved entry of `hosts` (never a hostname): arguments
  merged under every host entry, the host winning per argument. Can
  provide a default for every `mkNixosSystem` argument
  except the per-host ones:
  
  - `inputs`
  - `system`
  - `nixpkgs`
  - `rootPath`
  - `modules`
  - `userModule`
  - `users` (which of the users/ tree apply to this host;
    omitted = all of them, `[ ]` = none)
  - `loginHomes`
  - `homeModules` (the CONSUMER's modules for BOTH mechanisms:
    system-managed homes here, and login-managed homes too when
    this same hosts attrset goes through `buildConfigurations`.
    Not the same as a SOURCE flake's own builder-level
    `homeModules`, which a consumer never receives -- see
    docs/getting-started.md, "Writing a home.nix that works in
    every mechanism")
  - `loginFlakeRef`
  - `loginReactivate`
  - `sourceOverlayMode`
  - `homeAutoUpgrade` (keep standalone homes current on a timer; see
    `homeManagerAutoUpgradeModule`. Ignored by this builder, which
    produces no STANDALONE homes; applies through
    `buildConfigurations`)
  - `homeAutoUpgradeFlakeRef` (the LIVE ref that timer tracks -- always
    explicit; `loginFlakeRef` is never reused for it, see
    `homeManagerAutoUpgradeModule`)
  - `homeAutoUpgradeAcceptFlakeConfig` (apply that flake's
    `nixConfig` on each run; off by default)
  - `systemAutoUpgrade` (keep the HOST current on a timer, and own
    its reboot policy; see `systemAutoUpgradeModule`)
  - `systemAutoUpgradeFlakeRef` (the LIVE ref that timer tracks --
    always explicit, for the same reason its home twin is)
  - `systemAutoUpgradeAcceptFlakeConfig` (apply that flake's
    `nixConfig` on each run, as root; off by default)
  - `systemGarbageCollect` (prune stale system generations on a
    timer; see `systemGarbageCollectModule`. OFF by default, unlike
    the auto-upgrade arguments)
  - `traceDiscoveredUsers`
  - `wrapHomeManagerSwitch`
  - `tags`
  - `group` (also selects the host's `_groups` layer)
  - `hostFolder`
  - `patches`
  - `overlays`
  - `allowedUnfreePackages`
  - `permittedInsecurePackages`
  - `nixpkgsConfig`
  - `specialArgs`
  - `homeManager`
  - `inputContributions`
  
  This list is an enforced ALLOWLIST: any other key throws, so typos
  (`homeConfiguration`, ...) fail loudly instead of being dropped
  silently. `hostname` (it comes from each attribute key) and `extra`
  (per-host only) get their own explanatory errors.

- **_groups**
  Optional reserved entry of `hosts` (never a hostname): per-group
  argument sets, applied between `_defaults` and the host entries
  that declare the matching `group` -- see the description above.




## `lib.nixos.checksForConfigurations`

Turn built configurations into a flake `checks` output, so that
"does the whole fleet still evaluate and build" is one command
(`nix flake check`) rather than a habit.

Takes what `buildConfigurations` returns and produces the per-system
attrset a flake's `checks` expects. Both halves default to empty, so
one alone is fine -- see the `configurations` argument for wrapping
a single-purpose builder's bare output.

Two things it does that a hand-written `mapAttrs` over
`nixosConfigurations` reliably gets wrong:

- **It buckets by each derivation's OWN system.** The obvious version
  writes `checks.x86_64-linux = mapAttrs ... nixosConfigurations;`,
  which files an aarch64 host's `toplevel` under the x86_64 name.
  Nothing catches that: `nix flake check` on an x86_64 machine then
  reports a check it cannot have run. The system is read from
  `drv.system`, which every derivation carries, so a mixed fleet
  lands in the right buckets without being told what they are.
- **It knows the two halves build differently.** A host builds
  through `config.system.build.toplevel`, a home through
  `activationPackage`. That asymmetry is the other half of what gets
  copy-pasted wrong.

Names are prefixed `nixos-` and `home-`, which also makes a
collision impossible: two hosts or two homes cannot share a name
(they are attrset keys), and a host can never collide with a home.

Laziness still applies: a check nobody forces is never built, so
adding this costs nothing until something asks for it.

### Example

```nix
# in a flake's outputs, alongside the configurations themselves
let
  configurations = extLib.buildConfigurations {
    _defaults = {
      inherit inputs;
      system = "x86_64-linux";
    };
    laptop = { };
  };
in
configurations
// {
  checks = extLib.checksForConfigurations configurations;
}
=>
{
  checks.x86_64-linux = {
    nixos-laptop = <toplevel>;
    home-alice = <activationPackage>;
  };
}
```

### Type

```
checksForConfigurations ::
  { nixosConfigurations = { <hostname> = NixosSystem; };
    homeConfigurations = { <name> = HomeManagerConfiguration; }; }
  -> { <system> = { "nixos-<hostname>" | "home-<name>" = Derivation; }; }
```

### Arguments

- **configurations**
  An attrset with `nixosConfigurations` and/or `homeConfigurations`.
  Both default to `{ }`, so `buildConfigurations`' output can be
  passed as-is and either half may be absent. The single-purpose
  builders return a BARE attrset of configurations rather than one
  under either key, so wrap theirs:
  `checksForConfigurations { inherit nixosConfigurations; }`.
  Passing such an output directly matches neither key and yields no
  checks; because that leaves `checks` gating nothing while
  `nix flake check` still passes, it WARNS (naming the stray keys)
  rather than failing quietly. An empty result warns either way.




## `lib.nixos.discoverUserRegistry`

Scan a `users/` directory into `{ <username> = <directory>; }`: one
entry per subdirectory that looks like a user. This is how every
builder learns who exists, so you will usually NOT call it directly
-- `mkNixosSystem` and friends scan `rootPath` (or `loginFlakeRef`)
themselves. Call it yourself only for something convention cannot
do: scanning a differently-named directory, or filtering/extending
the result before use
(`discoverUserRegistry dir // { extra = ./local-user; }`). The
attrset it returns is what the rest of these docs call the users
tree; the "registry" in the name is historical.

| Entry in `dir`                                          | Effect |
| -------------------------------------------------------- | ------ |
| subdirectory with `home.nix` and/or `configuration.nix`   | becomes `<name> = <path>;` |
| subdirectory with only a `hosts/` subdirectory            | also a user -- one who exists only on the hosts named there |
| subdirectory with neither file AND no `hosts/`            | ignored, WITH a warning naming the directory -- a scan guessed wrong, so it degrades to a warning rather than a throw |
| a dotfile or dot-directory (`.gitkeep`, `.git`, ...)      | ignored, no warning |
| anything else (a plain file, `README.md`, ...)            | ignored, no warning -- only a directory could ever be a user, so a stray file is not a mistake worth flagging |

A `users/<u>/_defaults.nix` sitting alongside those files is not one
of the two that qualifies a directory here, and this function never
reads it -- it is a per-user builder-argument override, consulted
only by `buildHomeConfigurations`/`buildConfigurations` when they
build that user's home, not by this scan. See `mkNixosSystem`'s own
reference for what it does.

A symlink is resolved and classified by what it points at, same rule as
`discoverPatches`/`importIfNixOr`. A missing `dir` is not an error: it
is treated the same as an empty one (`{ }`) -- most flakes have no
`users/` directory at all. Likewise if `dir` cannot be read under pure
evaluation at all (`mkNixosSystem`'s auto-discovery -- see its own doc
comment -- calls this on whatever `loginFlakeRef`/`inputs.self` happens
to be, even for a caller who never set either up for this).

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
extLib.discoverUserRegistry (inputs.home-manager-config + "/users")
=> { dennis = <path to .../users/dennis>; root = <path to .../users/root>; }
```

### Type

```
discoverUserRegistry :: Path -> Attribute
```

### Arguments

- **dir**
  The users directory to scan. Non-existent is treated as empty, not an error.




## `lib.nixos.homeManagerAutoUpgradeModule`

A home-manager module that keeps a STANDALONE home current: a systemd
user timer re-runs `home-manager switch` against a LIVE flake
reference on a schedule, resolving `"<user>@<hostname>"` vs
`"<user>"` freshly on every run.

The builders inject this into every standalone home they produce, so
a consumer normally sets the `homeAutoUpgrade`/`homeAutoUpgradeFlakeRef`
ARGUMENTS on `buildHomeConfigurations`/`buildConfigurations`/
`mkHomeConfiguration` rather than calling this directly; everything
else is configured through the `services.homeManagerAutoUpgrade.*`
options this declares (which is also where credentials go, since a
`home.nix` has `config.sops.secrets.*` in scope and a flake's
argument list does not).

Deliberately the mirror image of `homeManagerBootstrapModule`, not a
replacement for it: that one provisions a home ONCE at first login
from a PINNED ref, resolving the attribute at EVALUATION time
(`attrFor`) so a wrong guess fails the build. This one tracks a ref
whose outputs may change after the system was built, so its
resolution has to happen at RUN time -- a build-time answer would go
stale the moment a `hosts/<hostname>/` directory is added.

Only ever active for a STANDALONE home. A system-managed home (built
into a NixOS system via home-manager's NixOS module) already switches
with `nixos-rebuild`; running `home-manager switch` against it on a
timer would create a second, competing generation lineage over one
profile. The builders still inject this module there so the options
exist -- one `users/<user>/home.nix` is evaluated by BOTH mechanisms,
and an option that vanished on one of them would break the other --
but it produces no unit, and warns if asked to.

### Example

```nix
# in a user's home.nix -- the flake ref itself normally comes from
# the builder argument, so what is left here is the credential:
services.homeManagerAutoUpgrade = {
  gitCredentialsFile = config.sops.secrets."hm-auto-upgrade/git-credentials".path;
  schedule = "daily";
};
```

### Type

```
homeManagerAutoUpgradeModule :: Attribute -> Module
```

### Arguments

- **enable**
  The `enable` option's DEFAULT -- what the builder's `homeAutoUpgrade`
  argument feeds in. A definition in the consumer's own `home.nix`
  beats it, as any definition beats any default. Default `true`.

- **flakeRef**
  The `flakeRef` option's default -- the builder's
  `homeAutoUpgradeFlakeRef`. `null` warns at evaluation time when
  `enable` is on. Default `null`.
  
  Deliberately NOT defaulted from `loginFlakeRef`, though it usually
  names the same repository: a flake INPUT is an immutable
  `/nix/store` path, so switching to it repeatedly could never pick
  up a new commit, and the one shape that IS live -- a bare string --
  cannot be scanned for users at evaluation time, so a home built
  that way does not exist to carry a timer. No configuration exists
  in which such a fallback both fires and is useful.

- **acceptFlakeConfig**
  The `acceptFlakeConfig` option's default -- the builder's
  `homeAutoUpgradeAcceptFlakeConfig`. Default `false`.

- **flakeNixConfig**
  The `nixConfig` of the flake being built, which the "ignored
  nixConfig" warning inspects. The builders read it from
  `inputs.self`'s `flake.nix`. Default `{ }` (never warns).

- **homeManagerPackage**
  The home-manager CLI to run. Defaults to `pkgs.home-manager` when
  `null`, which is right for a standalone caller; the builders pass
  the package from the flake's own home-manager input so the timer
  runs the same version the home was built with.

- **systemManaged**
  Declare the options but never produce a unit -- what the builders
  pass on the system-managed path. Also flips `enable`'s default to
  `false`, so the "not supported here" warning fires only for someone
  who explicitly asked for it. Default `false`.




## `lib.nixos.homeManagerBootstrapModule`

A NixOS module that provisions each user's standalone home-manager profile on
login, via a systemd *user* service that runs `home-manager switch` in the
background (so login is never hard-blocked). First-login-only by default.

`mkNixosSystem` includes this module automatically when it
has `loginHomes`, so it normally does not need to be wired up by hand —
direct use is for custom setups that build their NixOS systems some
other way. It is driven by a resolved users tree (`{ <username> =
<directory>; }` -- note this is the RESOLVED tree, unlike
`mkNixosSystem`'s `users`, which is a list of names to select)
filtered by `loginHomes` but is otherwise independent of
the builders. Self-gating: when no login user matches, the home-manager
input is missing or the flake reference is unset, the module is empty.

### Example

```nix
# Only needed when NOT using mkNixosSystem:
# extLib = inputs.nixpkgs-lib-extensions.lib
{
  imports = [
    (extLib.homeManagerBootstrapModule {
      inherit inputs;
      hostname = "laptop";
      system   = "x86_64-linux";
      users = { alice = ./users/alice; };
      loginHomes = [ "alice" ];
    })
  ];
}
```

See
[The bootstrap without the builders](getting-started.md#the-bootstrap-without-the-builders)
for a complete standalone flake, including what this module does
NOT do compared to the builder setup.

### Type

```
homeManagerBootstrapModule :: Attribute -> Module
```

### Arguments

- **inputs**
  The flake's `inputs` set (home-manager detected by capability; `self` used
  as the default flake reference).

- **hostname**
  The host name. Used to look for a `<user>@<hostname>` output (and
  falling back to a bare `<user>` one) when resolving what to
  activate -- see `loginFlakeRef`.

- **system**
  The system double, e.g. `"x86_64-linux"`.

- **users**
  The users tree (`{ <username> = <directory>; }`, as `mkNixosSystem`
  resolves it). Default `{ }`.

- **loginHomes**
  The usernames whose homes are login-managed; only these are
  bootstrapped (and only when the users tree gives them a `home.nix`
  on this host). Default `[ ]` (module is empty).

- **loginFlakeRef**
  Flake reference for `home-manager switch --flake <ref>#<user>@<host>`;
  the flake at this reference must export a matching
  `homeConfigurations."<user>@<host>"` or `."<user>"` output. Which
  one is used is decided at EVALUATION time by looking at that
  flake's actual outputs: the host-suffixed name wins when present,
  else the bare one, and a flake that exports `homeConfigurations`
  holding neither throws during evaluation. Two cases cannot be
  introspected and keep the `<user>@<host>` form: a flake-ref
  STRING, and a flake exporting no `homeConfigurations` at all. The default
  `inputs.self` is the immutable store copy of your flake the system
  was built from (homes match the last `nixos-rebuild`); use a mutable
  reference like `"/etc/nixos"` to build homes from a live checkout.
  This module always resolves against ONE flake shared by every
  login-managed user -- unlike `mkNixosSystem`'s own `loginFlakeRef`
  (which also selects account/`configuration.nix` sources and accepts
  a LIST of them), a list value here THROWS if any login-managed user
  actually needs resolving: there is no per-user tree to pick from at
  this level.
  Default `inputs.self`.

- **loginReactivate**
  When to re-activate on a login AFTER the first. One of:
  
  `"never"` (default) -- presence of the stamp alone is enough to
  skip; "first login" means once ever for a given user, full stop.
  This is what stops a system rebuild from silently reverting a home
  the user had since switched to by hand: the default `loginFlakeRef`
  (`inputs.self`) gets a brand-new store path on every
  `nixos-rebuild switch` regardless of whether home.nix changed at
  all (including from this library's own `systemAutoUpgradeModule`
  running unattended), so comparing stamp content made an ordinary
  rebuild indistinguishable from "re-provision this user."
  
  `"on-target-change"` -- re-activate whenever the resolved
  `loginFlakeRef`/attribute differs from the last recorded
  activation -- the behavior this module used to have
  unconditionally. Honest caveat: it reacts to any change in that
  resolved STRING, not specifically a deliberate migration to a
  different source, so it also re-triggers on routine, unrelated
  rebuilds for anyone who opts into it.
  
  `"every-login"` -- re-activate on every single login, ignoring the
  stamp entirely.

- **homeManager**
  Explicit home-manager input, bypassing capability detection.
  Default `null` (detect).




## `lib.nixos.mkHomeConfiguration`

Build ONE user's standalone home-manager configuration for one host —
the single-user primitive underneath `buildHomeConfigurations`, which
calls it for every user in the tree. Use it directly
to export an individual home:

```nix
homeConfigurations."alice@laptop" =
  extLib.mkHomeConfiguration {
    inherit inputs system;
    hostname = "laptop";
    username = "alice";
  };
```

The user's `home.nix` files come from the users tree: their own
`users/<user>/home.nix`, plus `users/<user>/hosts/<host>/home.nix`
merged on top when a `hostname` is given and that directory exists.
Companion `configuration.nix`
files are ignored here — they are system configuration, imported by
`mkNixosSystem`. Shares the package set, `specialArgs`
and auto-collected home-manager modules with the other builders (it
accepts the same shared options). The home-manager input is detected
by capability (its `lib` exposes `homeManagerConfiguration`),
regardless of the input's name.

Throws when no home-manager input exists or the user has no matching
`home.nix` on this host — a single requested home that cannot be
built is an error, not an empty result.

`users/<user>/_defaults.nix` is NOT consulted here: this builder
already takes `system`/`hostname` explicitly from the caller, so
there is nothing to resolve. It exists for
`buildHomeConfigurations`/`buildConfigurations`, which build every
user's home from one shared argument set and need a per-user
override to do otherwise -- see `mkNixosSystem`'s own reference for
the full mechanism.

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
extLib.mkHomeConfiguration {
  inherit inputs;
  hostname = "laptop";
  system   = "x86_64-linux";
  username = "alice";
  # built from users/alice/home.nix, plus
  # users/alice/hosts/laptop/home.nix merged on top if it exists.
  # Omit `hostname` for the host-less home instead.
}
=>
<homeManagerConfiguration for alice@laptop>
```

### Type

```
mkHomeConfiguration :: Attribute -> HomeManagerConfiguration
```

### Arguments

- **inputs**
  The flake's `inputs` set. The home-manager input is detected by capability.

- **hostname**
  The host name the home is built for -- it selects the
  `users/<username>/hosts/<hostname>/` override, when one exists.
  OMIT it for the host-less home: no override applies and
  `nixpkgsLibExtensions.hostname` is `null`.

- **username**
  The user whose home to build.

- **system**
  The system double, e.g. `"x86_64-linux"`.

- **users**
  Accepted and IGNORED here, so one argument set can be shared with
  `mkNixosSystem` (where it selects which of the tree a host takes).
  This function builds the ONE user named by `username`, so there is
  nothing to select. Users are declared by DIRECTORIES under
  `users/` (read from `rootPath`, default `inputs.self`, optionally
  combined with `loginFlakeRef` -- same forms as `mkNixosSystem`'s
  own `loginFlakeRef` entry, though its trust dimension is moot
  here: this builder only ever reads one user's `home.nix`, never a
  `configuration.nix`). Which of those files make up this home is
  described above and under `hostname`. A user discovered in a
  flake source gets that source's tree as `rootPath`, its recovered
  `specialArgs`, the modules and overlays of its own inputs, the
  `overlays`/`homeModules` its own builder recorded in the home (else its
  `homeModules.default`/`overlays.default`) (see `mkNixosSystem`'s
  `loginFlakeRef` entry); `pkgs`, `lib` and `home-manager` stay the
  consumer's.

- **homeModules**
  home-manager modules added to the home configuration, on top of those
  auto-collected from `inputs`. Default `[ ]`.

The home configuration gets overridable (`mkDefault`) values for
`home.username` (the user) and `home.homeDirectory` (`/home/<user>`),
and `programs.home-manager.enable = true` (the `home-manager` command
on the user's PATH; set it `false` in `home.nix` to opt out).
`home.stateVersion` gets a similar convenience default, but at a
WEAKER priority than `mkDefault` -- so a consumer's own `mkDefault`
pin in `home.nix` wins outright instead of colliding with the
builder's default at equal priority -- and it tracks the CURRENT
nixpkgs release, with a WARNING for any home actually relying on
that moving default, naming the two pin recipes: the user's own
`home.nix`, or fleet-wide via a shared `homeModules` entry.

- **nixpkgs, group, specialArgs, tags, patches, nixpkgsConfig, overlays, allowedUnfreePackages, permittedInsecurePackages, rootPath, homeManager, inputContributions, traceDiscoveredUsers, homeAutoUpgrade, homeAutoUpgradeFlakeRef, homeAutoUpgradeAcceptFlakeConfig**
  Shared options (see `mkNixosSystem`). The last three are live here:
  this builder produces exactly the standalone homes
  `homeManagerAutoUpgradeModule` times.




## `lib.nixos.mkNixosSystem`

Build a NixOS system for a host.

The flake `inputs` are passed as a field, and a number of things are wired in
automatically when the matching input exists:

- NixOS modules from any input exposing `nixosModules.default` (excluded:
  the home-manager input, since it is used standalone, and nixpkgs trees
  -- anything with `legacyPackages` AND `lib.nixosSystem` -- whose helper
  modules would break the system). The `default` export is auto-loaded;
  without one, a set with exactly one entry is used as-is (sops-nix
  style), while a multi-entry set with no `default` is ambiguous
  (nixos-hardware style catalogs) and the builder THROWS rather than
  guess, naming the selections that resolve it -- see
  `inputContributions`, which also narrows a channel (this doc's term
  for an export KIND: `nixosModules`/`homeModules`/`overlays`/
  `libOverlays`/`lib` -- unrelated to the `nixpkgsLibExtensions.channels`
  package-set option further below, which reuses the same word for a
  different thing) to named entries or switches it off.
- overlays from any input exposing `overlays.default` (same
  default/sole-entry rule, but no exclusions -- overlays are collected
  from every input, nixpkgs trees included).
- lib extensions from any input exposing a lib overlay
  `libOverlays.default = final: prev: { ... };` -- it composes through
  `lib.extend`, so one addition can reference another via `final`.
  This repo's own extensions are always applied to the system `lib`
  and also passed as the `extLib` specialArg. Governed by the
  `libOverlays` channel of `inputContributions`.
- each input's standalone `lib` export, namespaced by input name:
  `lib.<inputName>` in modules and `pkgs.lib.<inputName>` (e.g.
  `lib.NixVirt.domain`). Never merged flat -- a lib overlay is the
  composable way into the flat lib -- and never overwriting: if the
  name is a namespace this repo owns (`disko`, ...) the input's lib is
  MERGED into it with the existing side winning every conflict (so a
  `disko` input's helpers join `declareZfsRootDisk` under `lib.disko`);
  any other existing name is skipped with a warning, and nixpkgs trees
  are not namespaced at all (their lib is the base). The consuming
  flake's own `lib` output (`inputs.self`) is renamed to `lib.flake`
  -- export your helper functions there and every module gets them as
  `lib.flake.<helper>` with zero wiring.
- every `nixpkgs-*` input as a package set under the
  `nixpkgsLibExtensions.channels.<variant>` option (e.g.
  `inputs.nixpkgs-unstable` becomes
  `config.nixpkgsLibExtensions.channels.unstable`), built with the same
  overlays and config as the primary `pkgs`.

The whole `inputs` set is also passed through as the `inputs` specialArg
(and home-manager extraSpecialArg), so modules can reach anything not
covered by those conventions (e.g. `inputs.fenix`) themselves — the
builders carry no policy for specific inputs. The only per-input hook
is a normalization table for flakes with nonstandard export names,
applied strictly by input name -- currently empty.
As a convenience, `nixpkgsLibExtensions.inputPkgs` holds every input's
packages pre-selected for the host's system
(`config.nixpkgsLibExtensions.inputPkgs.disko.disko-install`); they are
deliberately not merged into `pkgs`, where input names would shadow
nixpkgs attributes.

The builder-derived per-host values are declared as options under
`nixpkgsLibExtensions.*` in every NixOS module set AND every home
(whichever mechanism built it): `tags` (mergeable), `group`,
`users`, `inputPkgs` and `channels` (read-only), plus `hostname` in
homes only -- NixOS modules read `config.networking.hostName`, which
the builder sets.

The host's own configuration is included by convention: relative to
`rootPath` (default: the consuming flake, `inputs.self`), either
`hosts/<hostname>.nix` or `hosts/<hostname>/configuration.nix` is
imported automatically when it exists (both existing is an error).
Setting `group` groups hosts one folder deeper: the lookup then
happens under `hosts/<group>/` instead of `hosts/` (`hostFolder`
overrides the folder segment without touching the classification).

The host's users come from the `users/` DIRECTORY TREE (see the
`users` argument) — every user gets an account (unless
`userModule = null`, or the account is a system one with a uid below
1000) and their `configuration.nix` imported into the system. How
each user's `home.nix` is activated is selected by `loginHomes`:

- not listed (the default) — SYSTEM-managed home: wired into the
  system via home-manager's NixOS module
  (`home-manager.users.<user>`), activated by `nixos-rebuild
  switch`. No flake outputs, no bootstrap.
- listed in `loginHomes` — LOGIN-managed home: left out of the
  system and activated on first login by the bootstrap
  (`homeManagerBootstrapModule`) running `home-manager switch`
  against that flake's own `homeConfigurations` output -- see the
  `loginHomes` argument for which output and who must export it.

A home is managed by exactly one mechanism, by construction.

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
extLib.mkNixosSystem {
  inherit inputs;
  hostname = "laptop";
  system   = "x86_64-linux";
  nixpkgs  = inputs.nixpkgs;
  # ./hosts/laptop.nix (or ./hosts/laptop/configuration.nix) is
  # imported automatically; `modules` is only for anything extra.

  # Users are the ./users tree, discovered automatically -- nothing
  # to list here. Every users/<name>/ directory gets an account,
  # its configuration.nix, and its home.nix activated with the
  # system, unless listed in loginHomes:
  #   users/alice/home.nix                  on every host
  #   users/alice/hosts/laptop/home.nix     merged in on laptop
  #   users/bob/home.nix
  #
  # bob's home.nix activates on his first login instead (needs the
  # homeConfigurations outputs from buildHomeConfigurations)
  loginHomes = [ "bob" ];
}
=>
<nixosSystem>
```

The system is returned BARE (like `mkHomeConfiguration`), so
assign it to your flake's `nixosConfigurations` output under an
explicit key, e.g.
`nixosConfigurations.laptop = extLib.mkNixosSystem { ... }`
— or use `buildNixosConfigurations` to build a whole keyed set of
hosts in one call.

### Type

```
mkNixosSystem :: Attribute -> NixosSystem
```

### Arguments

- **inputs**
  The flake's `inputs` set. Used to auto-discover modules, overlays, lib
  extensions and `nixpkgs-*` variants.

- **hostname**
  The host name.

- **system**
  The system double, e.g. `"x86_64-linux"`.

- **nixpkgs**
  The single preferred nixpkgs flake used to build the system. Default `inputs.nixpkgs`.

- **modules**
  Extra NixOS modules, on top of those auto-collected from `inputs` and
  the host's own `hosts/<hostname>(.nix|/configuration.nix)`. Default `[ ]`.
  In a hosts attrset, a host adds to the shared list with
  `extra.modules = [ ... ];` rather than replacing it.

- **userModule**
  A function `username -> NixOS module`, applied for each user the
  users tree gives this host. Defaults to `normalUserModule`, which creates
  a normal login account per user; pass your own function for richer
  accounts, or `null` to disable account creation entirely.

- **users**
  WHICH of the users tree applies to this host. Users themselves are
  declared by DIRECTORIES, not by this argument -- see the `users/`
  tree convention below -- so this only selects among them: omitted
  (the default) means every user in the tree, `[ ]` means none, and a
  list names exactly those wanted. A name that is not in the tree is a
  typo and THROWS. This narrows the host's ACCOUNTS and its
  `"<user>@<host>"` homes; the host-less `"<user>"` outputs come from
  the tree itself and are unaffected.
  
  The tree is read from `rootPath` (default: your flake,
  `inputs.self`) -- always trusted, always included -- and
  optionally combined with one or more additional trees via
  `loginFlakeRef` (see its own entry below for the forms and the
  per-tree trust decision). Each `users/<name>/` directory may
  contain `home.nix`
  (the user's home-manager config) and/or `configuration.nix` (NixOS
  config for that user: the account, its groups, ...), plus
  `hosts/<hostname>/` subdirectories carrying the same two files for
  one host only:
  
  - a user's own files apply on EVERY host;
  - a `hosts/<hostname>/` subdirectory applies on that host and MERGES
    on top of them;
  - a user with ONLY `hosts/` subdirectories exists on those hosts and
    nowhere else;
  - a directory with only `configuration.nix` is a system-only user
    (account, no home).
  
  `configuration.nix` files are imported into the system
  automatically. `home.nix` files are wired into
  `home-manager.users.<user>` via home-manager's NixOS module -- built
  and activated WITH the system on `nixos-rebuild switch`
  (`useGlobalPkgs`/`useUserPackages` default to true, overridable;
  each home gets `home.stateVersion` defaulted to the CURRENT nixpkgs
  release, with a WARNING for any home relying on that moving default
  -- pin it in the user's `home.nix` or fleet-wide via `homeModules`
  -- and receives `username` as a module argument) -- unless the user
  is listed in `loginHomes`.
  
  The tree defines the host's users (exposed as the
  `nixpkgsLibExtensions.users` option), and what it found is announced
  via `traceDiscoveredUsers` (default `true`).
  WARNING: in a git-backed flake only TRACKED files exist -- `git add` a
  new home.nix/configuration.nix or it is skipped silently.

- **loginHomes**
  List of usernames (from the users tree) whose `home.nix` is
  LOGIN-managed instead of system-managed: not part of the system,
  activated on the user's first login by the bootstrap via
  `home-manager switch` against that flake's matching output --
  `#<user>`, or `#<user>@<host>` where the user has a
  `hosts/<host>/` override, resolved at EVALUATION time. The flake
  must export one of them (`buildConfigurations` does, from the same
  hosts attrset; `buildHomeConfigurations` from its own flat args). Accounts
  and `configuration.nix` handling are unaffected. Names not
  matching any of this host's users are ignored in a DIRECT call
  like this (the list is usually shared through `_defaults` across
  hosts, so "not on this host" is normal) -- but the hosts-attrset
  builders see every host at once, and a name that matches no
  user on ANY host is a typo and THROWS there. Default
  `[ ]` (every home is system-managed).

- **loginFlakeRef**
  TWO separate jobs: which ADDITIONAL users tree(s) this host draws
  accounts/`configuration.nix`/`home.nix` from (beyond `rootPath`'s
  own, which always applies), and where the login bootstrap finds
  `loginHomes` users' home configurations at first login.
  
  As a users-tree source, three forms:
  
  - `null` (default): nothing extra -- `rootPath` alone.
  - a LIST: `rootPath`'s tree PLUS every entry, each either a bare
    flake ref/path or `{ source; allowNixosConfig ? false;
    sourceOverlayMode ? null; warnDroppedFromSource ? true;
    inputContributions ? { }; }`.
  - anything else (a bare ref, or the same wrapper): REPLACES
    `rootPath` outright -- the pre-existing single-source form,
    unchanged in that respect.
  
  `allowNixosConfig` governs ONE thing: whether that source's
  `configuration.nix` files are imported at all. They run with FULL,
  unrestricted NixOS module authority -- arbitrary `imports`,
  `security.*`, `systemd.services`, anything -- so a source you do
  not fully control should not get that by default. It DEFAULTS TO
  `false` for every form above, including a bare singular value: a
  deliberate breaking-change default (there was no trust concept
  before this existed). `home.nix` and the account itself
  (`userModule`) are never gated by trust -- only `configuration.nix`.
  The same username discovered from more than one source (rootPath
  and/or a list entry) throws -- ambiguous, pick one source per user.
  
  What a flake source brings to its users is automatic: its own tree
  as `rootPath` and its own `inputs` (plus `self`, its flake value)
  as the `inputs` module argument (for `home.nix`, `configuration.nix`
  and `_defaults.nix`; the consumer's own users and the host's
  modules keep the consumer's `inputs`), its `specialArgs` recovered from its own built
  `homeConfigurations`, the home modules of its own `inputs`, and its
  `homeModules.default`/`overlays.default` outputs and the overlays of
  its own `inputs` (inputs' first, its own last, on a per-home `pkgs`,
  per `sourceOverlayMode`; one the host already carries is not applied
  again). A source whose homes are built by this library's builder
  needs no exported outputs: the `overlays` and `homeModules` it passed
  to its builder are recorded in each home
  (`nixpkgsLibExtensions.sourceOverlays`/`.sourceHomeModules`) and
  applied instead of the exported ones, never together with them; a home
  with no record (hand-rolled, or built by an older library) falls back
  to the exported outputs. Each home gets the input modules of its own origin only.
  Unfree permission stays the HOST's `allowedUnfreePackages`. A system-managed home always keeps
  the HOST's own `nixpkgs`. The per-source wrapper keys: `sourceOverlayMode`
  (a host argument too, the wrapper's wins), `warnDroppedFromSource = false`
  (silences the warnings about that source) and `inputContributions`
  (narrows what the source's inputs and own outputs contribute; the
  same schema as the builder argument). An unknown wrapper key throws.
  A source that still exports `nixpkgsLibExtensionsLoginContext` has
  it ignored, with one warning. See docs/getting-started.md, "What a
  source flake brings".
  
  As the login-bootstrap target: on first login it runs
  `home-manager switch` against that flake's matching
  `"<user>@<hostname>"`/`"<user>"` output, resolved when the system
  is built -- see `homeManagerBootstrapModule`'s own `loginFlakeRef`
  entry for how that choice is made. This half assumes ONE flake
  shared by every `loginHomes` user on the host, so a LIST value here
  throws at build time if any `loginHomes` user actually needs
  resolving: keep such users system-managed, or use a single,
  non-list value for a host with login-managed users. The default
  `inputs.self` is the IMMUTABLE store copy of your flake that the
  running system was built from, so homes always match the last
  `nixos-rebuild`. Point it at a mutable checkout (e.g.
  `"/etc/nixos"` or `"git+https://..."`) to build from the live tree
  instead -- a real, supported capability, but not eval-time
  knowable, so the users tree cannot be scanned from it either;
  passing one WARNS, naming the trade-off, not because it is wrong.
  Default `inputs.self`.

- **traceDiscoveredUsers**
  Whether scanning the users tree (see the `users` argument)
  announces what it found: `users discovered in <ref>/users:
  <names>`. Nothing is printed when the scan finds no users. May
  print more than once when a build resolves the tree at more than
  one entry point, which Nix gives no way to deduplicate.
  Default `true`.

- **loginReactivate**
  When the bootstrap re-activates on a login AFTER the first: one
  of `"never"` (default -- presence of the stamp alone is enough to
  skip), `"on-target-change"` (whenever the resolved `loginFlakeRef`/
  attribute differs from the last recorded activation -- NOT
  specifically a deliberate migration, since a routine
  `nixos-rebuild switch` looks the same to this check, `inputs.self`
  getting a new store path either way), or `"every-login"`
  (unconditional). Irrelevant without `loginHomes` users.

- **sourceOverlayMode**
  What a `loginFlakeRef` source's overlays (its own `overlays.default`
  and the overlays of its `inputs`) do for its SYSTEM-managed homes:
  `"scoped"` (default) applies them to that source's users' homes only,
  `"shared"` applies nothing and warns.
  The per-source `sourceOverlayMode` in the `loginFlakeRef` wrapper wins
  over this. Any other value throws. See `loginFlakeRef`.

- **systemAutoUpgrade**
  Whether the host gets `systemAutoUpgradeModule` -- nixpkgs'
  `system.autoUpgrade` as the build/stage engine, plus this library's
  reboot policy on top. Default `true`; with no
  `systemAutoUpgradeFlakeRef` it creates no units and WARNS, which is
  the point. Everything else is set through the
  `services.systemAutoUpgrade.*` options.

- **systemAutoUpgradeFlakeRef**
  The flake reference that host rebuilds itself from. Must be a LIVE
  ref (`git+https://...`); a flake INPUT resolves to an immutable
  store path and can never see a new commit. Default `null`.

- **systemAutoUpgradeAcceptFlakeConfig**
  Whether that rebuild passes `--accept-flake-config`, applying the
  flake's `nixConfig` -- its extra binary caches and keys, and every
  other setting in it, as root. Default `false`; while off, a
  `nixConfig` that Nix would ignore makes the build warn, naming the
  settings. Sets the default of `services.systemAutoUpgrade.acceptFlakeConfig`.

- **systemGarbageCollect**
  Whether the host gets `systemGarbageCollectModule`, which prunes
  old system generations on its own timer and never writes `nix.gc`.
  Default `false`; tune via `services.systemGarbageCollect.*`.

- **homeAutoUpgrade, homeAutoUpgradeFlakeRef, homeAutoUpgradeAcceptFlakeConfig**
  The same settings for STANDALONE homes, feeding
  `homeManagerAutoUpgradeModule`. Accepted and IGNORED by this
  builder, which produces no standalone homes -- they apply through
  `mkHomeConfiguration`/`buildHomeConfigurations`, and through
  `buildConfigurations`, which builds the same standalone homes
  (every user with a `home.nix`, not just `loginHomes` ones). A
  system-managed home never gets a timer at all: it switches with the
  host.
  Defaults `true` / `null`.

- **`users/<u>/_defaults.nix`**
  NOT a builder argument -- documented here because this is the
  natural place to find it. It, and its
  `users/<u>/hosts/<h>/_defaults.nix` companion, let a home carry its
  own `system` and a handful of other home-scoped arguments, read from
  the tree instead of from the caller. A STANDALONE home
  (`mkHomeConfiguration`/`buildHomeConfigurations`/
  `buildConfigurations`) applies them all; a SYSTEM-managed home (this
  builder) applies the user's `homeModules` (after the source-level
  ones), `overlays` (last on that user's private `pkgs`; not in
  `sourceOverlayMode = "shared"`) and `specialArgs` (over the recovered
  ones) for that user only, ignores `tags`/`homeAutoUpgrade*`, and for
  the host-owned keys `system`, `nixpkgsConfig`,
  `allowedUnfreePackages` and `permittedInsecurePackages` warns once per
  source user (`warnDroppedFromSource = false` silences it): the host
  decides those. Either an attrset or a function receiving `{ inputs,
  rootPath, extLib, lib, username, hostname, ... }` (`lib` is
  nixpkgs' PLAIN lib here, not the module lib -- it has none of this
  library's own additions, because those live inside the very core
  this file may decide the shape of). May set: `system`,
  `homeModules`, `specialArgs`, `tags`, `homeAutoUpgrade`,
  `homeAutoUpgradeFlakeRef`, `overlays`, `nixpkgsConfig`,
  `allowedUnfreePackages`, `permittedInsecurePackages`. Anything else
  throws, naming the file -- notably `rootPath`/`loginFlakeRef`/
  `inputs` (circular: they locate this very file) and every
  host-only argument (`system` on a DECLARED host is physical
  reality, not a user's to override -- a user file's `system`
  disagreeing with `<user>@<host>`'s own host throws, naming both).
  The layers are the builder call's arguments, then the base file,
  then the `hosts/<h>` file; at each, a bare key REPLACES what is
  below and `extra.<key>` ADDS to it (lists concatenate, attrsets
  merge) -- so a bare `homeModules`/`overlays` in a source user's base
  file replaces the source's builder-level list for that user, and
  `extra` adds. `extra` takes the list and attrset keys, not the scalar
  ones (`system`, `homeAutoUpgrade`, `homeAutoUpgradeFlakeRef`,
  `isSystemUser`, `isNormalUser`). On a host there is no per-user call,
  so `extra` adds to the source's recorded or exported values. A
  user touching no core argument (`system`, `overlays`,
  `nixpkgsConfig`, `allowedUnfreePackages`,
  `permittedInsecurePackages`) costs nothing extra -- they share
  whatever core the call already built; one who does gets a core of
  their own, never a shared one (`mkContext` cannot detect a stale
  core, so reusing one built from different arguments would silently
  pair one architecture's `pkgs` with another's `home-manager`
  package). A host-less home (no `hosts/<h>` directory) resolves its
  `system` in order: the user's own file, else the fleet's
  `_defaults.system`, else building it throws rather than silently
  guessing -- this is what replaced picking "whichever declared host
  sorts first alphabetically", which changed a host-less home's
  architecture on an unrelated host's rename. A malformed or
  still-encrypted file aborts evaluation rather than degrading to a
  default: unlike `importIfNixOr`, this read cannot use IFD to tell
  the two apart (the probe needs a `pkgs`, and a `pkgs` needs the
  very core this file may decide the shape of).

- **wrapHomeManagerSwitch**
  Whether a login-managed user's host also gets a detach-safe
  `home-manager` on `environment.systemPackages`, so they can manually
  re-run `switch` between logins (the bootstrap service is otherwise
  the only thing that ever invokes it). Wrapped via
  `systemd.interceptingWrapper`/`detachedRun` -- see their own doc
  comments -- because `switch`'s own activation can restart the very
  unit the invoking shell's cgroup lives in, terminating itself
  mid-activation. Self-gating like the bootstrap module: no effect
  without a `loginHomes` user actually shipping a `home.nix` on this
  host. Default `true`.

- **homeModules**
  home-manager modules added to every SYSTEM-managed home (on top of
  those auto-collected from `inputs`). The same argument is read by
  `mkHomeConfiguration`/`buildHomeConfigurations` for the
  login-managed homes, so under `buildConfigurations` (which shares
  one hosts attrset) it applies to both kinds. It is the CONSUMER's
  argument: a `loginFlakeRef` source's own `homeModules` are not
  carried (the source exports `homeModules.default` instead).
  Default `[ ]`.

- **tags**
  List of string tags, seeding the `nixpkgsLibExtensions.tags` option
  -- modules can ADD tags by defining that option, and the list
  definitions merge. The merged value is set as `system.nixos.tags`
  (mkDefault) so tags label the host's boot-menu entries; a host
  defining that option itself overrides this. Tags carry no other
  behavior. Default `[ ]`.

- **nixpkgsConfig**
  Attribute set merged into `nixpkgs.config` for the host's package
  set -- e.g. `{ cudaSupport = true; }`. Merged last, so it can also
  override what `allowedUnfreePackages`/`permittedInsecurePackages`
  produced. This is the ONLY route for nixpkgs config here: the builder
  passes a package set it built itself, and nixpkgs asserts that the
  `nixpkgs.config` module option is empty in that case ("nixpkgs.config
  options should be passed when creating the instance instead"). Setting
  it from a module therefore fails an assertion rather than being
  ignored. Default `{ }`.

- **patches**
  Patch files applied to the nixpkgs SOURCE tree (via `applyPatches`)
  before the system is evaluated from it. Default `[ ]` (no patching,
  no source copy). A non-empty list requires import-from-derivation:
  the patched tree is BUILT during evaluation, so that host fails
  under `--no-allow-import-from-derivation` (and eval-only workflows
  like `nix flake check --no-build` stop working for it). See
  [Patching nixpkgs itself](getting-started.md#patching-nixpkgs-itself)
  for an example and the costs involved.
  A list element that is a directory auto-expands via `discoverPatches`
  -- `patches = [ ./patches ];` works directly, mixed with explicit
  `.patch` paths or derivations if wanted. See `discoverPatches`'s own
  doc comment for the directory's file-classification rules.

- **overlays**
  Overlays applied on top of the ones auto-collected from `inputs`.
  Unlike `nixpkgsConfig`, this is not the only route: a
  module's own `nixpkgs.overlays` works too and composes with these
  (nixpkgs appends module overlays onto the package set passed in),
  so a third-party module bringing its own overlays needs nothing
  special. Prefer this argument when you want explicit ordering or
  want the overlay in the package set the builder shares with
  home-manager. Default `[ ]`.

- **allowedUnfreePackages**
  Unfree package names to allow (matched by `lib.getName` via
  `allowUnfreePredicate`) -- a shorthand for the `nixpkgsConfig`
  recipe `nixpkgsConfig.allowUnfreePredicate = pkg:
  builtins.elem (lib.getName pkg) [ ... ];`, which is the canonical
  path when you need anything beyond a name list. Default `[ ]`.

- **permittedInsecurePackages**
  Passed through to `nixpkgs.config.permittedInsecurePackages` -- a
  shorthand for the `nixpkgsConfig` recipe
  `nixpkgsConfig.permittedInsecurePackages = [ ... ];`. Default `[ ]`.

- **specialArgs**
  Extra specialArgs, merged alongside the ones the builder assembles
  (`inputs`, `rootPath`, `extLib`, `builderPkgs` -- the last being the
  builder's own package set, for the one job the `pkgs` module
  argument cannot do: an `imports` entry decided by an IFD probe, see
  `importIfNixOr`). Redefining
  a builder-owned name THROWS: overriding one changed only what
  modules see, not what the builder did. The option-backed names
  (`hostname`, `tags`, `group`, `users`, `inputPkgs`, `channels`,
  `username`) throw too -- they are options (or module arguments),
  and a specialArg of the same name would mask the real value -- as
  do the module-system-owned `pkgs`, `lib`, `config`, `options` and
  `modulesPath`. Set the corresponding builder argument instead.
  Default `{ }`.

- **group**
  Free-form host classification, e.g. `"vm"` or `"server"`.
  Exposed to modules as the read-only `nixpkgsLibExtensions.group`
  option; in a hosts attrset it also selects that host's `_groups`
  defaults layer (see `buildNixosConfigurations`). When non-null the
  host config convention looks under `hosts/<group>/` instead of
  `hosts/`, unless `hostFolder` overrides the segment. Default
  `null` (no classification, no grouping folder).

- **hostFolder**
  The folder segment of the host config convention, overriding the
  `group` default: the lookup happens under `hosts/<hostFolder>/`
  whatever `group` says. Decouples the folder layout from the
  classification. Default `null` (folder follows `group`).

- **rootPath**
  The root for the `hosts/<hostname>` convention and the `rootPath`
  specialArg. Default `inputs.self` (the consuming flake); throws
  when neither is available.

- **homeManager**
  Explicit home-manager input, bypassing the capability detection --
  use it when several inputs look like home-manager (the detection
  warns and picks the alphabetically first otherwise). Default `null`
  (detect).

- **inputContributions**
  Per-input control of the auto-collection, keyed by input NAME and
  merged over the built-in table. Each entry takes one of three forms:
    `null`                 the input contributes NOTHING, to any channel
    `{ <channel> = ...; }` a per-channel SELECTION (below)
    a function             escape hatch for exports living under
                           nonstandard paths: maps the input onto the
                           convention attributes, e.g.
                           `v: { nixosModules = v.modules.nixos; }`
  A selection value is a list of entry names (auto-imported in the order
  given), `"*"` (every entry, alphabetically), or `null`/`[ ]` (none).
  The selectable channels are `nixosModules`, `homeModules` and
  `overlays`; `libOverlays` and `lib` hold a single value, so for them
  only `null`/`[ ]` (off) and `"*"` (on) apply. Naming entries is how you take
  SEVERAL of a catalog's exports -- and it is validated: an unknown
  channel key, an unknown entry name, or a case keyed by an input that is
  not in `inputs` all throw, listing the valid options. An explicit
  selection also overrides the built-in skips (the home-manager input,
  nixpkgs trees), which only exist to prevent guessing. UNAFFECTED BY
  ANY OF THIS: the `nixpkgsLibExtensions.channels` package-set variants,
  `inputPkgs`, and the home-manager capability detection are all
  computed from `inputs` directly, so no `inputContributions` case
  touches them --
  `inputContributions."nixpkgs-unstable" = null;` still yields a
  `channels.unstable` entry. An input reached by hand via the `inputs`
  specialArg or the `inputPkgs` option likewise always works.
  Example: `inputContributions."nixos-raspberrypi".overlays =
  [ "bootloader" "vendor-kernel" ];`
  Default `{ }`.

`mkHomeConfiguration` accepts this same shared set, so both
builders can be called with one common argument attrset.




## `lib.nixos.normalUserModule`

A function from a username and its resolved account kind to a NixOS
module declaring that user as either a normal account -- private
primary group named after the user (the Debian/Fedora "user private
group" scheme, instead of NixOS's shared `users` group), so by default
a user is only a member of their own group -- or a system account
(`isSystemUser = true;`, nothing else: uid, group, and home are the
account's own `configuration.nix` to declare, exactly like `root`).

This is the default `userModule` of `mkNixosSystem`, which resolves
`isNormalUser` itself (from the tree user's `_defaults.nix`, see
"Making a users-tree entry a system account" below) and pre-binds it
before calling this function -- see mk-system.nix's own
`perUserModules`. So every user derived from the users tree gets an
account automatically. Pass your own function when accounts need
more, or `userModule = null` to disable account creation.

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
extLib.normalUserModule "alice" true
=>
# a module equivalent to:
{
  users.users.alice = {
    isNormalUser = true;
    group = "alice"; # overridable with a plain assignment
  };
  users.groups.alice = { };
}

extLib.normalUserModule "svc" false
=>
# a module equivalent to:
{
  users.users.svc.isSystemUser = true;
}
# -- uid, group, home, and shell are still svc's OWN
# configuration.nix to declare (see "Making a users-tree entry a
# system account" below); mk-system.nix always resolves `root` to a
# system account regardless of `_defaults.nix`, so `root` is a valid
# users-tree entry too -- it only ever gets its home.nix /
# configuration.nix, never THIS module's isSystemUser (NixOS's own
# core module already fully owns root's account).

# a custom userModule can build on it -- mkNixosSystem passes the
# pre-bound, unary form (see above), so a wrapper written against
# `userModule` itself never sees the second argument:
userModule = username: {
  imports = [ (extLib.normalUserModule username true) ];
  users.users.${username}.extraGroups = [ "networkmanager" ];
};
```

### Making a users-tree entry a system account

A tree user that's really a service account (still needs its own
`configuration.nix`/`home.nix`, but shouldn't get a normal login)
becomes a system account by declaring `isSystemUser = true;` in
`users/<name>/_defaults.nix`:

```nix
# users/<name>/_defaults.nix
{ isSystemUser = true; }
```

This module then sets `isSystemUser = true;` itself -- `_defaults.nix`
alone is enough, `configuration.nix` does NOT need to repeat it -- but
still leaves `uid`/`group`/`home`/`shell` entirely to `configuration.nix`,
same as any system account:

```nix
# users/<name>/configuration.nix
{
  users.users.<name> = {
    uid = 411;
    group = "<name>";
    home = "/var/lib/<name>";
    createHome = true;
  };
  users.groups.<name> = { };
}
```

Picking the uid: 0-399 is fully claimed by nixpkgs' own static
`ids.nix` (400+ services); 400-999 is what NixOS's *dynamic*
system-user allocator owns (`isSystemUser = true` with `uid`
left `null` picks one from here on activation, RFC 0052), handed
out from 999 **downward**. A manually pinned uid in that same
range never collides with it -- the allocator always checks
`/etc/passwd` first and skips anything already taken -- but
picking low (400-450) keeps it as far as possible from the end
the allocator actually reaches on any real host.

A `configuration.nix` that ALSO sets `isSystemUser`/`isNormalUser`
directly (redundant, but not forbidden) MUST agree with what
`_defaults.nix` resolved -- the assertions below catch either
mismatch (each direction: a resolved-normal user whose
`configuration.nix` sets `isSystemUser = true;`, or a resolved-system
user whose `configuration.nix` sets `isNormalUser = true;`) with a
message naming the actual fix, rather than NixOS's own generic
"exactly one of `isSystemUser` and `isNormalUser` must be set".

### Type

```
normalUserModule :: String -> Bool -> Module
```

### Arguments

- **username**
  The name of the user account (and its private group) to create.

- **isNormalUser**
  Whether `username` resolves to a normal account (`true`) or a
  system account (`false`) -- see "Making a users-tree entry a
  system account" above. `mkNixosSystem` resolves this itself from
  the tree user's `_defaults.nix` before calling this function; a
  direct caller decides it however it needs to.




## `lib.nixos.systemAutoUpgradeModule`

A NixOS module that keeps a HOST current on a timer and owns the one
thing nixpkgs' own `system.autoUpgrade` has no place for: what to do
when the new generation needs a reboot.

It WRAPS `system.autoUpgrade` rather than replacing it. Upstream stays
the engine -- it fetches with `--refresh`, evaluates, builds, and
stages -- pinned here to `operation = "boot"` and
`allowReboot = false`, so it never activates and never reboots. A
`nixos-upgrade-policy` unit then decides:

- nothing needs a reboot, and the staged generation is not yet
  activated: activate it (`switch-to-configuration switch` on the
  profile itself -- no second evaluation, so it cannot drift onto a
  newer commit than the one that was staged and boot-defaulted);
- a reboot IS needed: leave it staged, and tell whoever is here.

Whether a reboot is needed is DERIVED on every run, by comparing
`/run/booted-system` against the staged profile -- never remembered,
so it cannot be wrong. `/run` holds only bookkeeping (since when,
last notified), which is exactly what should vanish on reboot.

Advisory by default: a logged-in session postpones the reboot
indefinitely and nothing overrides that. `forceRebootAfter` opts into
a deadline, with escalating reminders and a cancellable
`shutdown -r +N` at the end.

The builders inject this into every host they produce, so a consumer
normally sets the `systemAutoUpgrade`/`systemAutoUpgradeFlakeRef`
ARGUMENTS on `buildNixosConfigurations`/`buildConfigurations`/
`mkNixosSystem` rather than calling this directly; everything else is
configured through the `services.systemAutoUpgrade.*` options this
declares (which is also where credentials go, since a host's
`configuration.nix` has `config.sops.*` in scope and a flake's
argument list does not).

The home-manager counterpart is `homeManagerAutoUpgradeModule`. This
one never triggers that one -- a standalone home has its own daily
timer. The single link runs the other way and is defensive: the home
unit defers while `nixos-upgrade.service` is active
(`services.homeManagerAutoUpgrade.deferToSystemUpgrade`, on by
default, wired by the library because it knows both unit names), so
a home run never STARTS mid-system-upgrade.

### Example

```nix
# in a host's configuration.nix -- the flake ref itself normally
# comes from the builder argument, so what is left here is policy:
services.systemAutoUpgrade = {
  rebootWindow = {
    lower = "04:00";
    upper = "06:00";
  };
  gitCredentialsFile = config.sops.templates."nixos-upgrade-git-credentials".path;
};
```

### Type

```
systemAutoUpgradeModule :: Attribute -> Module
```

### Arguments

- **enable**
  The `enable` option's DEFAULT -- what the builder's
  `systemAutoUpgrade` argument feeds in. A definition in the
  consumer's own `configuration.nix` beats it, as any definition
  beats any default. Default `true`.

- **flakeRef**
  The `flakeRef` option's default -- the builder's
  `systemAutoUpgradeFlakeRef`. `null` warns at evaluation time when
  `enable` is on, and creates nothing. Default `null`.

- **acceptFlakeConfig**
  The `acceptFlakeConfig` option's default -- the builder's
  `systemAutoUpgradeAcceptFlakeConfig`. Default `false`.

- **flakeNixConfig**
  The `nixConfig` of the flake being built, which the "ignored
  nixConfig" warning inspects. The builders read it from
  `inputs.self`'s `flake.nix`. Default `{ }` (never warns).




## `lib.nixos.systemGarbageCollectModule`

A NixOS module that prunes stale system-profile generations on a
schedule, and reclaims the store paths they were pinning.

The system-side counterpart to what a housekeeping timer typically
does for a home-manager profile. Without it a host accumulates
generations indefinitely: every `nixos-rebuild switch`, and every
run of `systemAutoUpgradeModule`, adds one, and nothing removes any.

It does NOT touch nixpkgs' `nix.gc`, on purpose. Generation
retention and store collection are different jobs, and a host may
disable calendar GC for reasons that have nothing to do with
generations -- because the sweep was deleting local builds with no
GC root, say. A module that rode that timer would be silently inert
on such a host; one that switched it back on would break something
it was never asked to manage.

`nix.gc` also cannot express what this is for: it offers "delete
older than N days" and nothing else, so a retention FLOOR (see
`keepGenerations`) cannot be written as a flag.

So: this module owns a timer of its own, decides which generations
to delete -- older than `keepDays`, except the newest
`keepGenerations` and the profile's CURRENT one -- and then reclaims what they
were pinning with `nix-collect-garbage`, in the same unit. Deleting
a generation only makes its closure collectable; without the
reclaim the generation count falls while the disk stays exactly as
full, so `collect` is on by default.

Deleting a generation is not reversible, so `enable` defaults to
**false** -- deliberately unlike `systemAutoUpgrade`, whose worst
case is a warning. A library that started deleting things on every
consuming host the moment it was updated would be indefensible.

### Example

```nix
# fleet-wide, in a hosts attrset's `_defaults`
systemGarbageCollect = true;

# and per host, if the defaults do not suit
services.systemGarbageCollect = {
  keepDays = 60;
  keepGenerations = 20;
};
```

### Type

```
systemGarbageCollectModule :: Attribute -> Module
```

### Arguments

- **enable**
  The `enable` option's DEFAULT -- what the builder's
  `systemGarbageCollect` argument feeds in. Default `false`,
  because the action is destructive and irreversible.


---

# strings


## `lib.strings.stringToTitle`

Capitalize the first character of a string, leaving the rest as it
was.

Deliberately NOT nixpkgs' `lib.toSentenceCase`, which upper-cases the
first character and LOWER-cases everything after it: this function
preserves the tail, so casing that carries meaning survives --
`stringToTitle "fooBar"` is `"FooBar"` where `toSentenceCase` gives
`"Foobar"`. For a string that is already all lowercase the two agree.

### Type
```
stringToTitle :: String -> String
```

### Arguments
- **text**
  The input string to capitalize

### Example
```nix
stringToTitle "hello world"
=> "Hello world"

stringToTitle "fooBar"
=> "FooBar"

stringToTitle ""
=> ""
```




## `lib.strings.renderMustache`

Render a [Mustache](https://mustache.github.io/) template against a
view (an attrset of values). A thin wrapper around a vendored,
third-party, pure-Nix Mustache implementation -- see
`internal/mustache/ACKNOWLEDGEMENT.md` for provenance, license, and
why it is vendored rather than pulled in as a flake input.

Supports the full core Mustache spec plus lambdas: variables
(`{{escaped}}`, `{{&unescaped}}`, `{{{unescaped}}}`), sections
(`{{#section}}`), inverted sections (`{{^inverted}}`), comments
(`{{!comment}}`), dot-path variables (`{{obj.prop}}`), partials
(`{{>partial}}`), lambdas, and custom delimiters (`{{=<% %>=}}`).

### Type

```
renderMustache :: { template :: String | Path, view :: AttrSet, config :: AttrSet } -> String
```

### Arguments

- **template**
  The template itself, as a string, OR a path to a template file
  (read with `readFile`) -- e.g. `./Corefile.mustache`.

- **view**
  An attrset of values the template's `{{tags}}` resolve against.
  A value may be a function (a lambda section/variable, per the
  Mustache spec) -- state across multiple calls is not supported:
  Nix has no mutable state to hold it.

- **config.escape**
  Applied to every ESCAPED (`{{tag}}`) substitution. Defaults to the
  identity function (no escaping) -- pass e.g. nixpkgs'
  `lib.strings.escapeXML` for HTML/XML output.

- **config.partial**
  `name: template-string-or-null` -- resolves a `{{>partial}}` tag by
  name. Defaults to a function returning `null` (no partials
  resolve).

### Example

```nix
renderMustache { template = "Hello, {{name}}!"; view = { name = "nix"; }; }
=> "Hello, nix!"

renderMustache {
  template = "{{#items}}- {{.}}\n{{/items}}";
  view = { items = [ "a" "b" "c" ]; };
}
=> "- a\n- b\n- c\n"
```


---

# systemd


## `lib.systemd.detachedRun`

Run a shell command detached from the caller, in a fresh
`systemd-run --user` transient unit, following its journal for
interactive output and propagating success or failure (exit 0/1) from the unit's `Result` --
an unreadable/empty `Result` is treated as success. Built for
commands whose own effects can restart the unit the CALLER is running
in -- `home-manager switch` is the motivating case (see
`interceptingWrapper`): its activation restarts every user unit whose
store path changed, which can include the very unit the calling
shell's cgroup lives in (a tmux-server.service, a timer unit's own
ExecStart, ...). Stopping that unit TERMs the in-flight activation --
stops run, starts never do. Running detached breaks that link: the
transient unit is never part of any restart set, so it completes even
if whatever launched it is killed mid-run; only the interactive
journal tail dies with it.

Returns a shell script FRAGMENT (a string), not a derivation -- splice
it into a wrapper script (`interceptingWrapper` does this) or straight
into a systemd unit's own `ExecStart` (a timer-triggered upgrade
service running `home-manager switch` is exactly this).

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
# as a systemd service's ExecStart:
script = extLib.detachedRun pkgs {
  label = "hm-upgrade";
  command = "${pkgs.home-manager}/bin/home-manager switch";
  extraProperties = [ "RuntimeMaxSec=7200" ];
};
```

### Type

```
detachedRun :: pkgs -> Attribute -> String
```

### Arguments

- **pkgs**
  The package set `systemd-run`/`journalctl`/`systemctl` are taken from.

- **label**
  Names the transient unit (prefixed, followed by a timestamp and PID
  for uniqueness) AND the failure message verbatim -- keep it a valid
  systemd unit-name component (letters, digits, `:_.-`; no spaces). A
  human-readable label like "home-manager switch" reads better in the
  failure text but is not a legal unit name; a slug like "hm-switch"
  is both at once, at the cost of a plainer message.

- **command**
  Raw shell syntax for the command to run detached, e.g. `"$real" "$@"`
  or a fixed invocation. Spliced verbatim after `systemd-run`'s own
  flags.

- **extraEnv**
  Names of additional environment variables to forward into the
  transient unit, read from the CALLER's environment at runtime (a
  shell loop with indirect expansion, since their VALUES are not
  known until the script actually runs). `PATH` is always forwarded
  and does not need to be listed. Default `[ ]`.

- **extraProperties**
  Additional `systemd-run --property=` values, verbatim `"NAME=VALUE"`
  strings -- e.g. `[ "RuntimeMaxSec=7200" ]`. Unlike `extraEnv` these
  are static configuration, known at Nix eval time, so they are
  spliced directly rather than read from the runtime environment.
  Default `[ ]`.




## `lib.systemd.interceptingWrapper`

Shadow one binary from a package on `PATH`, routing matching
invocations through `detachedRun` and everything else straight to the
real binary. Built to fix commands like `home-manager switch` whose
OWN effects can kill the shell that invoked them (see `detachedRun`'s
doc comment for the mechanism and why); use this when that wrapping
needs to happen wherever the plain command name is typed, not just at
one fixed call site.

The wrapper's `bin/<binary>` wins name resolution via `lib.hiPrio`,
but everything else the real package ships (shell completions, other
binaries, ...) still comes from it: `symlinkJoin` merges the two,
priority only breaks the naming conflict on `binary` itself.

### Example

```nix
# extLib = inputs.nixpkgs-lib-extensions.lib
environment.systemPackages = [
  (extLib.interceptingWrapper pkgs {
    package = pkgs.home-manager;
    binary = "home-manager";
    # detach only `home-manager switch`; every other subcommand
    # (news, generations, ...) passes straight through
    shouldDetach = ''[ "''${1:-}" = "switch" ]'';
    label = "hm-switch";
  })
];
```

### Type

```
interceptingWrapper :: pkgs -> Attribute -> Derivation
```

### Arguments

- **pkgs**
  The package set used to build the wrapper and passed through to
  `detachedRun`.

- **package**
  The real package to wrap, e.g. `pkgs.home-manager`.

- **binary**
  Which binary inside `package` to shadow (`${package}/bin/${binary}`)
  -- also the wrapper's own `writeShellScriptBin` name, so it is what
  actually wins on `PATH`.

- **shouldDetach**
  Raw shell syntax for the condition to detach on, checked against the
  wrapper's own positional parameters (`$1`, `$@`, ...) -- e.g.
  `''[ "''${1:-}" = "switch" ]''`. True routes through `detachedRun`;
  false `exec`s the real binary with the same arguments. Not a
  Nix-modeled argv list: Nix cannot see the caller's real arguments,
  only shell can, at the moment the wrapper actually runs.

- **label**
  Passed straight through to `detachedRun` -- see its own doc comment.
  Default: `binary` (already a valid unit-name component).

- **extraEnv**
  Passed straight through to `detachedRun`. Default `[ ]`.

- **extraProperties**
  Passed straight through to `detachedRun`. Default `[ ]`.
