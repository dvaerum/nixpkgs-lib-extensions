# Getting started with the NixOS / home-manager builders

This guide takes you from nothing to a NixOS host with provisioned
users, using the builders from this repo. The API reference for every
function lives in [lib.md](lib.md); this document explains the concepts
and the workflow.

## What you get

- A **`users/` directory tree** declares your users: one directory per
  user holds their home config, their system-level config (groups,
  account settings), and any per-host overrides.
- Each **host** is one attrset entry; its machine config is found by
  file convention.
- Login accounts are **created automatically**, each with a private
  primary group.
- Each user's home is activated by ONE of two mechanisms, chosen per
  user: **with the system** (default -- home-manager's NixOS module,
  applied by `nixos-rebuild switch`) or **on first login** (users
  listed in `loginHomes` -- a systemd user service runs
  `home-manager switch` in the background).
- NixOS modules, home-manager modules, overlays and lib extensions
  exported by your flake inputs are **wired in automatically**.

The pieces above, at a glance:

```mermaid
flowchart TD
    Tree["users/ tree<br/>one directory per user (+ optional hosts/&lt;host&gt;/)"]
    Hosts["hosts attrset<br/>_defaults + _groups + per-host entries"]
    Build(["buildConfigurations"])
    Nix["nixosConfigurations.&lt;host&gt;<br/>one full system per host"]
    Home["homeConfigurations.&lt;user&gt;<br/>(and &lt;user&gt;@&lt;host&gt; where an override exists)"]
    Deployed(["running host"])

    Tree --> Build
    Hosts --> Build
    Build --> Nix
    Build --> Home
    Nix -- "nixos-rebuild switch" --> Deployed
    Home -- "home-manager switch,<br/>on first login" --> Deployed
```

## Quick start

Everything here is flakes-based, so Nix must have the `nix-command`
and `flakes` experimental features enabled (e.g.
`experimental-features = nix-command flakes` in your `nix.conf`).

Scaffold a working setup into an empty directory:

```
nix flake init -t github:dvaerum/nixpkgs-lib-extensions
git init && git add .
```

(`git add` matters: files a flake cannot see do not exist. A new
`home.nix` that was never `git add`ed is skipped silently.)

You now have:

```
flake.nix              two hosts; users come from users/
hosts/
  laptop.nix           host config, file form
  server/
    configuration.nix  host config, directory form
users/
  alice/               home.nix -- on every host
    home.nix
  dave/                home AND system config
    home.nix
    configuration.nix
  eve/                 system-only user (no home)
    configuration.nix
  frank/               on every host ...
    home.nix
    configuration.nix
    hosts/laptop/      ... plus these extras, merged, on laptop
      configuration.nix
  bob/ carol/ grace/   further shapes, see the users tree
```

**Make it real before building**, in two places:

1. The scaffolded **host files** are placeholders (a fake root
   filesystem, no boot loader). Note that this still *activates* --
   it does not fail safe -- so replace the contents of
   `hosts/laptop.nix` with your machine's actual config first,
   typically an import of its `hardware-configuration.nix` plus a boot
   loader.
2. The scaffolded **users/ tree** creates six real accounts (alice,
   bob, dave, eve, frank, grace) with their groups and, for the
   `loginHomes`, their bootstrap services. Replace those directories
   with your own users before the first switch.

A host file then looks like:

```nix
{ ... }:
{
  imports = [ ./laptop-hardware.nix ];
  boot.loader.systemd-boot.enable = true;
  system.stateVersion = "26.11";
}
```

Then build and activate the host:

```
nixos-rebuild switch --flake .#laptop
```

This builds the system INCLUDING the homes of every user not listed in
`loginHomes` -- those activate right there, with the switch. Users
listed in `loginHomes` are left out of the system and activated on
their first login by the bootstrap service instead.

Independently of that split, a user with a `home.nix` of their own is
also exported as a flake output -- `homeConfigurations."alice"`, plus
`"alice@laptop"` where she has a per-host override for a host this
flake declares (a user whose ONLY override is for an undeclared host
gets nothing here; see [The users tree](#the-users-tree) for every
output shape). For a `loginHomes` user that output is what the
bootstrap applies; for everyone else it is simply also buildable by
hand. Either way you normally never run `home-manager` yourself.

## The users tree

Users are declared by a **directory tree**, not an attrset. One
directory per user under `users/`, and that is the whole declaration:

```
users/
  alice/
    home.nix             alice's home-manager config, on every host
  dave/
    home.nix
    configuration.nix    NixOS config for dave: groups, account tweaks
  eve/
    configuration.nix    system-only user: an account, no home
  frank/
    home.nix             applies everywhere ...
    configuration.nix
    hosts/
      laptop/
        configuration.nix   ... plus this, MERGED, on `laptop` only
  bob/
    hosts/
      laptop/
        home.nix         bob exists on `laptop` and nowhere else
```

Each directory may contain one or both of:

- `home.nix` -- the user's home-manager configuration
- `configuration.nix` -- NixOS config for that user: extra groups,
  account tweaks, anything system-level

A directory with only `configuration.nix` is a **system-only user**:
account and groups, but no home configuration and no bootstrap.

One rule covers every case:

> A user's directory applies on **every** host. A `hosts/<hostname>/`
> subdirectory applies on **that** host and **merges** on top. A user
> with *only* `hosts/` subdirectories exists on those hosts and nowhere
> else.

```mermaid
flowchart TD
    A(["resolving user U on host H"]) --> B{"users/U/ has home.nix<br/>or configuration.nix?"}
    B -->|yes| C["that applies"]
    B -->|no| D["nothing applies yet"]
    C --> E{"users/U/hosts/H/ exists?"}
    D --> E
    E -->|yes| F["it MERGES on top<br/>(host-specific over shared)"]
    E -->|no| G["whatever applied above --<br/>and if that was nothing,<br/>U is not on H at all"]
    F --> H(["result"])
    G --> H
```

That produces two shapes of home output:

| What the user has | Outputs |
|---|---|
| `home.nix` only | `homeConfigurations."alice"` -- one home, usable on any machine |
| `home.nix` + any `hosts/laptop/` override | **both** `"frank"` and `"frank@laptop"` (frank's override is a `configuration.nix`) |
| only `hosts/laptop/home.nix` | `"bob@laptop"` only |
| only `configuration.nix` in `hosts/laptop/` | no home, but an account on `laptop` |
| only `configuration.nix` | no home output (account only) |

Both keys when both exist is deliberate: `"frank"` is the
default-anywhere profile, buildable on a machine the tree has never
heard of, and `"frank@laptop"` is that profile with the laptop
override merged in. Adding one machine-specific override must not
silently remove the ability to `home-manager switch --flake .#frank`
everywhere else.

### Per-user builder arguments

`buildHomeConfigurations`/`buildConfigurations` build every home from
ONE argument set (or one per host), so there is no per-user `system` to
write in your flake -- which is a real gap for a home-less-than-a-host
key like `"alice"` above: which architecture should it build for?

`users/<u>/_defaults.nix` (and its `users/<u>/hosts/<h>/_defaults.nix`
companion) answers that from the tree instead:

```nix
# users/alice/_defaults.nix -- a plain attrset is enough
{
  system = "aarch64-linux";
}
```

A function form receives builder context (`inputs`, `rootPath`,
`extLib`, `username`, `hostname`, and nixpkgs' own plain `lib` -- not
this library's extended one) for the cases a constant can't cover. When
this user's tree came from another flake (a `loginFlakeRef` source --
see [Where the tree is read from](#where-the-tree-is-read-from)),
`rootPath` and `inputs` here are that source's own, exactly like its
`home.nix`/`configuration.nix` -- so a `_defaults.nix` doing `(rootPath
+ /shared/x.nix)` resolves against the source's tree, not the
consumer's -- in every evaluation of the file, including the host's
account-kind detection (`isSystemUser`/`isNormalUser`).

The values come from three layers, lowest first: the arguments the
builder was **called** with (what the source or the `_defaults` of the
hosts attrset passed), then the base `users/<u>/_defaults.nix`, then
`users/<u>/hosts/<h>/_defaults.nix`. At every layer a **bare key replaces**
what the layers below hold and `extra.<key>` **adds** to it (lists
concatenate, attrsets merge). Both files accept `extra`; it takes the list
and attrset keys (`homeModules`, `overlays`, `specialArgs`, `tags`,
`nixpkgsConfig`, `allowedUnfreePackages`, `permittedInsecurePackages`) and
rejects the scalar ones (`system`, `homeAutoUpgrade`,
`homeAutoUpgradeFlakeRef`, `isSystemUser`, `isNormalUser`), which are set bare.
A bare key in the host-layer file also drops the base file's `extra` for
that key, since it replaces everything below it.

**A bare `homeModules`/`overlays` in a source user's base `_defaults.nix`
replaces that source's builder-level list for that user; use
`extra.<key>` to add.**

```nix
# example-home-config/users/ana/_defaults.nix -- ADD to what the source's
# own buildHomeConfigurations call passed, instead of replacing it
{
  extra.homeModules = [ ./ana-extras.nix ];
}
```

What each key does depends on who builds the home. The file is read the
same way everywhere:

| Key | Standalone home (consumer-built) | System-managed home (host) |
|---|---|---|
| `homeModules` | applied | applied to that user only, after the modules of the source and its inputs |
| `overlays` | applied | applied to that user's private `pkgs`, after the overlays of the source and its inputs (`sourceOverlayMode = "scoped"`; with `"shared"` not applied, with a warning); a user with no overlays anywhere gets no private `pkgs` |
| `specialArgs` | applied | merged over the source's recovered ones for that user (the user's value wins), usable inside `imports`; the library's reserved names throw |
| `isSystemUser`, `isNormalUser` | only feed `nixpkgsLibExtensions.systemUsers`/`normalUsers` | decide the user's NixOS account (base file only) |
| `tags`, `homeAutoUpgrade`, `homeAutoUpgradeFlakeRef` | applied | no effect: the host's `tags` reach every home, and a system-managed home never gets an auto-upgrade timer |
| `system`, `nixpkgsConfig`, `allowedUnfreePackages`, `permittedInsecurePackages` | applied (`system` disagreeing with a declared host throws, naming both) | **host-owned, not applied**: a source user's file that sets one warns once per user ([Unfree packages: the host decides](#unfree-packages-the-host-decides)); `warnDroppedFromSource = false` in the source's wrapper silences it. A user of the consumer's own tree is not warned |

When the source built that user's home with this library's builder, the
`overlays` and `homeModules` it was built with -- this file's included -- are
[recorded](#what-the-sources-own-builder-call-gives) and applied instead, so
the host does not apply the file's two keys a second time.

On a host the builder's call is not known per user, so a bare key there
adds as well as `extra` does, on top of what [the source
brings](#what-a-source-flake-brings) -- unless the source's home was built by
this library's builder, in which case the record already holds the call and
the file merged as above.

A user with no `_defaults.nix` costs nothing. On a host the file is read
only for users on that host, and its `homeModules`, `overlays` and
`specialArgs` are the user's own layer on top of what [the source
brings](#what-a-source-flake-brings): the source's modules and overlays
first, the user's last.

```nix
# example-home-config/users/ana/_defaults.nix -- only ana needs these
{ rootPath, ... }:
{
  homeModules = [ (rootPath + "/modules/ana-extras.nix") ];
  overlays = [ (final: prev: { ana-tool = final.callPackage (rootPath + "/pkgs/ana-tool.nix") { }; }) ];
}
```

On a host that takes `ana` from `example-home-config`, only `ana`'s home
gets `ana-extras.nix` and `pkgs.ana-tool`; the source's other users and the
host's own `pkgs` do not. See `mkNixosSystem`'s own reference entry
for the complete list of keys and the merge rule.

A host-less home's `system` resolves in order: its own file, else the
fleet's `_defaults.system`, else building it throws rather than
guessing.

### Where the tree is read from

`rootPath` (default: your flake, `inputs.self`) -- or `loginFlakeRef`
when the homes live in **another** flake. That second form is what
makes a shared, multi-flake setup work with no per-consumer wiring:

```nix
# home-manager-config/flake.nix -- owns users/dennis, users/root, ...
# the users/ directory IS the declaration; nothing to export

# the consuming NixOS flake
mkNixosSystem {
  loginFlakeRef = inputs.home-manager-config;
  # ...
};
```

Each build announces what it found (silence it with
`traceDiscoveredUsers = false;`):

```
trace: nixpkgs-lib-extensions: buildConfigurations: users discovered in
/nix/store/.../users: dennis, root -- expected? Silence with
`traceDiscoveredUsers = false;`.
```

A `loginFlakeRef` that is a flake-ref **string** (`"/etc/nixos"`, a
mutable checkout -- see [Two home mechanisms](#two-home-mechanisms))
cannot be read at evaluation time, so no users are discovered from it.

### Combining several trees on one host

A single `loginFlakeRef` value (as above) **replaces** `rootPath`'s
tree entirely -- for the common "all my homes live in one other flake"
case. To instead **add** users from one or more trees you do not fully
control alongside your own -- say `dennis` lives in this flake, `per`
lives in one repo, and `bo` in another -- give `loginFlakeRef` a
**list**:

```nix
mkNixosSystem {
  # ...
  # rootPath's own tree (dennis, here) always applies and is always
  # trusted; loginFlakeRef only decides what gets ADDED to it. Two
  # DIFFERENT sources here -- the same source named twice would make
  # every username in it ambiguous (see the collision throw below).
  loginFlakeRef = [
    inputs.per-flake                                    # untrusted (default)
    { source = inputs.bo-flake; allowNixosConfig = true; }  # explicitly trusted
  ];
};
```

`allowNixosConfig` governs ONE thing: whether that source's
`configuration.nix` files are imported. They run with full,
unrestricted NixOS module authority -- `security.*`, arbitrary
`imports`, anything -- so a repo you don't fully control does not get
that by default. `home.nix` and the account itself are never gated by
it: an untrusted user still gets a real account and their home applies
normally, just not their own `configuration.nix` content. **This
default is `false` everywhere `loginFlakeRef` is used, including a
bare, non-list value.** The same username discovered in
more than one source throws (ambiguous -- pick one source per user).

This is a separate concern from the login bootstrap: `loginFlakeRef`
as a list only affects account/`configuration.nix`/`home.nix`
discovery for **system-managed** users. The login bootstrap itself
still resolves one shared flake for every `loginHomes` user on a host,
so a list `loginFlakeRef` throws at build time if the host also has a
`loginHomes` user actually needing resolution there (naming someone in
`loginHomes` who has no home on this host does not trigger it) -- keep
multi-tree users system-managed, or use a single value on a host with
login-managed users.

### What a source flake brings

A source flake given as `loginFlakeRef` (the single-source example in
[Where the tree is read from](#where-the-tree-is-read-from):
`loginFlakeRef = inputs.home-manager-config;`) brings its own context to
the users discovered in it. Nothing has to be published; the library reads
the flake value:

| What the source's files need | Where it comes from | Details |
|---|---|---|
| `rootPath` | the source's own tree, per user (`home.nix`, `configuration.nix`, `_defaults.nix` and whatever they import by path) | below |
| `inputs` (module argument) | the source's own `inputs` plus its own flake value as `self`, per user, like `rootPath` | below |
| `specialArgs` | recovered from the source's `homeConfigurations` | [A source's own specialArgs](#a-sources-own-specialargs) |
| home modules of its inputs | the source's own `inputs`, never the consumer's | [Which input modules a home gets](#which-input-modules-a-home-gets) |
| overlays of its inputs | the source's own `inputs`, on a package set private to that source's users | [The overlays of a source's inputs](#the-overlays-of-a-sources-inputs) |
| the `overlays` and `homeModules` its own builder call was given | recorded in the source's built home, applied to that source's users only | [What the source's own builder call gives](#what-the-sources-own-builder-call-gives) |
| its own `homeModules.default`, `overlays.default` | flake outputs, applied to that source's users only; used only when nothing is recorded | [A source's own outputs](#a-sources-own-outputs) |
| a user's own `homeModules`, `overlays`, `specialArgs` | `users/<u>/_defaults.nix`, a layer for that user alone, on top of everything above | [Per-user builder arguments](#per-user-builder-arguments) |
| permission to use unfree packages | **not** brought: the host's `allowedUnfreePackages` decides | [Unfree packages: the host decides](#unfree-packages-the-host-decides) |

`rootPath` is the source's `outPath`; `inputs.self` is the source's flake
value, never the consumer's. Both are spliced into the files of the
source's users only: a system-managed `home.nix` and what it imports by
path, a trusted `configuration.nix`, a `_defaults.nix` function file and a
consumer-built standalone home. The consumer's own users' files and the
host's modules keep the consumer's `inputs`. A source given as a plain path
or a string does not say where its own tree starts, and a flake value
without usable `inputs` has none to give: both keep the consumer's
`rootPath` and `inputs`. This holds for every build mechanism below.

On top of that, a source user's own `users/<u>/_defaults.nix` adds a
layer for that user alone: its `homeModules` after the source-level ones,
its `overlays` last, its `specialArgs` over the recovered ones ([Per-user
builder arguments](#per-user-builder-arguments)).

What it does **not** bring: `nixpkgs`, `lib`, `home-manager` and the
package set's configuration (unfree permissions included) stay those of
whoever builds the home -- the host for a system-managed home, the
consumer's call for a consumer-built standalone one. The package set
itself is the host's plus, for a source's users only, the overlays the
source brings ([of its inputs](#the-overlays-of-a-sources-inputs) and
[its own](#a-sources-own-outputs)).
A home that genuinely needs the nixpkgs revision of the source's own
inputs must be login-managed: add it to the host's `loginHomes`, and
`home-manager switch --flake <loginFlakeRef>#<user>` then activates the
home the source's own `homeConfigurations` holds, built by the source
itself.

Per-source keys of the wrapper `{ source; ... }` form of `loginFlakeRef`
(an unknown key throws):

| Key | Default | Meaning |
|---|---|---|
| `allowNixosConfig` | `false` | import the source's `configuration.nix` files ([above](#where-the-tree-is-read-from)) |
| `sourceOverlayMode` | the host's (`"scoped"`) | `"scoped"`: the overlays of the source's inputs and its own `overlays.default` apply to that source's users' homes only, on a package set private to each (one extra nixpkgs evaluation per such user; none when there is nothing to apply). `"shared"`: not applied, the host's `pkgs` stay the single source, and the build warns per user. Also a host-wide builder argument (also in `_defaults`/`_groups`); the wrapper wins |
| `warnDroppedFromSource` | `true` | `false` silences every warning about that source: the `"shared"` overlay warning, the cross-system specialArgs warning, the unreadable-home warning and the retired-output warning below |
| `inputContributions` | `{ }` | narrows what the source's inputs and its own outputs (`self`) contribute: [Selecting what an input contributes](#selecting-what-an-input-contributes) |

`loginContextMode` and `warnDroppedContext` were renamed to `sourceOverlayMode` and `warnDroppedFromSource`.

```nix
loginFlakeRef = [
  {
    source = inputs.home-manager-config;
    allowNixosConfig = true;
    sourceOverlayMode = "shared";
    inputContributions.self.overlays = null; # not the source's own overlay
    inputContributions.nur.overlays = null; # nor this input's overlays
  }
];
```

`inputContributions` has the schema and the validation of the builder
argument of that name, applied to the source's inputs (plus `self`, its own
outputs); an unknown input, channel or entry throws and lists the valid
ones. The consumer's own `inputContributions` decide what is applied
host-wide; the wrapper's only affect what the source adds privately to its
users. An overlay the host already collects from the same input (same
`outPath`) stays in the host's `pkgs` and is not added again, so
`overlays = null` on the wrapper cannot remove it for that source's users
(the wrapper's `overlays` entry for such an input is ignored).

A user's [`_defaults.nix`](#per-user-builder-arguments) gets the same
`rootPath`, for the same reason: it is a file that came from the source.
A flake's own `rootPath` -- the tree its own users come from -- is never
treated as a foreign source for itself.

The home modules of the source's inputs are collected for its **home.nix**
files only. They are **never** collected for a `configuration.nix`: a
NixOS system is far more likely to already carry the SAME logical input
as the source, independently and without a `follows`, than a home-manager
module is -- collecting them once threw "option already declared" for a
real source. What a source's home.nix may rely on in every mechanism is in
[Writing a home.nix that works in every
mechanism](#writing-a-homenix-that-works-in-every-mechanism).

How each build mechanism uses a source's user:

```mermaid
flowchart TD
    A(["a user discovered in a loginFlakeRef source"]) --> B{"flake value,<br/>or path/string source?"}
    B -->|"path / string"| C["consumer's context unchanged"]
    B -->|"flake value"| D{"which build?"}
    D -->|"system-managed<br/>(mkNixosSystem host)"| E["host's pkgs / nixpkgs;<br/>source's rootPath and inputs, recovered<br/>specialArgs, input modules of ITS inputs (home.nix only),<br/>the modules its builder was given (else its homeModules.default),<br/>then the user's own _defaults.nix homeModules / specialArgs"]
    E --> H{"sourceOverlayMode"}
    H -->|"scoped (default)"| I["overlays of ITS inputs, the overlays its builder was given<br/>(else its overlays.default), then the user's own<br/>_defaults.nix overlays, on a private pkgs"]
    H -->|shared| J["overlay not applied,<br/>warning"]
    D -->|"consumer-built standalone<br/>(mkHomeConfiguration,<br/>buildHomeConfigurations)"| F["consumer's pkgs / lib / home-manager<br/>and builder arguments, plus the same<br/>source rootPath, inputs, specialArgs,<br/>modules, overlay"]
    D -->|"login-managed<br/>(loginHomes)"| G["the source's own homeConfigurations<br/>output, built by the source"]
```

#### Unfree packages: the host decides

Whether an unfree package may be built is a decision of whoever builds
and runs it, so it is the **host's** `allowedUnfreePackages` (or
`nixpkgsConfig`), never something a source can grant itself: a source's
own `allowedUnfreePackages` is neither carried to the host nor readable
by it. The same host configuration applies to the host's `pkgs`, to every
`config.nixpkgsLibExtensions.channels.<variant>` set and to a source
user's private `pkgs`. When a package is refused, nixpkgs' own error names
it ("Refusing to evaluate package 'claude-code-...' ... has an unfree
license"), so the host's owner can see exactly what to consent to. A source
should therefore list the unfree names its homes need in its own
README/docs.

Example: a source whose homes need `claude-code`, `claude-agent-acp`,
`context-mode` and `languagetool` documents those four names, and each
consumer that builds its users lists them:

```nix
extLib.buildNixosConfigurations {
  _defaults = {
    inherit inputs system;
    loginFlakeRef = [ inputs.example-home-config ];
    allowedUnfreePackages = [
      "claude-code"
      "claude-agent-acp"
      "context-mode"
      "languagetool"
    ];
  };
}
```

The source's own builder call keeps its own `allowedUnfreePackages` for
the homes it builds itself.

#### Migrating a source that publishes `nixpkgsLibExtensionsLoginContext`

The output `nixpkgsLibExtensionsLoginContext` is **no longer read**.
A source that still exports it gets one evaluation warning per source and
host (`warnDroppedFromSource = false` silences it); the output has no effect.
Every key it carried:

| Old key | Now |
|---|---|
| `rootPath` | automatic: the source's own tree. A different tree cannot be chosen any more |
| `inputs` (the home modules collected from them, and the module argument of its files) | automatic: the source's own `inputs` plus its own outputs as `self` |
| `specialArgs` | automatic: recovered from the source's `homeConfigurations`, [with its limits](#a-sources-own-specialargs). Values that exist only in the output cannot be chosen any more |
| `homeModules` | automatic when the source's homes are built by this library's builder (the builder's `homeModules` argument is recorded, [below](#what-the-sources-own-builder-call-gives)); otherwise export one as `homeModules.default` |
| `overlays` | automatic the same way (the builder's `overlays` argument); otherwise export one as `overlays.default`. The overlays of the source's inputs (for example `inputs.celler.overlays.default`) are now applied automatically; composing them into `overlays.default` by hand is no longer needed |
| `inputContributions` | the `inputContributions` key of the source's wrapper (selects among the source's inputs and `self`) |
| `nixpkgs`, `system`, `homeManager`, `patches`, `permittedInsecurePackages`, `nixpkgsConfig` | dropped: a system-managed home always shared the host's; a consumer-built standalone home uses the consumer's call arguments; a login-managed home is the source's own build |
| `allowedUnfreePackages` | dropped, and **not carried to the host**: the host lists the unfree names itself ([Unfree packages: the host decides](#unfree-packages-the-host-decides)) |
| a `pkgs.unstable`-style overlay for a newer package set | `config.nixpkgsLibExtensions.channels.<variant>`, backed by a `nixpkgs-<variant>` input of the consumer |
| `overlays` as a full swap of a consumer-built standalone home | dropped: the consumer's call arguments apply; the source's `overlays.default` is added on top |

Consumer-built standalone homes of a source that published a context used
to be built from the source's `nixpkgs`, `home-manager`, overlays and
`homeModules` alone. They now use the consumer's own. The home modules of
the source's inputs, `inputs`, `rootPath` and `specialArgs` are the same
as before.

### A source's own specialArgs

A source's `home.nix` files may take extra module arguments that its own
builder call passes as `specialArgs` (`{ servicePorts, ... }:`). When the
The library reads them from the source's own built home, so nothing needs
publishing:

- **Where:** `homeConfigurations."<user>@<host>"` if the source has it, else
  `homeConfigurations."<user>"`, read as `_module.specialArgs`. Names the
  library owns or the module system injects (`inputs`, `rootPath`,
  `extLib`, `builderPkgs`, `modulesPath`, `pkgs`, `lib`, `config`,
  `options`, `username` and the `nixpkgsLibExtensions.*` option names: the
  names reserved for `specialArgs`) are removed; what is left is the
  source's own values, nested attrsets and functions included. On the real home-manager-config source this equals what it
  publishes.
- **Reaches:** the user's
  `home.nix` and what it imports by path, **including an `imports` list
  decided by the argument**, and a trusted source's `configuration.nix`.
  Options or `_module.args` set by a module cannot do that last part
  (`_module.args` resolves only after module collection and recurses if used
  in `imports`).
- **Falls back to the consumer's own arguments**, silently, when the
  source has no `homeConfigurations`, has none for that user (a user with
  only a `configuration.nix`, or one the source did not build), is a path
  or string, or reading its home throws (a broken builder-level module in
  the *source's* own build must not break the consumer's).
- **Another system:** if the source's home was built for a different
  `system` than the host (read from its `pkgs`), derivation-valued
  arguments are dropped, at any depth of attrsets and lists (an attrset
  with an `outPath` that is not a derivation, such as a flake input, is
  kept and not searched), and one warning per source and host names the
  source, both systems and the dropped arguments
  (`warnDroppedFromSource = false;` in the source's wrapper silences it).
  Functions and plain data are kept. With equal systems nothing is dropped
  and nothing is warned.
- **Cost:** about 0.7 s per source on the real home-manager-config (the
  home's modules are collected, its `config` and package set are not
  evaluated), once per user, shared within a build. A home that was not
  built by this library works too: its `extraSpecialArgs` are what is
  recovered.
- **Limits:** only the output for that user is read, so a value that
  exists only in the source's own flake is not recovered, and the set
  cannot be chosen or overridden from the consumer's side. `_defaults.nix`
  function files never receive `specialArgs`, published or recovered.
- **A home that cannot be read:** if reading the source's home throws, nothing
  is recovered (its users then miss the arguments) and one warning names the
  source and home. The error message itself cannot be shown from the
  consumer's side; evaluate that home in the source. An infinite recursion
  aborts the evaluation. The warning also covers the [record of the source's
  builder arguments](#what-a-source-flake-brings).

### Which input modules a home gets

The `homeModules.default` of flake inputs are collected automatically
(see [What your inputs contribute
automatically](#what-your-inputs-contribute-automatically)).
Each home gets the modules of exactly ONE set of inputs, chosen by where
its user was discovered. Only the call's explicit `homeModules` and the
library's own modules (the `nixpkgsLibExtensions.*` options, the
`home.stateVersion` default, the auto-upgrade options) reach every home.

| The user was discovered in | Input modules the home gets |
|---|---|
| the consumer's own tree | the consumer's inputs |
| a flake source | that source's own `inputs` (narrowed by the wrapper's `inputContributions`) |
| a path or string source, or a flake value without `inputs` | the consumer's inputs |

```mermaid
flowchart LR
    CI["consumer's inputs"] --> CU["consumer-tree users<br/>path/string-source users"]
    SA["source A's inputs"] --> UA["source A's users"]
    SB["source B's inputs"] --> UB["source B's users"]
    EX["explicit homeModules +<br/>library modules"] --> CU
    EX --> UA
    EX --> UB
```

A source's own `homeModules.default` is collected too, as an input named
`self`: [A source's own outputs](#a-sources-own-outputs).

Because the two sets never meet in one home, an input the consumer and
a source both have under the same name cannot declare its options twice:
each side uses its own copy. If the source should use the consumer's
revision, say so in the consumer's `flake.nix`:

```nix
# consumer flake.nix
inputs = {
  sops-nix.url = "github:example/sops-nix";
  home-manager-config = {
    url = "github:example/home-manager-config";
    inputs.sops-nix.follows = "sops-nix"; # one copy of sops-nix for both
  };
};
```

### What the source's own builder call gives

A source whose homes are built by this library's builder
(`buildHomeConfigurations`, `mkHomeConfiguration`) needs nothing exported:
the `overlays` and `homeModules` it passes to that builder are recorded in
each built home as the read-only options `nixpkgsLibExtensions.sourceOverlays`
and `nixpkgsLibExtensions.sourceHomeModules`, exactly as given (after the
user's own `_defaults.nix` was merged in; not the overlays and modules
collected from inputs, not the library's own). A consumer reads them from the
source's `homeConfigurations."<user>@<host>"` (else `."<user>"`), like the
[recovered specialArgs](#a-sources-own-specialargs), and applies them to that
source's users only. Reading them evaluates the home's modules, not its
configuration, and the record does not change the home's derivation.

Where they sit, and what wins:

- **Order:** overlays of the source's inputs, then the recorded (else the
  exported) overlays, then the user's own
  [`_defaults.nix`](#per-user-builder-arguments) layer last; modules the same.
- **Recorded wins over exported, never both.** The recorded lists replace the
  source's exported `overlays.default`/`homeModules.default` for that user:
  two copies of a module would declare its options twice, and overlays
  cannot be compared to spot a duplicate. A recorded list that is empty
  falls back to the exported one. The wrapper's `inputContributions.self`
  can switch both off (`overlays = null`, `homeModules = null`); an explicit
  selection there (a list or `"*"`) picks exported entries instead.
- **The user's `_defaults.nix` layer is already in the record,** so its
  `overlays` and `homeModules` are not applied a second time -- on a host and
  in a consumer-built standalone home alike. The record is that of the source's
  `<user>@<host>` home when it has one, else of its host-less `<user>` home,
  which holds the base layer only. So a source that wants a per-host layer
  applied on a host must build `<user>@<host>`; with only `<user>`, the
  `overlays` and `homeModules` of `hosts/<h>/_defaults.nix` are not applied on
  that host (its `specialArgs` still are, and so is the whole layer for a
  channel whose record is empty).
- **The source is also a consumer input:** the consumer's collection still
  applies the source's exported `overlays.default` host-wide, and the recorded
  overlays are added for the source's users. An overlay that is both exported
  and passed to the builder is therefore applied twice for them: harmless for
  an overlay that only adds attributes, visible for one that accumulates.
- **Values come from the source's build:** recorded overlays and modules are
  the source's own values, so what they capture (its pinned inputs, for
  example a `nixpkgs-unstable` input) is the source's, not the consumer's.
- **`sourceOverlayMode = "shared"`:** recorded overlays are not applied and the
  warning names them; recorded modules still apply.
- **No record:** a hand-rolled home (`homeManagerConfiguration` directly), no
  `homeConfigurations`, or a source built by an older library version falls
  back to the exported outputs, silently.

```nix
# example-home-config/flake.nix -- nothing exported
homeConfigurations = extLib.buildHomeConfigurations {
  inherit inputs system;
  overlays = [ (final: prev: { greeter = final.callPackage ./pkgs/greeter.nix { }; }) ];
  homeModules = [ ./modules/greeting.nix ];
};
# a consumer host with loginFlakeRef = inputs.example-home-config: the
# source's users get the module, and pkgs.greeter on their private pkgs
```

### A source's own outputs

A source's own `homeModules.default` and `overlays.default` are applied
to **that source's users only** -- when the source's own builder call
recorded none for that user ([What the source's own builder call
gives](#what-the-sources-own-builder-call-gives)). The
library reads them like an input named `self` (the same default /
sole-entry rule and [`inputContributions`](#selecting-what-an-input-contributes)
as any input; the consumer narrows them with the source wrapper's
`inputContributions.self.<channel> = null`):

- `homeModules.default` joins each of the source's users' module list.
- `overlays.default` is applied, after the overlays of the source's
  inputs ([below](#the-overlays-of-a-sources-inputs)), on a `pkgs` private
  to each of the source's users' homes (`sourceOverlayMode = "scoped"`, the default);
  the host's `pkgs`, and every other home, are untouched, and a source
  without overlays costs no extra nixpkgs evaluation. With
  `sourceOverlayMode = "shared"` it is not applied and the build warns
  (`warnDroppedFromSource` silences it).
- A source that exports several `homeModules`/`overlays` entries and no
  `default` makes the collector throw for its users, as it does for any
  input; name the entry or switch it off in the wrapper's
  `inputContributions.self`.

```nix
# example-home-config/flake.nix
outputs = inputs@{ self, ... }: {
  homeModules.default = ./modules/greeting.nix;
  overlays.default = final: prev: { greeter = final.callPackage ./pkgs/greeter.nix { }; };
  homeConfigurations = extLib.buildHomeConfigurations { inherit inputs system; };
};
```

```nix
# consumer: `ana` comes from example-home-config, `cora` from its own tree
extLib.mkNixosSystem {
  inherit inputs;
  hostname = "laptop";
  system = "x86_64-linux";
  loginFlakeRef = [ inputs.example-home-config ];
}
# ana's home: the greeting module, and pkgs.greeter (on ana's pkgs only)
# cora's home: neither; the host's pkgs have no `greeter`
```

When the same flake is **also one of the consumer's own `inputs`**, the
consumer's top-level collection treats it as any input:

| | the consumer's own users | the source's users |
|---|---|---|
| `homeModules.default` | applied (their input modules are the consumer's) | applied once, from the source's own outputs |
| `overlays.default` | in the host's `pkgs`, i.e. **host-wide** | already in the host's `pkgs`, so not applied a second time |

So with the source as an input, its `overlays.default` reaches the whole
host. To keep it to the source's users, switch the consumer's collection
off: `inputContributions.example-home-config.overlays = null;` -- the
source's users then still get it, scoped. (Any `inputContributions`
entry on that input's `overlays` counts as the consumer reshaping it, so
the source's own is applied on top.)

### The overlays of a source's inputs

A source user's private `pkgs` gets the overlays of the source's **own
inputs**, the way its home gets those inputs' modules (strictly per
origin). In `sourceOverlayMode = "scoped"` (the default) each such home's
`pkgs` is the host's plus ONE `appendOverlays` holding, in this order:
the overlays collected from the source's inputs, then the source's own
`overlays.default` last (so the source can override what its inputs
add). A source whose inputs and own outputs bring no overlays costs no
extra nixpkgs evaluation.

The collection is the consumer's own (the same collector and rules as
[What your inputs contribute
automatically](#what-your-inputs-contribute-automatically)): an input's
`overlays.default`, else its only entry; a catalog of several entries and
no `default` throws until named. The source's wrapper `inputContributions`
narrows it per input: `overlays = null` switches that input's overlays off,
a name list picks entries, `"*"` takes all; an unknown name throws and
lists the valid ones.

```nix
loginFlakeRef = [
  {
    source = inputs.example-home-config;
    inputContributions.celler.overlays = null; # not celler's overlay
    inputContributions.nur.overlays = [ "default" ];
  }
];
```

When the consumer has the same input too:

| The consumer's input | A source user's `pkgs` |
|---|---|
| same `outPath` (whatever its name, for example through `follows`) | not applied again: it is already in the host's `pkgs` |
| same name, other `outPath` | the source's copy is applied on top for that source's users; the host's `pkgs` and the consumer's users are unchanged |
| none | applied, for that source's users only |

With `sourceOverlayMode = "shared"` none of this is applied, and the build
warns naming the source's inputs' overlays and its own `overlays.default`
(quiet when the host's `pkgs` already carry every attribute they add;
`warnDroppedFromSource = false` silences it). A path or string source, or a
flake value without `inputs`, gets nothing here. A consumer-built
standalone home applies the same list on the consumer's `pkgs`.

Overlays are applied to a package set, so add only new names there:
an overlay that replaces a nixpkgs attribute changes it for that source's
users.

### Limits: a source built with plain home-manager

A source is found by its **layout**, `users/<name>/home.nix`, not by
its `homeConfigurations` output: a source with `homeConfigurations` but
no `users/` tree adds no users, with no error and no warning (the
"users discovered" trace lists only the trees that have users). A
finished `homeConfigurations."<user>@<host>"` built with home-manager's
own `homeManagerConfiguration` holds the evaluated home, not the list of
modules it was built from, so a host cannot rebuild it system-managed on
its own `pkgs`.

```
                                     built by this library   built by plain home-manager
users/<u>/home.nix is discovered     yes                     yes (same layout rule)
only homeConfigurations, no users/   not discovered          not discovered
rootPath, inputs, input modules and
  overlays, its own exported outputs automatic               automatic (they come from the flake)
specialArgs                          recovered               recovered from its extraSpecialArgs
                                                             (needs a `<user>@<host>` or `<user>` output)
builder-level overlays/homeModules   recorded, applied       not recorded: export them as
                                                             overlays.default/homeModules.default
per-user _defaults.nix keys          applied (in the record) applied (read from users/<u>/_defaults.nix)
```

The module list cannot be recovered from the built home. The home's
`graph`, walked recursively, shows modules given as paths (by path) but
only a label for an inline module with `_file`, and `<unknown-file>`
for any other inline module, so recovery would silently drop part of
the config. Nothing else returns the modules: `options` holds evaluated
values, and `extendModules` re-evaluates on the home's own `pkgs`.
(Checked on one home-manager version.)

For a plain home-manager repo, pick one:

- keep its modules in `users/<name>/home.nix`, which is what this
  library discovers;
- export `homeModules.default` (and `overlays.default` if needed) and
  import it with `home-manager.users.<name>.imports` in a host module;
- list the user in `loginHomes`: the first login runs `home-manager
  switch --flake <ref>#<user>@<host>` (or `#<user>`) against the
  finished `homeConfigurations`, so the home works as it is. The user
  must still be found, so the source needs a `users/<name>/home.nix`
  (naming an undiscovered user in `users` throws); the source must be
  the one non-list `loginFlakeRef` (a list throws); and it must export
  `<user>@<host>` or `<user>` (otherwise evaluation throws).

### Selecting which users apply to a host

By default every user in the tree applies to every host. A host's
`users` argument narrows that:

```nix
hosts = {
  laptop = { };                      # every user in the tree
  server = { users = [ ]; };         # none of them
  build  = { users = [ "ci" ]; };    # just this one
};
```

A name that is not in the tree is a typo and throws. This narrows the
host's ACCOUNTS and its `"<user>@<host>"` homes; the host-less
`"<user>"` outputs come from the tree itself and are unaffected --
`server = { users = [ ]; };` still exports a host-less home for every
user in the tree, it just has no `server` account or `"<user>@server"`
override.

## Hosts

Each host is one entry in the hosts attrset you hand to
`buildConfigurations`; the key is the hostname. In your flake the full wiring looks like this (the scaffolded
`flake.nix` has this shape):

```nix
{
  inputs = {
    nixpkgs.url =
      "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixpkgs-lib-extensions = {
      url = "github:dvaerum/nixpkgs-lib-extensions";
      # avoid locking a second nixpkgs/home-manager
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
  };

  outputs =
    { nixpkgs, nixpkgs-lib-extensions, ... }@inputs:
    let
      extLib = nixpkgs-lib-extensions.lib;
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      # ONE host list for both outputs
      hosts = {
        # shared by every host; a host
        # entry overrides per argument
        _defaults = {
          inherit inputs system;
          # alice's home activates on
          # her first login; all other
          # homes ship with the system
          loginHomes = [ "alice" ];
        };
        laptop = { };
        server = {
          # none of the users/ tree
          # applies to this host
          users = [ ];
        };
      };
    in
    # ONE call, BOTH outputs:
    # nixosConfigurations AND
    # homeConfigurations (see below)
    extLib.buildConfigurations hosts
    // {
      devShells.${system}.default =
        pkgs.mkShell {
          packages = [ pkgs.nixfmt ];
        };
      packages.${system}.default =
        pkgs.hello;
    };
}
```

`buildConfigurations` is the entry point to reach for. The NixOS half
is also available separately as `buildNixosConfigurations` (same hosts
attrset). Exporting only that one is a trap: a `loginHomes` user's home is resolved at their first
login, so a missing `homeConfigurations` output fails *then*, on a
booted machine, rather than at build time. One call cannot forget half.
It is also cheaper: `buildConfigurations` plans the hosts once and takes
both outputs from that one plan, instead of evaluating the shared
host-independent context twice.

`buildHomeConfigurations` is a different shape: it is the entry point
for a **home-manager-only** flake and takes a FLAT argument set, not a
hosts attrset. Having no declared host list, it discovers the host
dimension from the tree alone -- so it also emits a `"<user>@<host>"`
home for any `users/<user>/hosts/<host>/` directory, including hosts
this flake never declares.

`buildConfigurations`'s return value is an ordinary attrset -- `{ nixosConfigurations =
...; homeConfigurations = ...; }`, nothing more -- so it composes with
`//` exactly like hand-written outputs, as in the `devShells`/`packages`
merge above.

Later snippets in this guide assume these bindings (`extLib`,
`inputs`, `system`) from this skeleton.

The reserved `_defaults` entry (never a valid hostname -- a hostname
cannot START with `_`) supplies arguments to every host. Merging is
per-argument and the host entry wins entirely, no deep-merging of
lists or attrsets. **One exception**:
`rootPath`/`loginFlakeRef`/`traceDiscoveredUsers` are scanned for
users ONCE from `_defaults` alone -- a `_groups` entry's values are not
consulted either -- and shared by every host, so a host needing a
genuinely different tree needs `mkNixosSystem` called
directly for it -- see `buildNixosConfigurations`'s doc comment
(`docs/lib.md`) for the full rule. For "shared base plus per-host
extras" put the addition in that host's `extra` slot instead:

```nix
_defaults = { modules = [ ./base.nix ]; homeModules = [ ./direnv.nix ]; };
laptop = {
  extra.modules = [ ./desktop.nix ];   # base.nix AND desktop.nix
  extra.homeModules = [ ./extra.nix ]; # direnv.nix AND extra.nix
  nixpkgsConfig = { cudaSupport = true; };  # replaces outright
};
```

`_defaults` must not set `hostname` or `extra` (it throws).

The host's own configuration is imported by convention, relative to
your flake root:

- `hosts/<hostname>.nix`, or
- `hosts/<hostname>/configuration.nix`

Both existing at once is an error. Anything extra goes in `modules`.

With many machines, group them by kind: set `group = "vm";` on a
host and the lookup moves one folder deeper, to
`hosts/vm/<hostname>.nix` (or `hosts/vm/<hostname>/configuration.nix`).
The value also reaches your modules as
`config.nixpkgsLibExtensions.group`, so shared modules can branch
on it. Without `group` nothing changes -- no extra subfolder is
consulted. When the folder layout should NOT follow the
classification, `hostFolder = "vm";` selects the folder segment on its
own, whatever `group` says.

A group can also carry shared ARGUMENTS: a reserved `_groups.<name>`
entry in the hosts attrset is merged between `_defaults` and every
host declaring `group = "<name>";` -- later layers win per argument,
and a group entry's `extra` slot ADDS to the `_defaults` values just
like a host's does:

```nix
hosts = {
  _defaults = { inherit inputs system; };
  _groups.server = {
    tags = [ "headless" ];
    extra.modules = [ ./common/server.nix ];  # _defaults.modules PLUS this
  };
  web1 = { group = "server"; };
  web2 = { group = "server"; };
  laptop = { };                               # no group, no layer
};
```

When `_groups` is present, a host's `group` must name one of its
entries (a typo throws, listing the declared groups); without
`_groups`, `group` is just the free-form classification.

## Accounts

Every user the tree gives a host gets a login account automatically:
`userModule` defaults to `normalUserModule`, which sets
`isNormalUser` and gives the user a **private primary group** named
after them (instead of the shared `users` group).

System accounts are recognized by uid and left untouched: NixOS
reserves uid 0-999 for system and service accounts (root is 0) and
its module system forbids setting `isNormalUser = true;` on any of
them. So when a user's merged uid falls in that range -- root, or a
user whose `configuration.nix` pins a reserved uid -- this
module contributes nothing: the account keeps whatever group and
shell its own config already gives it. So `"root"` is a valid users-tree
entry: it gets its `home.nix`/`configuration.nix`, never account
changes.

### Making a users-tree entry a system account

A tree user that's really a service account (still needs its own
`configuration.nix`/`home.nix`, but shouldn't get a normal login)
becomes one by pinning a `uid` below 1000 and declaring
`isSystemUser`, `group`, and `home` itself:

```nix
# users/<name>/configuration.nix
{
  users.users.<name> = {
    uid = 411;
    isSystemUser = true;
    group = "<name>";
    home = "/var/lib/<name>";
    createHome = true;
  };
  users.groups.<name> = { };
}
```

Why `uid = 411` and not `uid = null` with just `isSystemUser =
true;` (the usual NixOS advice, [RFC
0052](https://github.com/NixOS/rfcs/blob/master/rfcs/0052-dynamic-ids.md)):
`normalUserModule` decides "system or normal" from the tree user's
*merged uid at eval time* -- a `null` uid isn't visible yet at that
point (NixOS only picks one later, during activation), so this
module would still see "no uid pinned" and turn the account normal
anyway. It needs an explicit number.

```
0        400                              999   1000
├────────┼────────────────────────────────┼──────┤
│ static  │   NixOS's dynamic system-user  │ normal │
│ system  │   allocator's range (uid=null  │ users  │
│ uids    │   + isSystemUser=true), fills  │        │
│ (taken) │   999 → downward on activation │        │
└────────┴────────────────────────────────┴──────┘
```

- **0-399**: fully claimed already by nixpkgs' own static `ids.nix`
  (400+ services) -- don't pin here.
- **400-999**: the dynamic allocator's own range. A manually pinned
  uid here is safe from it (it always checks `/etc/passwd` first and
  skips anything taken), but it hands out ids from **999 downward**,
  so a low number (**400-450**) sits as far as possible from where it
  actually reaches on any real host.

Richer accounts -- build on the default:

```nix
userModule = username: {
  imports = [ (extLib.normalUserModule username) ];
  users.users.${username} = {
    extraGroups = [ "networkmanager" ];
  };
};
```

Disable account creation entirely with `userModule = null;`
(accounts must then come from your host config or the users'
`configuration.nix` files).

## Two home mechanisms

Every user's `home.nix` is activated by exactly one of two
mechanisms; `loginHomes` selects which:

```mermaid
flowchart TD
    A(["a user's home.nix"]) --> B{"listed in loginHomes?"}
    B -->|"no (default)"| C["built INTO the system<br/>(home-manager's NixOS module)<br/>-- the flake output exists too,<br/>nothing consumes it"]
    B -->|"yes"| D["left OUT of the system;<br/>activated at login from<br/>the flake output"]
    C --> E(["activates with<br/>nixos-rebuild switch"])
    D --> F(["activated on the user's<br/>FIRST LOGIN by the<br/>bootstrap service"])
```

System-managed (the default) means the home is built together with
the system, as one derivation: home-manager's own
`useGlobalPkgs`/`useUserPackages` options are enabled, so home-manager
reuses the system's package evaluation and installed packages instead
of fetching its own -- set with low priority (`mkDefault`), so a host
module can still override them. A broken home config then fails the
whole system build, and no flake outputs are involved. Each home
receives `username` as a module argument and gets `home.stateVersion`
defaulted to the CURRENT nixpkgs release -- but a home actually
relying on that moving default is warned (both mechanisms): pin it
in the user's
`home.nix` (`home.stateVersion = "26.11";`) or fleet-wide via an
entry in the shared `homeModules` argument.

A `home.nix` evaluated by both mechanisms (and by its own flake's
standalone build) must not depend on builder arguments only some of
them see -- see [Writing a home.nix that works in every
mechanism](#writing-a-homenix-that-works-in-every-mechanism).

Login-managed exists for homes that should update independently of
system rebuilds. On the user's first login a systemd *user* service
runs

```
home-manager switch --flake <loginFlakeRef>#<user>
```

(or `#<user>@<host>` where the flake exports one -- resolved at build
time, see below)

in the background (login is never blocked). "First login" means ONCE
EVER for that user: a stamp file in `$XDG_STATE_HOME` (default
`~/.local/state`) prevents re-runs on every later login too, by its
mere presence -- its content is not compared by default, so it does
not matter that `loginFlakeRef` defaults to your flake (`inputs.self`,
the pinned copy from the last `nixos-rebuild`), which gets a brand-new
store path on every rebuild whether or not home.nix changed. Comparing
that content was this module's original behavior, and it meant a
routine rebuild (including this library's own unattended
`systemAutoUpgradeModule`) looked identical to "re-provision this
user," silently reverting anything the user had switched to by hand
since. One option, `loginReactivate`, opts into either older behavior:
`loginReactivate = "every-login";` re-applies on every single login
regardless of the stamp; `loginReactivate = "on-target-change";`
restores the old content-comparing behavior -- honestly, that means
"whenever the resolved flake-ref/attribute string differs from last
time," not specifically a deliberate migration. Point `loginFlakeRef`
at a mutable
checkout (e.g. `"/etc/nixos"`) if users should build from a live tree.

A login-managed user can also re-run `switch` manually between
logins: the host gets a detach-safe `home-manager` on
`environment.systemPackages` automatically (`wrapHomeManagerSwitch`,
default `true`). Wrapped, not the bare package, because `switch`'s own
activation restarts every user unit whose store path changed, which
can include the very unit the invoking shell's cgroup lives in
(a tmux server, an SSH session) -- stopping THAT terminates the switch
mid-activation. Set `wrapHomeManagerSwitch = false;` to opt out.

For login users your flake must export a home configuration for every
host where they appear. The bootstrap activates
`<loginFlakeRef>#<user>@X` or `#<user>` -- whichever that flake really
exports, decided when the system is BUILT. A flake that exports
`homeConfigurations` but neither name fails the build, naming the user.
Two cases cannot be introspected and keep the `<user>@<host>` form: a
flake-ref STRING, and a flake exporting no `homeConfigurations` at all.
There a missing output surfaces at first login as "flake ... does not
provide attribute homeConfigurations...". The skeleton above covers it:
`buildConfigurations hosts` produces the homeConfigurations half from
that same host list. (The underlying single-user function is
`mkHomeConfiguration`, if you need one specific home.)

### The bootstrap without the builders

`homeManagerBootstrapModule` is a plain NixOS module and can be used
on its own, for systems built without `mkNixosSystem`.
A complete flake:

```nix
{
  inputs = {
    nixpkgs.url =
      "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixpkgs-lib-extensions = {
      url =
        "github:dvaerum/nixpkgs-lib-extensions";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows =
        "home-manager";
    };
  };

  outputs =
    { nixpkgs, nixpkgs-lib-extensions, ... }@inputs:
    let
      extLib = nixpkgs-lib-extensions.lib;
      system = "x86_64-linux";
      users = {
        alice = ./users/alice;
      };
    in
    {
      # a system built WITHOUT the builders
      nixosConfigurations.laptop =
        nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            ./configuration.nix

            # accounts are YOUR job here; the
            # builders would have created them
            {
              users.users.alice = {
                isNormalUser = true;
              };
            }

            # installs the login service
            (extLib.homeManagerBootstrapModule {
              inherit inputs system users;
              hostname = "laptop";
              loginHomes = [ "alice" ];
              # loginReactivate =
              #   "every-login";
              # loginFlakeRef = "/etc/nixos";
            })
          ];
        };

      # the home the bootstrap activates. The module looks for
      # "alice@laptop" first and falls back to "alice", so either name
      # works -- this one omits `hostname`, giving the host-less form.
      homeConfigurations."alice" =
        extLib.mkHomeConfiguration {
          inherit inputs system;
          username = "alice";
        };
    };
}
```

At login the service runs
`home-manager switch --flake <loginFlakeRef>#alice` -- the name it
resolved at build time -- exactly as in the builder setup. Three things the standalone module does NOT do
(they are `mkNixosSystem` features): it never creates
user accounts, it never imports the user directories'
`configuration.nix` files, and it never adds the detach-safe
`home-manager` wrapper (`wrapHomeManagerSwitch`) to
`environment.systemPackages` -- a login user here has no way to
manually re-run `switch` between logins unless you add
`pkgs.home-manager` (or your own wrapper) yourself. It does read the
matched user directories, but only to see which users ship a
`home.nix`; a directory that carries neither file contributes nothing
and is skipped.

The module is self-gating: with no matching login user, no
home-manager input, or no flake reference, it evaluates to an empty
module -- safe to include unconditionally.

## Writing a home.nix that works in every mechanism

One `users/<name>/home.nix` is evaluated by up to three builds (see
[Two home mechanisms](#two-home-mechanisms)):

1. **the source's own standalone build** -- the flake that owns the
   file calls `buildHomeConfigurations` itself. This is also what a
   **login-managed** user gets: `home-manager switch --flake
   <loginFlakeRef>#<user>` activates the home that flake's
   `homeConfigurations` holds;
2. **a consumer-built standalone home** -- the consumer's
   `mkHomeConfiguration`/`buildHomeConfigurations` builds it from the
   source (`loginFlakeRef`);
3. **a consumer's system-managed build** -- the consumer's
   `mkNixosSystem` host builds it through home-manager's NixOS module.

The file may rely only on what **all** of them provide. The source's own
builder call is the one place it is easy to hand a home something the
other two never see; the portable alternatives below need no copy.

### What reaches which build

Rows are arguments of a **source's own** builder call. The last two
columns say whether the same argument has an effect when a consumer builds
that source's user. [What a source flake brings](#what-a-source-flake-brings)
lists what is automatic.

| Argument in the source's call | Own standalone build (also login-managed) | Consumer-built standalone | Consumer, system-managed |
|---|---|---|---|
| `inputs` | yes | the source's own `inputs` plus `self`, as a module argument of its files | the same |
| `specialArgs` | yes | recovered from the source's own built home | the same (module arguments of the source's files) |
| `rootPath` | yes | the source's own tree | the same, per user |
| `overlays` | yes | from the record, when the source's home was built by this library's builder, else **never** | the same, for that source's users only, on a private `pkgs` |
| the overlays its inputs export | yes | yes (the source's own inputs, on the consumer's `pkgs`, unless the consumer has the same input) | yes, for that source's users only, on a private `pkgs` (`"scoped"`) |
| `nixpkgs`, `patches`, `homeManager` | yes | **never** (the consumer's call) | **never** (the host's) |
| `allowedUnfreePackages`, `permittedInsecurePackages`, `nixpkgsConfig` | yes | **never** (the consumer's call) | **never** (the host's; [Unfree packages: the host decides](#unfree-packages-the-host-decides)) |
| `inputContributions` | yes | the wrapper's `inputContributions` decides, for the source's inputs | the same |
| the home modules its inputs export | yes | yes (the source's own inputs, as the home's whole auto-collected set) | yes, the same: never the consumer's |
| `homeModules` | yes | from the record, as above, else **never** | the same, for that source's users only |
| `tags`, `group`, `homeAutoUpgrade*` | yes | the consumer's own call decides | the consumer's own call decides |
| per-user `homeModules`, `overlays`, `specialArgs` from `users/<u>/_defaults.nix` | yes | yes | yes, for that user only ([Per-user builder arguments](#per-user-builder-arguments)); its `system`, `nixpkgsConfig`, `allowedUnfreePackages`, `permittedInsecurePackages` are the host's, and warn |
| `homeModules.default` / `overlays.default` **exported as flake outputs** | yes, when `self` is in `inputs` | yes, automatically | yes, automatically, for that source's users only: the module in their module list, the overlay on a `pkgs` private to the home (`"scoped"`; with `"shared"` it is dropped with a warning) |

What a system-managed home always gets, whatever the source does: the
host's `pkgs` (home-manager's `useGlobalPkgs`; in `"scoped"` mode a
home whose source brings overlays gets that set plus those overlays), the host's
`nixpkgsLibExtensions.*` options -- including `channels`, backed by the
HOST's `nixpkgs-*` inputs, overlays and unfree allow-list -- the
overlays the host collected from its own inputs, and the explicit
`homeModules` of the call. The home modules of inputs come from the
user's own origin only ([Which input modules a home
gets](#which-input-modules-a-home-gets)): a source user's home does NOT
get modules the host collected from the host's own inputs. The source's
NixOS modules are never collected.

### How the failure shows up

When an argument is dropped the home fails to evaluate, on the
consumer-built builds only. With `sourceOverlayMode = "shared"` the build
also warns, before the error, that the source's `overlays.default` was
dropped for which user:

```
error: The option `home-manager.users.alice.services.portableProbe' does not exist.
```
a module the source only passed as its own `homeModules` argument, when its homes are not built by this library's builder (so nothing is recorded);
```
error: attribute 'unstable' missing
       at .../home.nix:6:21:   home.packages = [ pkgs.unstable.hello ];
```
an overlay attribute the source only passed as its own `overlays`
argument;
```
error: attribute 'unstable' missing
```
on `config.nixpkgsLibExtensions.channels.unstable`: the host has no
`nixpkgs-unstable` input of its own.

### Which mechanism to use

```mermaid
flowchart TD
    A(["what does the home.nix need?"]) --> B{"an option / module<br/>the source ships?"}
    A --> C{"a package that is<br/>not in nixpkgs?"}
    A --> D{"a newer nixpkgs set?"}
    A --> E{"an unfree package?"}
    B --> B1["export homeModules.default<br/>from the source flake<br/>(reaches that source's users automatically)"]
    C --> C1["module `package` option defaulting to<br/>pkgs.callPackage -- no overlay (preferred)"]
    C --> C2["or a NARROW exported overlays.default<br/>(that source's users only; host-wide too<br/>if the source is also a consumer input);<br/>an input's overlay needs nothing: its overlays<br/>reach that source's users automatically"]
    D --> D1["config.nixpkgsLibExtensions.channels.&lt;variant&gt;.pkg<br/>+ a nixpkgs-&lt;variant&gt; input on every consumer"]
    E --> E1["the HOST names it in allowedUnfreePackages<br/>(and the source's docs list the names)"]
```

For a source whose homes are built by this library's builder, the
builder's `overlays` and `homeModules` arguments arrive automatically
([What the source's own builder call
gives](#what-the-sources-own-builder-call-gives)). For any other source they
exist only in the source's own build: export them.

### Example 1: a newer package set

```nix
# WRONG: `pkgs.unstable` exists only where the builder was given an
# overlay defining it -- the source's own build, not a system-managed host.
{ pkgs, ... }:
{
  home.packages = [ pkgs.unstable.hello ];
}
```

```nix
# RIGHT: declared in every home, whichever mechanism builds it.
{ config, ... }:
{
  home.packages = [ config.nixpkgsLibExtensions.channels.unstable.hello ];
}
```

`channels.unstable` is the package set of the build's own
`nixpkgs-unstable` input, so each consumer must have an input of that
name (it may point at any nixpkgs). It is instantiated with that
build's overlays and unfree allow-list: for an unfree package the
**host's** `allowedUnfreePackages` (or `nixpkgsConfig.allowUnfree`) must
name it -- a source's own list is not carried ([Unfree packages: the host
decides](#unfree-packages-the-host-decides)), and otherwise the
system-managed build refuses it with nixpkgs' usual "has an unfree
license" error.

### Example 2: a custom module

```nix
# WRONG for a source not built with this library's builder: the module
# reaches only the source's own homes.
extLib.buildHomeConfigurations {
  inherit inputs system;
  homeModules = [ ./modules/greeting.nix ];
}
```

```nix
# RIGHT: export it; the source's users get it from `loginFlakeRef` alone.
# example-home-config/flake.nix
{
  outputs = inputs@{ self, ... }: {
    homeModules.default = ./modules/greeting.nix;
    homeConfigurations = extLib.buildHomeConfigurations { inherit inputs system; };
  };
}
```

```nix
# the consumer
{
  inputs.example-home-config.url = "github:example/example-home-config";
  outputs = inputs: {
    nixosConfigurations.laptop = extLib.mkNixosSystem {
      inherit inputs;
      hostname = "laptop";
      system = "x86_64-linux";
      loginFlakeRef = inputs.example-home-config;
    };
  };
}
```

The source's own `homeModules.default` and `overlays.default` reach only
that source's users, whether or not the flake is also one of the
consumer's `inputs` (rules and the interaction when it is:
[A source's own outputs](#a-sources-own-outputs)). A module exported
only as a non-`default` entry among several needs an explicit selection
([Selecting what an input
contributes](#selecting-what-an-input-contributes)).

### Example 3: a custom package

Preferred -- the module owns the package, no overlay anywhere:

```nix
# modules/tool.nix
{ config, lib, pkgs, ... }:
let
  cfg = config.programs.portable-tool;
in
{
  options.programs.portable-tool = {
    enable = lib.mkEnableOption "portable-tool";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./tool-package.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./tool-package.nix { }";
    };
  };
  config.home.packages = lib.mkIf cfg.enable [ cfg.package ];
}
```

Only if other modules or hosts need it as `pkgs.<name>`, export a
**narrow** overlay:

```nix
overlays.default = final: prev: {
  portable-tool = final.callPackage ./modules/tool-package.nix { };
};
```

An exported `overlays.default` is applied to **every** host's `pkgs`
(and its `channels`) in every consumer that has the flake as an input,
not only to homes: add only new names, never override an existing
nixpkgs attribute, or you change that package for the whole host.
The overlays of the source's own inputs need no re-export from
`overlays.default`: they reach that source's users automatically ([The
overlays of a source's
inputs](#the-overlays-of-a-sources-inputs)); composing
`inputs.<name>.overlays.default` into your own `overlays.default` by
hand is no longer needed.

### Verify it

Build both sides before shipping a change to a shared `home.nix`:

```
# the source, standalone
nix build .#homeConfigurations.alice.activationPackage
# a consumer, system-managed (the same user, no loginHomes entry)
nix build .#nixosConfigurations.laptop.config.system.build.toplevel
```

A failure only in the consumer's build means the home depends on
something the table above says is dropped. Symptoms: "option
`home-manager.users.<u>...` does not exist" (module),
"attribute '<name>' missing" on `pkgs` (overlay) or on `channels`
(missing `nixpkgs-<variant>` input), and "has an unfree license"
(allow-list). These examples are evaluated by
`checks/builders/tests/portable-homes.nix`.

## Keeping standalone homes current

The bootstrap provisions a home **once**. To keep it current
afterwards, the builders can also install a systemd user **timer** that
re-runs `home-manager switch` on a schedule against a **live** flake
reference:

```nix
buildHomeConfigurations {
  inherit inputs system;
  homeAutoUpgradeFlakeRef = "git+https://example.org/home-manager-config.git";
}
```

`homeAutoUpgrade` is on by default, so a home with no reference configured
**warns** rather than silently doing nothing. If you update your homes
yourself, `homeAutoUpgrade = false;` is the single off switch -- it removes
the unit and the warning together.

The reference must be **live** (`git+https://...`, `github:...`,
`/etc/nixos`), because the whole point is to pick up commits made since
the system was built. `loginFlakeRef` is deliberately never reused for
it, even though it usually names the same repository: a flake *input*
is an immutable `/nix/store` path that can never yield a new commit,
and the one shape that is live -- a bare string -- cannot be scanned
for users at evaluation time, so a home built that way would not exist
to carry a timer.

Only **standalone** homes get a unit. A system-managed home already
switches with `nixos-rebuild`; a timer running `home-manager switch`
against it would fight it over one profile, so the options are declared
there (one `home.nix` is evaluated by both mechanisms) but produce
nothing, and asking for it anyway warns.

Each run re-resolves its target the same way the bootstrap does --
`"<user>@<hostname>"` when the live flake exports one, else `"<user>"`
-- but at RUN time rather than build time, so a `hosts/<host>/`
directory added since the last rebuild takes effect without one. The
switch runs through `detachedRun`, so activation restarting user units
cannot kill it mid-flight.

To let the run use the flake's own `nixConfig` caches, set
`homeAutoUpgradeAcceptFlakeConfig = true` -- read
[The flake's own nixConfig](#the-flakes-own-nixconfig) first. The nix
daemon honours caches, keys and build settings from the user only if
they are in `nix.settings.trusted-users`.

### Scheduling

| option | default | |
|---|---|---|
| `schedule` | `"daily"` | the timer's `OnCalendar` |
| `persistent` | `true` | a run missed while the machine was off fires at next login |
| `randomizedDelaySec` | `300` | delays that catch-up so a full build does not start at the instant of login |

### Not at the same time as the system

`deferToSystemUpgrade` (default on) adds an `ExecCondition` that skips a
run while `nixos-upgrade.service` is active. The two halves have no
business building at once -- the system one may be rebuilding this very
home, and two full-closure builds just thrash the nix daemon. Since
`systemAutoUpgradeModule` configures that unit, the library knows both
names and you do not have to wire the interlock yourself.

A skipped run is recorded as *condition failed*, not as a failure: it
does not alert and does not touch the last-run state. It is also simply
lost -- `Persistent` catches up an elapse missed while the machine was
off, not one a condition declined -- so the next scheduled run is what
picks it up. Fine at the default schedules, which are hours apart; turn
it off if yours genuinely overlap.

### Credentials

Everything below is a **path, never a secret value**, and every file is
read at RUN time -- so rotating a token needs no rebuild. When an
option is unset, a conventional runtime path is used if it exists,
which means a machine can be set up with no Nix change at all:

| | option | conventional runtime path |
|---|---|---|
| HTTPS token / user+password | `gitCredentialsFile` | `$XDG_CONFIG_HOME/hm-auto-upgrade/git-credentials` |
| SSH key | `sshKeyPath` | `$XDG_CONFIG_HOME/hm-auto-upgrade/ssh-key` |

For HTTPS, the file is in git's `store` format -- one line, the same
shape for a PAT, an OAuth token or a real password:

```
https://dennis:<token-or-password>@example.org
```

Declaratively, point at a decrypted secret rather than writing the
value into Nix:

```nix
# in the user's own home.nix, where config.sops.secrets is in scope
services.homeManagerAutoUpgrade.gitCredentialsFile =
  config.sops.secrets."hm-auto-upgrade/git-credentials".path;
```

The unit then forces a non-interactive chain for itself
(`GIT_TERMINAL_PROMPT=0` plus a store-only `credential.helper`). This
matters more than it looks: the default chain can include helpers that
block **forever** on "complete authentication in your browser", which
for an unattended timer means a hang, not an error.

For SSH, `sshKeyPath` becomes
`ssh -i <key> -o IdentitiesOnly=yes -o BatchMode=yes`. `BatchMode` is
the SSH counterpart of `GIT_TERMINAL_PROMPT=0` -- fail fast instead of
prompting into the void. The key must be **passphrase-less** and the
host must already be in `known_hosts`; host-key checking is not
weakened for you, but `sshExtraOptions` is there if you want that trade
(`[ "StrictHostKeyChecking=accept-new" ]`).

An **agent** is used when `SSH_AUTH_SOCK` is genuinely set in the
unit's environment and its socket exists. Note a systemd *user* service
does not inherit a login shell's agent -- it only sees one if the agent
is itself a user service, or something imported it into the user
manager's environment. `sshAuthSock` points the unit at a known path.
When an SSH-flavoured reference has none of these, the run fails
immediately and names all three fixes, rather than hanging.

Set `allowSshAgent = false` to rule an agent out entirely -- a key
file becomes the only accepted credential, and the run fails (rather
than silently succeeding via an agent you didn't expect to be
reachable) if one of those ambient sockets happens to exist anyway.
It cannot be combined with `sshAuthSock` (a pointless contradiction:
an explicit socket that may never be used).

A credential file readable by group or others is **refused**, naming
the path and the `chmod` -- the same stance `ssh` takes on private
keys.

### Reporting

Failures always reach the journal (`journalctl --user -u
hm-auto-upgrade`). On top of that, two switches you can set
independently:

- `console.enable` (default on) -- one line at interactive shell start,
  **only** after a failure, in whichever of bash/zsh/fish that home
  enables. `hm-auto-upgrade-status` is always installed for checking
  deliberately.
- `desktop.enable` (default on) -- a notification on failure, and on
  the first success that ends a failing streak. Never a daily "still
  fine" popup, and silent when no session bus is reachable.

Both read one state file (`$XDG_STATE_HOME/hm-auto-upgrade/last-run`),
so they cannot disagree.

`onResult` is a third, independent hook: a shell run after every
switch (`$RESULT`, `$TARGET`, `$STATE_FILE`, `$PREVIOUS_STATUS` and
`$TRANSITION` in scope) for your own alerting on top of the two above.
It has a blind spot -- it cannot announce that its own push failed,
since the broken channel is the one it would use -- so appending
`warn=<text>` to `$STATE_FILE` is the way back: `hm-auto-upgrade-status`
prints it at the next interactive shell start, on an otherwise
successful run too, with no dependency on notifications working.

**A caveat worth knowing:** without lingering enabled
(`loginctl enable-linger <user>`), there is no user manager after a
reboot until someone logs in -- so no user timer fires at all, this one
included. `persistent` is what makes the missed run happen at that next
login instead of being skipped.

## Keeping hosts current

The system counterpart. nixpkgs already ships `system.autoUpgrade`, but
it has no answer for the question that actually matters on a machine
someone uses: the new generation needs a **reboot** -- now what?

```nix
buildNixosConfigurations {
  _defaults = {
    inherit inputs system;
    systemAutoUpgradeFlakeRef = "git+https://example.org/nixos-config.git";
  };
  laptop = { };
}
```

`systemAutoUpgrade` is on by default, so a host with no reference
configured **warns** rather than silently doing nothing;
`systemAutoUpgrade = false;` removes the units and the warning together.

This **wraps** `system.autoUpgrade` rather than replacing it. Upstream
stays the engine -- it fetches with `--refresh`, evaluates, builds and
stages -- pinned to `operation = "boot"` and `allowReboot = false` so it
never activates and never reboots. Also pinned: `upgrade = false`.
Upstream's own default there is `true`, and its generated script
appends a bare `--upgrade` (a `nix-channel --update` on root's
subscription) whenever `channel` is unset -- which it always is here,
since this module only ever sets `flake`. Its own doc comment names a
flake honouring its lockfile as exactly when to turn that off. A
`nixos-upgrade-policy` unit then decides what happens, on every run:

| booted vs staged | what happens |
|---|---|
| same, already activated | nothing |
| same, not yet activated | `switch-to-configuration switch` on the staged profile |
| differs | leave it staged; tell whoever is logged in |

Activation runs the **profile's own** `switch-to-configuration`, not a
second `nixos-rebuild switch`. Upstream re-evaluates the flake at that
point, which with `--refresh` can activate a *newer* commit than the one
just staged and boot-defaulted; the profile's own script cannot drift,
and needs no network.

To stage only, set `services.systemAutoUpgrade.activation = "boot";` (the
default, `"switch"`, activates). The first row's "not yet activated" case
then does nothing either: the staged generation is already the next boot
entry (the engine's `nixos-rebuild boot`), so it takes effect on the next
reboot and the running system is never switched. The "differs" row,
reminders and the pending-reboot status are unaffected. `"boot"` still
needs `system.switch.enable`: the engine runs `switch-to-configuration
boot` to write the boot entry.

Staging is **informational by design** and never escalates. A held
system -- a long-running test machine that must not be updated mid-run
and is rebooted on purpose beforehand -- can sit staged for as long as it
likes; nothing turns the update into a reboot reminder.

So that a staged update is not silent, the policy writes
`/run/nixos-upgrade-policy/staged` while the staged generation is not the
booted one:

```
since=<epoch seconds>
generation=<store path of the staged system>
```

- `since` is when *that* generation was staged; a newer generation starts
  its own clock.
- It is removed once the staged generation is the booted one. `/run` is a
  tmpfs, so it also disappears at the reboot that makes it untrue; a
  script can test for it before rebooting and expect it gone afterwards.
- It is refreshed only when the policy unit runs (after each engine run,
  and on each poll when polling is on), so it can lag a staging by up to
  one poll interval.
- Nothing reboots because of it, unlike `pending`; `nixos-upgrade-status`
  reports it as "update staged; it takes effect at the next boot". The
  `onResult` hook already fires once per upgrade result, which is the
  event for "an update was staged"; desktop notifications stay reserved
  for a pending reboot.

Whether a reboot is needed is **derived** every run, by comparing
`/run/booted-system` against the staged profile -- never remembered, so
it cannot go stale. `/run/nixos-upgrade-policy/` holds only bookkeeping
(since when, last notified), which is exactly what should vanish on
reboot.

### What counts as a reboot

`rebootTriggers` -- the same three components nixpkgs compares:

| | why | |
|---|---|---|
| `kernel` | a different kernel binary is running | always real |
| `initrd` | early boot changed (LUKS, ZFS import, resume) | always real |
| `kernel-modules` | the merged module tree moved | the noisy one |

`kernel-modules` moves **without** the kernel moving whenever an
out-of-tree module does -- nvidia, ZFS, v4l2loopback. That is precisely
when the module loaded in RAM and the tree on disk disagree, so it stays
on by default: an extra reboot prompt is cheaper than an unimportable
pool. Drop it on a host that has no out-of-tree modules.

### What counts as someone being here

An **allow-list**: a session blocks the reboot only when its `Class` is
one of `user` / `user-early` / `user-incomplete` **and** its `State` is
not `closing`. Everything else is not a person -- `manager` (the session
a **lingering** user has with nobody logged in), `background` (what the
notification machinery itself creates), `greeter`, `lock-screen`.

So enabling linger does not make a machine think it is permanently
occupied, while a real login by that same lingering user does block.

### Rebooting

With nobody here, the reboot happens as soon as `rebootWindow` allows
(`null`, the default, means any time -- nobody is there to interrupt).
Unlike `system.autoUpgrade.rebootWindow`, this one is actually consulted;
upstream's is only read inside its `allowReboot` branch, which this
module pins off.

With someone here, nothing is forced. The default is **advisory**: the
reboot waits as long as the session lasts, while newer generations keep
staging underneath.

`forceRebootAfter` opts into a deadline, measured from when the reboot
first became necessary:

```nix
services.systemAutoUpgrade.forceRebootAfter = {
  days = 7;
  hours = 0;
};
```

Reminders escalate as it approaches (`reminders`, coarsest first), and
the end of it is `shutdown -r +5` -- systemd's own broadcast countdown,
which `shutdown -c` cancels. The deadline deliberately ignores
`rebootWindow`: a deadline a window can postpone indefinitely is not a
deadline. Because the clock lives in `/run`, it counts only time the
machine was up and pending -- a laptop closed for a week does not burn
its grace period.

### Telling it you don't mind

Without this, logging out is the only way to say "go ahead" -- a silly
thing to have to do to a machine you are using. `nixos-allow-reboot` is
on every user's PATH -- installed with the status line, so
`console.enable = false;` takes the consent command with it:

```
$ nixos-allow-reboot
reboot allowed for dennis until 11:47 (60 min left)
a reboot IS pending (kernel changed) -- it will happen at the next policy check

$ nixos-allow-reboot --until 4h     # long lunch
$ nixos-allow-reboot --session      # not my machine today
$ nixos-allow-reboot --cancel       # changed my mind
$ nixos-allow-reboot --status
```

Three properties worth knowing:

- **It expires.** An hour by default, so a yes given at 09:00 cannot
  fire at 14:00. `--session` opts out of the expiry and lasts until you
  log out.
- **It is per person.** If you and a colleague are both logged in, the
  reboot waits until *both* have said yes.
- **It needs no privilege.** The file lands in `$XDG_RUNTIME_DIR`
  (`/run/user/<uid>/nixos-allow-reboot`), which you own and which
  disappears when your last session ends.

Permission also **bypasses `rebootWindow`**: the window exists to avoid
interrupting people, and everyone present has just said they do not mind.

`sudo nixos-allow-reboot --system` writes a machine-wide permission
instead, which outranks every session -- for maintenance scripts, and
for a remote admin who cannot ask each user individually.

A reboot taken this way still announces itself: `rebootGraceMinutes`
(default 1) gives a `shutdown -r +1` countdown with systemd's wall
broadcast and a working `shutdown -c`, and notifies everyone present,
including whoever gave permission. Saying "go ahead" is not the same as
wanting the screen to go black mid-sentence.

### Scheduling

| option | default | |
|---|---|---|
| `schedule` | `"04:45"` | when the ENGINE runs -- the only part that fetches and builds |
| `randomizedDelaySec` | `900` | jitter, so a fleet does not hit the substituter together |
| `runtimeMaxSec` | `10800` | an unattended build that hangs must eventually fail |
| `pollIntervalSec` | `900` | how often the POLICY re-checks; `null` disables the timer |

`pollIntervalSec` is **not** an update-frequency knob -- the policy run
is three `readlink`s and a `loginctl` call, with no network and no store
access. What it bounds is reaction time: how soon after the last user
logs out the machine reboots, and how late a reminder lands. Coarsen it
freely; anything time-critical arms its own one-shot wakeup rather than
waiting for the next poll.

### Credentials

Same shape as the home timer, except that everything is **environment on
the engine unit**, so nothing is written to disk at all:

```nix
# in the host's configuration.nix, where config.sops is in scope
sops.templates."nixos-upgrade-git-credentials".content =
  "https://forgejo-token:${config.sops.placeholder."forgejo/auto-upgrade-token"}@example.org";

services.systemAutoUpgrade.gitCredentialsFile =
  config.sops.templates."nixos-upgrade-git-credentials".path;
```

A sops **template** composes git's one-line `store` format from a token
you already have, so rotating stays a single `sops set` on the existing
key and the composed line never becomes a second secret to keep in sync.

`sshKeyPath` becomes `ssh -i <key> -o IdentitiesOnly=yes -o BatchMode=yes`,
with the same caveats as the home timer: passphrase-less key, host
already in `known_hosts`, `sshExtraOptions` if you want to trade that
away.

The credential chain is narrowed to store-only **whether or not** a file
is configured: `GIT_TERMINAL_PROMPT=0` does not govern a credential
*helper*, and an ambient one hangs an unattended unit exactly as
described for the home timer above.

### The flake's own nixConfig

A `flake.nix` can carry `nixConfig` -- typically extra binary caches and
their signing keys. Nix ignores almost all of it unless it is told to
trust it, and an unattended run has no terminal to ask on, so by default
the upgrade builds without those caches (from source, where only that
cache had the package). One builder argument per engine turns it on:

```nix
_defaults = {
  systemAutoUpgradeAcceptFlakeConfig = true;  # nixos-rebuild --accept-flake-config
  homeAutoUpgradeAcceptFlakeConfig = true;    # the same, for standalone homes
};
```

They seed `services.systemAutoUpgrade.acceptFlakeConfig` and
`services.homeManagerAutoUpgrade.acceptFlakeConfig`, and are two because
the two engines can track different repositories -- two trust
decisions. The home engine passes it through `NIX_CONFIG`, since
home-manager has no such flag.

Both are **off by default**, as in Nix itself, because the switch is all
or nothing: it applies **every** `nixConfig` setting, not only caches --
`require-sigs = false`, `sandbox = false`, a `post-build-hook`, and
the rest of `nix.conf` -- as root for the system engine. Turn it on only
for a flake whose `nixConfig` you control and review. To use a cache
without it, put the cache and its key in the host's `nix.settings`
instead.

While it is off, an enabled engine **warns at build time** when the
flake being built sets anything Nix would ignore, naming those settings.
The five settings Nix always applies (`bash-prompt*`, `flake-registry`,
`commit-lock-file-summary`) and empty values do not count. The flake
inspected is `inputs.self` -- during an unattended run that is the
newly fetched commit, so the warning describes exactly what is being
applied and lands in the engine's journal.

### Reporting

- `console.enable` (default on) -- one line at interactive shell start
  while a reboot is pending or the last upgrade failed, and nothing
  otherwise. `nixos-upgrade-status` is installed for checking
  deliberately. Fish gets its own definition, because NixOS feeds
  `environment.interactiveShellInit` to fish through
  `fenv source ... > /dev/null` and that discards anything printed --
  but only at the `useBabelfish = false` default, since the babelfish
  path prints on its own and a second definition would double it.
- `desktop.enable` (default on) -- `notify-send` inside each logged-in
  user's own session bus, falling back to `wall` for anyone without one.
- `onResult` -- shell run **once per engine run**, not once per poll,
  with `$RESULT`, `$REBOOT_PENDING`, `$GENERATION` and `$STATE_FILE` in
  scope. This is where a push notification or a monitoring ping goes;
  the library bakes in neither.

The home timer and this one are deliberately independent: this never
triggers that. A standalone home has its own daily timer, and coupling
them would only add a way for one to fail because the other did.

## Gating the whole fleet

`buildConfigurations` produces configurations, not checks -- a flake
that exports them has nothing asserting they still evaluate and build.
`checksForConfigurations` turns them into the `checks` output
`nix flake check` looks for:

```nix
let
  configurations = extLib.buildConfigurations hosts;
in
configurations
// {
  checks = extLib.checksForConfigurations configurations;
}
```

Both halves are covered, under prefixed names -- `nixos-<hostname>`
built through `config.system.build.toplevel`, `home-<name>` through
`activationPackage`. The prefixes also make a collision impossible: two
hosts or two homes cannot share a name, and a host can never clash with
a home.

Either half on its own works too, since both default to empty. Note
that `buildNixosConfigurations`/`buildHomeConfigurations` return a BARE
attrset keyed by name, not one wrapped under `nixosConfigurations` --
so name the key, or the unknown keys match neither and you get an
empty `checks` set that gates nothing. That mistake WARNS, naming the
stray keys and the fix, rather than passing silently:

```nix
checks = extLib.checksForConfigurations {
  inherit (self) nixosConfigurations;
};
```

The reason to use this rather than a `mapAttrs` of your own is the
system key. The obvious hand-written version is

```nix
checks.x86_64-linux =
  builtins.mapAttrs (_: h: h.config.system.build.toplevel) nixosConfigurations;
```

which files an aarch64 host's `toplevel` under the x86_64 name. Nothing
catches it: `nix flake check` on an x86_64 machine reports a check it
could never have run. Each derivation already carries its own `system`,
so the buckets are read off the derivations instead of being asserted by
hand.

Laziness still applies -- a check nobody forces is never built, so this
costs nothing until CI asks for it.

## Pruning old generations

Nothing removes a system generation. Every `nixos-rebuild switch` adds
one, every auto-upgrade run adds one, and they accumulate until someone
notices -- each one pinning its whole closure in the store.

```nix
# fleet-wide, in a hosts attrset's `_defaults`
systemGarbageCollect = true;
```

**Off by default**, deliberately unlike the auto-upgrade arguments.
Their worst case is a warning; this one deletes things that cannot be
recovered, so a library that shipped it on would start removing
generations on every consuming host the moment it was updated.

| option | default | |
|---|---|---|
| `keepDays` | `30` | delete generations older than this |
| `keepGenerations` | `10` | never delete this many newest, whatever their age |
| `schedule` | `"weekly"` | `OnCalendar` for this module's own timer |
| `randomizedDelaySec` | `3600` | a GC is heavy on I/O; a fleet should not start together |
| `dryRun` | `false` | report what would go, delete nothing |

### Why not just `nix.gc`

nixpkgs' `nix.gc` can express *"delete older than 30 days"* and nothing
else. On a host that sat idle past that cutoff, that deletes every
generation but the running one -- so the machine nobody has been
watching is the one left with nothing to roll back to. A retention
**floor** cannot be written as a flag.

This module therefore runs on **its own timer** and never writes
`nix.gc`. Riding `nix.gc`'s timer (setting `automatic = true` to get
one) would be silently inert on a host that disables calendar GC on
purpose -- because the sweep was deleting local builds with no GC root,
say -- and would switch the sweep on for a host that had simply never
set the option. Neither is a library's business.

So the division is:

| | |
|---|---|
| this module | decides which generations to delete, on its own schedule |
| your GC policy | decides when the freed paths are actually reclaimed |

Reclaiming happens in the same unit: after pruning, `collect` (on by
default) runs `nix-collect-garbage`. Deleting a generation only makes
its closure collectable, so without that step the generation count falls
while the disk stays exactly as full. That collection still runs on this
module's timer, not `nix.gc`'s, so a host can disable calendar GC for
its own reasons and keep using this.

Turn `collect` off on a host where a scheduled sweep is unwanted --
typically one where people leave `nix build` outputs around with no
`result` symlink, so a collection deletes work still in use. Worth
fixing at the source (give those builds a GC root) rather than living
with, but the switch is there.

The policy is inspectable without waiting for the timer:

```
$ nixos-prune-generations --dry-run
nixos-prune-generations: 86 generation(s); would delete 43 older than 30d
  (keeping the newest 10 and the current one)
nixos-prune-generations: DRY-RUN: would delete generations: 644 645 646 ...
```

An output it cannot parse is a **refusal**, not an empty delete set:
if `nix-env`'s listing ever changes shape, "nothing to prune" would hide
the breakage until the generations had piled up again -- which is the
thing this exists to prevent.

## What your inputs contribute automatically

For every flake input, by convention:

| Input exports                    | Effect                       |
|----------------------------------|------------------------------|
| `nixosModules.default`           | imported into every host     |
| `homeModules.default`            | added to the homes of that input's flake (see [per origin](#which-input-modules-a-home-gets)) |
| `overlays.default`               | applied to `pkgs`            |
| `libOverlays.default`            | merged into the system `lib` |
| `lib`                            | namespaced: `lib.<name>.*`   |
| `nixpkgs-*` (package sets)       | `nixpkgsLibExtensions.channels.<variant>` option |

The `default` export is auto-loaded. Without one, a set with exactly
ONE entry is unambiguous and that entry is used (sops-nix and
plasma-manager export their single module under a name, not
`default`). A set with SEVERAL entries and no `default` is ambiguous
-- nixos-hardware, for example, ships hundreds of mutually exclusive
hardware profiles -- and the builder refuses to guess: evaluation
throws and points at `inputContributions`, where you say which of them
you want. (It lists the exported entries when there are few enough to be
useful, and falls back to a count for a catalog of hundreds.)

### Selecting what an input contributes

`inputContributions` is keyed by input name, and each entry names the
entries to take per **channel** -- this doc's term for one of
`nixosModules`, `homeModules`, `overlays`, `libOverlays` or `lib`,
i.e. one KIND of export an input can contribute. (Unrelated to a
NixOS release channel like `nixos-unstable`, and to the separate
`nixpkgsLibExtensions.channels` option covered in
[What your modules receive](#what-your-modules-receive) -- that one
names alternate nixpkgs package sets, not export kinds.) It is an
ordinary builder argument, so it goes in `_defaults` (applying to
every host) or on a single host entry:

```nix
hosts = {
  _defaults = {
    inherit inputs system;

    inputContributions = {
      # these entries, auto-imported in this order
      "nixos-raspberrypi".overlays =
        [ "bootloader" "vendor-kernel" ];
      # every entry (alphabetically)
      "some-input".homeModules = "*";
      # none: a catalog you import from by hand
      "nixos-hardware".nixosModules = null;
    };
  };

  laptop = {
    # the entries you opted out of above, imported explicitly
    extra.modules = [
      inputs.nixos-hardware
        .nixosModules.dell-xps-13-9310
    ];
  };
};
```

The four selection values are: a **list of names** (taken in the
order given), `"*"` (all of them), `null` or `[ ]` (none), and --
by leaving the channel out entirely -- the default `default`/single-entry
rule above. `libOverlays` and `lib` hold a single value rather than a
set, so for those only `null`/`[ ]` (off) and `"*"` (on) apply.

Two shorthands: `inputContributions."x" = null;` switches off *every*
channel of an input at once, and a function value is the escape hatch
for exports living under nonstandard paths --
`"x" = v: { nixosModules = v.modules.nixos; };`.

Selecting by name is checked, so a typo fails loudly instead of
quietly doing nothing: an unknown channel key, an entry the input does
not export, or a case keyed by an input that is not in `inputs` each
throw with the valid options listed. Opting a channel out affects
only the AUTOMATIC collection -- reaching an input by hand always
works:

```nix
"nixos-hardware".nixosModules = null;

modules = [
  inputs.nixos-hardware
    .nixosModules.dell-xps-13-9310
];
```

An input's standalone `lib` export is added under its own name --
`lib.NixVirt.domain` in any module (and `pkgs.lib.NixVirt` too), no
wiring needed. It is namespaced, never merged flat: a lib overlay
(`libOverlays.default = final: prev: { ... };`) is the convention for
extending the flat lib. Collisions are handled by who owns the name:

- a namespace this repo owns (`disko`, ...): the input's lib is
  MERGED into it, and the existing side wins every conflict -- an
  input can only add, never change. With the disko flake as input,
  `lib.disko` holds `declareZfsRootDisk`/`declareZfsDataDisk` AND
  disko's own helpers.
- any other existing `lib` attribute (an input named `strings`
  would hit nixpkgs' own namespace): skipped with a warning --
  such an input name is almost always an accident; rename it.
- nixpkgs trees are not namespaced at all (their lib IS the base).

Your OWN flake's `lib` output is included too, renamed from `self`
to **`lib.flake`** (`lib.self` would read oddly). This is the
zero-wiring way to share helper functions with all your hosts:

```nix
# flake.nix outputs
lib = import ./common/helper-functions {
  inherit (nixpkgs) lib;
};
```

```nix
# any module, NixOS or home-manager
{ lib, ... }:
{
  imports = [
    (lib.flake.router-conf { /* your args */ })
  ];
}
```

(If you name an actual input `flake`, that input keeps the name and
your self lib is dropped with a warning.)

Two kinds of input are skipped by the NixOS-module auto-import on
their own: the home-manager input (the builder wires its module in
deliberately, where system-managed homes need it) and nixpkgs trees
-- anything exposing both `legacyPackages` and `lib.nixosSystem`,
like the `nixpkgs-*` inputs -- which ship helper modules that would
break a system. Exporting `legacyPackages` alone (sops-nix does, for
its docs) does not exclude an input. Both skips exist to stop the
builder from guessing, so an explicit selection overrides them:
`inputContributions."x".nixosModules = [ "the-one-i-mean" ];`.

Those skips are per channel, deliberately. A nixpkgs tree's `lib` is
also not namespaced (its lib IS the base lib), but its
`overlays.default` IS applied -- nixpkgs exports no overlays at all,
and a fork that exports one means it to be used. A tree shipping a
whole CATALOG of overlays is caught by the ambiguity throw like any
other catalog, and opted out per channel the same way.

The home-manager input itself is detected by capability -- by what it
EXPORTS (the shape only the real home-manager flake has), not by what
you NAMED it in your `inputs`.

## What your modules receive

Both NixOS modules and home-manager modules get a small set of
**specialArgs**: values passed at IMPORT time, before the rest of a
module's config is evaluated -- unlike ordinary module arguments,
these are usable inside a module's `imports` list itself, not just its
body. This table is the complete list the builders add:

| Arg | Content |
|-----|---------|
| `inputs` | the whole flake inputs set |
| `extLib` | this repo's lib (also merged into `lib`) |
| `rootPath` | the root of the `hosts/<hostname>` convention |
| `builderPkgs` | the builder's own package set -- see below |

`builderPkgs` is the package set the builders hand to the module
system, with the builder's own `overlays` and nixpkgs `patches`
applied. It is what `pkgs` is built from rather than a second nixpkgs.
(Not a synonym for `pkgs`: nixpkgs composes any module-level
`nixpkgs.overlays` on top, and those reach `pkgs` but not
`builderPkgs`.) The difference that matters here is how you reach it:
`builderPkgs` does not go through `config`, so it is the one usable
from an `imports` entry that has to run an import-from-derivation probe
to decide what to import -- `extLib.importIfNix builderPkgs
./private.nix` for a git-crypt-encrypted file. The `pkgs` module
argument there fails with "infinite recursion encountered" instead --
see `importIfNixOr`'s `pkgs` argument in [lib.md](lib.md) for why. In a
module's BODY, ordinary `pkgs` is correct and `builderPkgs` buys
nothing.

Everything else the builder derives is declared as ordinary module
options under `nixpkgsLibExtensions.*`, in every NixOS module set and
in every home (both mechanisms). This table is the COMPLETE reference
of that namespace -- a check compares it against the declared options,
so it cannot silently miss one:

| Option | Content |
|--------|---------|
| `nixpkgsLibExtensions.tags` | host tags; modules can ADD tags (list definitions merge) |
| `nixpkgsLibExtensions.group` | the call argument of the same name (read-only) |
| `nixpkgsLibExtensions.allUsers` | every one of the host's users, derived from the tree (read-only) |
| `nixpkgsLibExtensions.systemUsers` | the subset of `allUsers` resolved as system accounts, via `_defaults.nix`'s `isSystemUser` (read-only) |
| `nixpkgsLibExtensions.normalUsers` | the subset of `allUsers` NOT in `systemUsers` (read-only) |
| `nixpkgsLibExtensions.inputPkgs.<name>` | every input's packages, pre-selected for the host's system (read-only) |
| `nixpkgsLibExtensions.channels.<variant>` | package set per `nixpkgs-*` input (read-only) |
| `nixpkgsLibExtensions.hostname` | homes only: the host the home is built for -- NixOS modules read `config.networking.hostName` |
| `nixpkgsLibExtensions.sourceOverlays` | homes only: the home builder's `overlays` argument, recorded for consumers (read-only; [What the source's own builder call gives](#what-the-sources-own-builder-call-gives)) |
| `nixpkgsLibExtensions.sourceHomeModules` | homes only: the home builder's `homeModules` argument, recorded the same way (read-only) |

A home reaches an unstable package set through `channels`, not through
a private overlay attribute: see [Writing a home.nix that works in
every mechanism](#writing-a-homenix-that-works-in-every-mechanism) (the
set comes from the HOST's `nixpkgs-*` inputs in a system-managed home).

`channels` here is this option's own name for "which `nixpkgs-*` input
this package set came from" -- e.g. `channels.stable` for a
`nixpkgs-stable` input. Not a NixOS release channel, and not the
`inputContributions` "channel" of [Selecting what an input
contributes](#selecting-what-an-input-contributes).

Home-manager modules additionally receive `username` (whose home) as a
module argument.

A module argument with a default (`{ optionalArg ? "none", ... }:`) in a user's
`home.nix`, `configuration.nix` or a file they import uses its default
unless `specialArgs` or one of the builder's own arguments (`rootPath`,
`inputs`, `username`, a source's recovered `specialArgs`) supplies it.
Plain nixpkgs modules reject such an argument. A value delivered only
through `_module.args` (`pkgs`) is not seen by a default, so declare
those without one. An argument without a default that nothing supplies
fails with a message naming it.

Anything you pass as `specialArgs = { ... };` is merged alongside the
builder's own (a host adds to it with `extra.specialArgs`). The
builder-owned names and the option-backed ones (`hostname`, `tags`,
`group`, `users`, `inputPkgs`, `channels`, `username`) are reserved --
as are the module-system's own `pkgs`, `lib`, `config`, `options` and
`modulesPath`:
redefining one throws -- it would change only what modules see, not
what the builder did. Set the corresponding builder argument instead.
`pkgs` is deliberately not a specialArg -- modules receive it from the
module system.

Example -- use a package from an input without any wiring:

```nix
{ config, ... }:
{
  environment.systemPackages = [
    config.nixpkgsLibExtensions.inputPkgs.disko.disko-install
  ];
}
```

Input packages are deliberately NOT merged into `pkgs` (names would
shadow nixpkgs attributes); an input's own `overlays.default` is the
flake author's sanctioned way into `pkgs`.

## Common recipes

Add a user everywhere:

```
mkdir -p users/carol
$EDITOR users/carol/home.nix
git add users/carol
```

(`git add` last, and only once the file exists: `git add` on an empty
directory stages nothing, which would leave the new `home.nix`
untracked and therefore invisible to the flake.)

That is the whole recipe -- there is nothing to register anywhere.

Give a user extra groups on one host only: put them in
`users/carol/hosts/work/configuration.nix`. Her own `users/carol/`
files still apply on every host; the `hosts/work/` ones merge on top
on `work` alone.

Rename or add a host -- three places move together:

1. the attrset key in the hosts attrset (also becomes
   `networking.hostName` by default; since both outputs come from the
   one hosts attrset, the homeConfigurations follow automatically)
2. the host file: `hosts/<name>.nix` or
   `hosts/<name>/configuration.nix`
3. any `users/<user>/hosts/<name>/` override directories

Package-set knobs per host (full reference in [lib.md](lib.md)):

```nix
laptop = {
  # reach modules as config.nixpkgsLibExtensions.tags
  # and label the boot-menu entries (system.nixos.tags)
  tags = [ "gpu" ];
  # merged into nixpkgs.config
  nixpkgsConfig = { cudaSupport = true; };
  # unfree package names to allow -- shorthand for the nixpkgsConfig
  # recipe: nixpkgsConfig.allowUnfreePredicate =
  #   pkg: builtins.elem (lib.getName pkg) [ "steam" ];
  allowedUnfreePackages = [ "steam" ];
  # (permittedInsecurePackages is the same kind of shorthand, for
  #  nixpkgsConfig.permittedInsecurePackages = [ ... ];)
  # applied to the nixpkgs SOURCE via applyPatches
  patches = [ ./patches/fix.patch ];
  # on top of the auto-collected input overlays
  overlays = [ (final: prev: { myPkg = prev.hello; }) ];
};
```

## Patching nixpkgs itself

For a nixpkgs fix that has not reached your nixpkgs RELEASE channel
(`nixos-unstable`, `25.05`, ...) yet -- typically an open pull request
-- a host can build from a patched COPY of the nixpkgs source. Save
the PR's diff into your repo:

```
mkdir -p patches
curl -L -o patches/pr-12345.patch \
  https://github.com/NixOS/nixpkgs/pull/12345.diff
git add patches/
```

and point the host at it:

```nix
laptop = {
  patches = [ ./patches/pr-12345.patch ];
};
```

For more than one or two patches, point at a DIRECTORY instead and let
`discoverPatches` classify what is in it (`.patch` files applied as-is,
`.nix` files evaluated as `pkgs: <derivation>` for remote patches like
`fetchpatch`, `.disabled`/`.md` ignored, anything else warned about) --
a directory element auto-expands, mixed with explicit entries if wanted:

```nix
laptop = {
  patches = [ ./patches ];
};
```

What it costs: the whole nixpkgs tree is copied into the store with
the patches applied, and that copy must be BUILT before evaluation
can continue (import-from-derivation) -- the first build pays a
one-time cost, and eval-only workflows such as
`nix flake check --no-build` stop working for that host. For the
same reason a host with `patches` fails to evaluate at all under
`--no-allow-import-from-derivation` (as does this library's
`importIfNix`/`importIfNixOr` and `readIfPlain`/`readIfPlainOr`, whose
validity probes are also a during-evaluation build).

When NOT to use it: to change or fix a single package, an overlay
(`overlays`) is lighter and needs no source copy. Patches are
for what overlays cannot express: NixOS module fixes and other
eval-level changes.

## Deploying the fleet

The outputs are standard `nixosConfigurations` -- nothing about them is
specific to this library -- so anything that consumes a flake's
`nixosConfigurations` composes as-is:

```
# plain nixos-rebuild from an admin machine
nixos-rebuild switch --flake .#server --target-host root@server
```

deploy-rs and colmena work the same way: point their node definitions at
the same flake (deploy-rs activates a `nixosConfigurations` entry
directly; colmena's flake mode can wrap one via
`colmena.<name>.imports`), and derive the node list from the one hosts
attrset instead of maintaining a second copy of the fleet.

For selection conventions, each host's tags are readable from the
outside as
`nixosConfigurations.<host>.config.nixpkgsLibExtensions.tags` (the
merged option value, also labeling the boot menu via
`system.nixos.tags`) -- a deploy script can pick "every host tagged
`server`" by filtering the flake outputs over that list.

## Gotchas

- **Untracked files are invisible to flakes.** `git add` new user
  directories and host files, or they are silently skipped.
- A user directory that contains neither `home.nix` nor
  `configuration.nix` (and no `hosts/`) is skipped with a warning, not
  silently ignored -- usually a typo in a filename.
- "Every login" means every systemd user-manager instance, not every
  terminal window: systemd starts ONE `--user` instance per user at
  their first session of the day and reuses it for every session
  after (extra terminals, additional SSH logins) until the user is
  fully logged out everywhere. The bootstrap re-runs at that
  first-session boundary, not on each additional terminal login.
- If the bootstrap seems to do nothing: at least one `loginHomes`
  name must match a user in the tree shipping a `home.nix` on this host,
  a home-manager input must exist, and `inputs.self` (or
  `loginFlakeRef`) must be set -- all are required, and the service
  is simply absent otherwise. Users NOT in `loginHomes` never touch
  the bootstrap: their homes activate with `nixos-rebuild switch`.
- A `loginFlakeRef` **list** throws at build time if the host also has
  a `loginHomes` user needing resolution -- see [Combining several
  trees on one host](#combining-several-trees-on-one-host).
- A `loginHomes` name is only checked across the WHOLE hosts attrset:
  a name the tree does not have at all throws (typo), but a name
  that merely does not apply to some host is legal there -- one shared
  list in `_defaults` is the normal shape. A DIRECT `mkNixosSystem`
  call has only one host in view, so unknown names are silently
  ignored there too. `mkHomeConfiguration` accepts `loginHomes` (the
  argument allowlist is shared with `mkNixosSystem`) but never reads
  it -- it builds the one named `username`, so there is no
  system-vs-login split to make; the argument is inert, not merely
  unchecked. `buildHomeConfigurations`, which has no hosts attrset at
  all, does not run the check either.
- Switching mechanisms (moving a user out of `loginHomes` and back, or
  changing `loginFlakeRef`, or the hostname for a `<user>@<host>` home)
  is safe on the bootstrap side:
  the stamp records the exact activation parameters, and a stamp whose
  content no longer matches counts as absent, so the next login
  re-runs. What nothing cleans up automatically: a user moved from
  `loginHomes` to system-managed keeps the OLD standalone home-manager
  profile generations -- run `home-manager expire-generations` (or
  remove the per-user home-manager profile) once the system-managed
  home is active, or the stale generations linger in the store.

## Verifying your setup

This repo's own test suite doubles as living documentation: the
example under [checks/example/](../checks/example/) is evaluated by
`nix flake check`, and three further VM tests boot a machine: one logs
a user in and runs a real `home-manager switch`, one verifies the
login-service wiring with a recording home-manager stub, and one
checks that a system-managed home activates with the system. Reading
[checks/builders/tests/](../checks/builders/tests/) shows the exact
guaranteed behavior of every feature described above.
