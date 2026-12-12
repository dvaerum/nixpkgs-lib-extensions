# nixpkgs-lib-extensions

A library for building a fleet of NixOS hosts and their home-manager
homes from one declarative description: a hosts attrset plus a `users/`
directory tree. The extra `nixpkgs.lib` helpers it grew out of are
still included, but the builders are what this repo is about.

**Documentation:**

- [docs/getting-started.md](docs/getting-started.md) — walkthrough of the
  NixOS/home-manager builders: concepts, recipes, gotchas
- [docs/lib.md](docs/lib.md) — generated API reference for every function
- [docs/architecture.md](docs/architecture.md) — contributor notes: file
  layout and the plan -> core -> mkSystem/mkHome flow

## The NixOS / home-manager builders

Build your `nixosConfigurations` and standalone `homeConfigurations`
from one `users/` directory tree. One `buildConfigurations` call
produces both outputs from one hosts attrset. See
[docs/lib.md](docs/lib.md) for the full reference of
`buildConfigurations`, `buildNixosConfigurations`,
`buildHomeConfigurations`, `checksForConfigurations`, `mkNixosSystem`,
`mkHomeConfiguration`, `discoverUserRegistry`,
`homeManagerBootstrapModule`,
`normalUserModule`, `homeManagerAutoUpgradeModule`,
`systemAutoUpgradeModule` and `systemGarbageCollectModule`.

The quickest start is the flake template — a complete, working example
(it is evaluated by this repo's own `nix flake check`, so it cannot rot):

```
nix flake init -t github:dvaerum/nixpkgs-lib-extensions
```

Highlights:

- A `users/` directory tree declares the users -- one directory each,
  with `home.nix` and/or `configuration.nix`, plus `hosts/<host>/`
  subdirectories carrying the same two files for one host. A host's
  `users` argument selects which of the tree apply to it. See
  [The users tree](docs/getting-started.md#the-users-tree).
- Home outputs are keyed by user: `homeConfigurations."alice"` (usable
  on any machine) and `"alice@laptop"` where she has a per-host
  override.
- Each host's own config is found by convention:
  `hosts/<hostname>.nix` or `hosts/<hostname>/configuration.nix`.
- Arguments shared by every host go in one `_defaults` entry; host
  entries override per argument, and unknown keys throw instead of
  being silently ignored. The users tree is the one exception to
  per-host overriding -- see `buildNixosConfigurations`'s doc comment.
- User accounts are created automatically (`normalUserModule`), and
  each home activates by one of two mechanisms: with the system, or on
  first login for users listed in `loginHomes`. See
  [Two home mechanisms](docs/getting-started.md#two-home-mechanisms).
  A `home.nix` shared between flakes must not depend on a source's own
  builder arguments: see [Writing a home.nix that works in every
  mechanism](docs/getting-started.md#writing-a-homenix-that-works-in-every-mechanism).
- NixOS modules, overlays, home-manager modules and lib extensions
  exported by your flake inputs are wired in automatically. See
  [What your inputs contribute automatically](docs/getting-started.md#what-your-inputs-contribute-automatically).

## Stability

The library is pre-1.0: breaking changes happen without compatibility
shims, and the documentation describes only the current API. Every
function is reachable both flat (`extLib.buildConfigurations`) and
namespaced (`extLib.nixos.buildConfigurations`); the **flat names are
the canonical surface** -- the docs and examples use them -- and the
namespaced duplicates exist for discoverability.

## What else is in here

- `declareZfsRootDisk` (disko): a complete ZFS root disk as one call —
  GPT partitions, pool, standard datasets plus one per user, optional
  encryption and extra datasets; a mirrored or raidz root with
  `vdevs`, booting from any surviving disk.
  [lib/disko/README.md](lib/disko/README.md) collects the operational
  notes that go with it, such as the hybrid MBR a Raspberry Pi bootrom
  needs to find its firmware partition on a GPT disk
  (`legacyBoot = true`, plus the manual fallback).
- `importIfNix` / `importIfNixOr`: friendly to git-crypt (see
  `readIfPlainOr`'s doc comment, `docs/lib.md`, for what git-crypt
  does to a checkout without the decryption key). A `private.nix`
  that is an encrypted blob in the checkout (CI without the
  git-crypt key) evaluates to a default value with a warning instead
  of breaking evaluation -- provided IFD is enabled, since the probe
  is a during-evaluation build; under
  `--no-allow-import-from-derivation` it fails instead. See
  `importIfNixOr` in `docs/lib.md`.
- `readIfPlain` / `readIfPlainOr`: the same idea for a file that isn't
  Nix -- a plain secret or token. Reads it as a string when it's real
  plaintext, or returns a default (empty string, or your own) when
  it's still git-crypt ciphertext.
- `discoverPatches` / `discoverUserRegistry`: read a directory into
  something the builders consume -- a `patches` list from a `patches/`
  folder, or the users tree from a `users/` folder -- classifying each
  entry and warning about ones that look wrong.
- `detachedRun` / `interceptingWrapper` (`lib.systemd`): run a command
  in a transient `systemd-run --user` unit so it survives its own
  side effects. Built for `home-manager switch`, whose activation can
  restart the very unit the calling shell lives in.
- Small string/attrset helpers (`stringToTitle`, `recursiveMerge`).

## Working on this repo

Two things are generated or enforced rather than hand-maintained, and
`nix flake check` fails when either has drifted. Nothing fixes them for
you, so run both before pushing:

```
nix fmt              # nixfmt the tree             (check: formatting)
nix run .#gen-docs   # rebuild docs/lib.md from    (check: docs-up-to-date)
                     # the doc comments in lib/
```

Three lists are hand-maintained and build-gated rather than generated,
so running the two commands above is not enough on its own: a new
`lib.nixos` export must be added to the reference sentence earlier in
this file, a new `lib/nixos/` file to the map in
[docs/architecture.md](docs/architecture.md), and a new builder
argument to `mkNixosSystem`'s own argument list. `nix flake check`
names whichever one you missed.

The full suite is `nix flake check`; three of its checks boot a VM and
need `/dev/kvm`.

## Use the extra library on its own

Three host examples for including the extra library in a NixOS config
without the builders.

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    nixpkgs-lib-extensions = {
      url = "github:dvaerum/nixpkgs-lib-extensions";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, nixpkgs-lib-extensions, ... }:
  let
    system = "x86_64-linux";

  in {
    # Directly import into `lib` via the overlay -- the standard
    # `final: prev: delta` shape `lib.extend` composes, the same
    # form any other flake's overlay takes
    nixosConfigurations.host_1 = nixpkgs.lib.nixosSystem {
      inherit system;

      lib = nixpkgs.lib.extend
        nixpkgs-lib-extensions.libOverlays.default;

      modules = [
        ./configuration.nix
      ];
    };

    # Expose the extra library as `extLib` to the function args
    nixosConfigurations.host_2 = import "${nixpkgs}/nixos/lib/eval-config.nix" {
      inherit system;

      specialArgs = {
        extLib = nixpkgs-lib-extensions.lib;
      };

      modules = [
        ./configuration.nix
      ];
    };

    # Same as for `host_1` just an example where `eval-config.nix` is used
    # instead of lib.nixosSystem
    nixosConfigurations.host_3 = import "${nixpkgs}/nixos/lib/eval-config.nix" {
      inherit system;

      lib = nixpkgs.lib.extend
        nixpkgs-lib-extensions.libOverlays.default;

      modules = [
        ./configuration.nix
      ];
    };
  };
}
```
