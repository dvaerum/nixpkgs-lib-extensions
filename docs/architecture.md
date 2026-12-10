# Architecture

Contributor notes: how the repository is laid out and how a hosts
attrset becomes systems and homes. Consumers should read
[getting-started.md](getting-started.md) instead; this page is for
working ON the library.

## File layout

```
lib/
  default.nix       the loader: names every public file, assembles the
                    lib as a fixed point. The `namespacePaths` list IS
                    the public surface -- dropping a file into a folder
                    publishes nothing until it is named there (checked
                    against the on-disk tree by the exports test).
  attrsets/         recursiveMerge
  strings/          stringToTitle, renderMustache (mustache.nix --
                    vendored third-party Mustache template engine,
                    nix-mustache; internal/mustache/ is the vendored
                    implementation, kept byte-identical to upstream
                    (excluded from nixfmt) -- see its own
                    ACKNOWLEDGEMENT.md for provenance and license)
  imports/          importIfNix / importIfNixOr, readIfPlain /
                    readIfPlainOr (git-crypt-friendly), discoverPatches
  systemd/          detachedRun, interceptingWrapper
  disko/            declareZfsRootDisk, declareZfsDataDisk (+ operational
                    README.md); internal/hardware-key.nix is the
                    hardware-identity key scheme and internal/vdevs.nix
                    the `vdevs` validation, each shared by both
                    (declareZfsRootDisk also uses internal/sync-boot-script.nix
                    + scripts/sync-boot-mirrors.sh to copy /boot to mirrors)
  nixos/            the builders -- what this repo is about
    build-configurations.nix        buildConfigurations
    build-nixos-configurations.nix  buildNixosConfigurations
    build-home-configurations.nix   buildHomeConfigurations
    discover-user-registry.nix      discoverUserRegistry (the users tree)
    mk-nixos-system.nix             mkNixosSystem (public face)
    mk-home-configuration.nix       mkHomeConfiguration (public face)
    checks-for-configurations.nix   checksForConfigurations
    home-manager-bootstrap-module.nix  the login bootstrap module
    home-manager-auto-upgrade-module.nix  homeManagerAutoUpgradeModule
    system-auto-upgrade-module.nix  systemAutoUpgradeModule
    system-garbage-collect-module.nix  systemGarbageCollectModule
    normal-user-module.nix          default per-user account module
    scripts/                        the bootstrap, auto-upgrade and
                                    generation-retention shell scripts
    internal/         PRIVATE: never listed in the loader, reachable
                      only by direct import
      shared.nix      thin aggregator the builder files import
      hosts-args.nix  argument allowlists, hosts-attrset validation,
                      planHosts, the plan's two projections into builder
                      output (systemsFromPlan / userHomesFromPlan), and
                      userHomesStandalone (the plan-less
                      buildHomeConfigurations path)
      context.nix     mkContextCore / mkContext -- the expensive
                      `import nixpkgs` lives here
      inputs.nix      input conventions and inputContributions
      registry.nix    users-tree resolution and validation
      user-defaults.nix  per-user users/<u>/_defaults.nix overrides
      mk-system.nix   mkSystem (the mkNixosSystem implementation)
      mk-home.nix     mkHome (the mkHomeConfiguration implementation)
      ext-options.nix the nixpkgsLibExtensions.* options module
      module-level.nix  the module-level/flake-level lib split
      priorities.nix  the builder's own option-definition priority
      home-gcroots-tmpfiles.nix  the per-user gcroots directory
                      (systemd.tmpfiles.settings) shared by mk-system.nix
                      and the bootstrap module
      flake-nix-config.nix  the building flake's nixConfig as both
                      auto-upgrade engines see it: what Nix ignores
                      without --accept-flake-config, and the warning
      bootstrap-script.nix  wiring for scripts/ -- as are
      auto-upgrade-script.nix, system-auto-upgrade-script.nix and
      garbage-collect-script.nix and home-gc-root-script.nix (the
      home-independent GC root a standalone home writes), each building the writeShellApplication
      wrappers its module and its check both use
checks/             eval-time tests (builders/tests/*.nix), VM tests,
                    fixtures, and the example that doubles as the
                    flake template
docs/lib.md         GENERATED from doc comments (scripts/gen-docs.sh);
                    `nix run .#gen-docs` rebuilds it, a check diffs it
```

Every file the loader names takes one calling convention,
`{ lib, self, ... }`: nixpkgs' `lib`, and `self` -- the fully
assembled extension lib (a fixed point), so a file can call a sibling
without importing it. (`lib/default.nix` is the loader itself, and the
`internal/*-script.nix` builder helpers take `pkgs` plus the packages a
check swaps out -- none of these go through that convention.)

## From a hosts attrset to systems and homes

```mermaid
flowchart TD
    Call(["buildConfigurations hosts<br/>(or buildNixosConfigurations alone)"])
    Standalone(["buildHomeConfigurations args<br/>(flat args, no hosts attrset)"])
    Stand2["userHomesStandalone"]
    Plan["planHosts<br/>(hosts-args.nix)"]
    PlanData["plan = { &lt;hostname&gt;: { args; core; registry; } }"]
    Systems["systemsFromPlan"]
    Homes["userHomesFromPlan"]
    MkSystem["mkSystem core args<br/>(mk-system.nix)"]
    MkHome["mkHome core args<br/>(mk-home.nix, per 'user' and 'user@host')"]

    Call --> Plan --> PlanData
    PlanData --> Systems --> MkSystem
    PlanData -- "buildConfigurations only" --> Homes --> MkHome
    Standalone --> Stand2 --> MkHome
```

`planHosts` does four things:

1. `splitHostsArgs`: validate every key against the allowlists,
   split off `_defaults` and `_groups`; ALL complaints are collected
   and thrown together.
2. merge per host: `_defaults`, then the host's `_groups` layer
   (selected by `effectiveGroup`), then the host entry; the host's
   `extra` slot ADDS on top (lists concatenate, attrsets merge).
3. core sharing: hosts are grouped into equivalence classes over the
   CORE arguments (`coreArgNames` -- derived from `mkContextCore`'s
   formals, never hand-listed); ONE `mkContextCore` per class.
4. ONE users-tree scan for the whole plan, from `_defaults`' own
   `rootPath`/`loginFlakeRef`/`traceDiscoveredUsers` alone (never a
   host's or `_groups`' own values for these three) -- shared
   verbatim as `registry`/`args.usersTree` by every host, so a
   consumer of the plan never rescans. `buildNixosConfigurations`'s
   doc comment states the consumer-facing consequence.

`systemsFromPlan` calls `mkSystem core args` per host: it builds the
context (`mkContext core`: lib, pkgs, specialArgs, collected modules)
and picks one of two evaluation routes -- route A,
`nixpkgs.lib.nixosSystem`, for an unpatched nixpkgs flake; route B,
`eval-config` imported from the selected tree, for a patched tree or a
nixpkgs input exposing no `lib.nixosSystem` -- a check pins both
routes to the same derivation. `userHomesFromPlan` calls `mkHome core args`
per user -- a host-less `"<user>"` home from their directory alone,
plus `"<user>@<host>"` for each `hosts/<host>/` override WHOSE HOST THE
PLAN DECLARES -- sharing the
same `mkContext` core and producing `homeManagerConfiguration`s.

`buildHomeConfigurations` does NOT go through the plan: it is a flat
argument set with no hosts attrset, so `userHomesStandalone` builds one
`mkContextCore` directly and takes the host dimension from the tree
(`discoverHostsForUser`) rather than from declared hosts.

The direct builders (`mkNixosSystem`, `mkHomeConfiguration`) validate
their arguments and call the same `mkSystem`/`mkHome` with
`core = null`, meaning "compute your own" -- only a plan ever passes a
prebuilt core, which is how a fleet shares one nixpkgs evaluation.

`mkContextCore` (context.nix) is the host-INDEPENDENT part: the
package set, the extended lib, and everything auto-collected from the
inputs (inputs.nix decides what each input contributes and how
`inputContributions` narrows it). `mkContext` adds the thin per-host
layer: specialArgs, plus the guard that throws if a host's own
`specialArgs` redefines a reserved name -- builder-owned (`inputs`,
`rootPath`, `extLib`, `builderPkgs`), option-backed (`hostname`,
`tags`, ...) or the module system's own (`pkgs`, `lib`, ...). The
builder-derived per-host values reach
modules as the `nixpkgsLibExtensions.*` options (ext-options.nix),
imported into every system and every home.

## Things that are enforced, not remembered

- `nix fmt` / `nix run .#gen-docs` (the README's "Working on this
  repo") -- the formatting and docs-up-to-date checks run the exact
  same scripts.
- The loader's path list, the core-argument list, the `coreDefaults`
  table (context.nix's default value for each CORE argument --
  `patches`, `overlays`, `nixpkgsConfig`, ...), the argument allowlist
  and its documentation bullets, and the guide's options table are all
  pinned by eval-time assertions in
  checks/builders/tests/ -- each one is a pair of things that used to
  be able to drift apart.
- Three HAND-WRITTEN lists, gated because each one went stale in
  practice: README's export enumeration and this file's map above
  (`docs-integrity` RULES 6 and 7), and `mkNixosSystem`'s argument list
  (`mk-nixos-system-arguments-documented`). No generator rebuilds
  these; adding a `lib/nixos/` file or a builder argument means editing
  them by hand, and the build says so if you forget.
