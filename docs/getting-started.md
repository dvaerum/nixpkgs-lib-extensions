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
`inputs`/`rootPath` here are that source's own, exactly like its
`home.nix`/`configuration.nix` -- so a `_defaults.nix` doing `(rootPath
+ /shared/x.nix)` resolves against the source's tree, not the
consumer's. Beyond `system` it may set `homeModules`, `specialArgs`,
`tags`, `homeAutoUpgrade`/`homeAutoUpgradeFlakeRef`, and the per-user
nixpkgs knobs (`overlays`, `nixpkgsConfig`, `allowedUnfreePackages`,
`permittedInsecurePackages`) -- see `mkNixosSystem`'s own reference
entry for the complete list, the two `_defaults.nix` files' merge rule,
and what a DECLARED host's own `system` disagreeing with a user's file
does (it
throws, naming both -- a host's architecture is not a user's to
override). Applies to standalone homes only; a system-managed home
already has the system's own `pkgs`.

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

### A source flake's own builder context

Recall the single-source example from [Where the tree is read
from](#where-the-tree-is-read-from): `loginFlakeRef =
inputs.home-manager-config;`. That works unmodified only as long as
home-manager-config's `home.nix`/`configuration.nix` files need nothing
beyond what the CONSUMING flake already provides: its own `rootPath`,
its own `specialArgs`, its own auto-collected modules.

A source whose files need something the consumer doesn't have -- its
own extra input (e.g. a custom home-manager module), or a path like
`(rootPath + /shared/desktop.nix)` resolved against ITS OWN tree --
needs its own builder context. It exports
`nixpkgsLibExtensionsLoginContext` to provide one. This requires your
`outputs` function to capture the whole argument set as `inputs`
(`outputs = inputs@{ self, ... }: ...`) -- if yours destructures inputs
by name only, add the `@inputs` binding first. Reuse the exact
`specialArgs`/`inputs` values you already pass to your own build call
here -- don't write a second copy, or the two will drift apart the
first time either one is edited:

```nix
# home-manager-config/flake.nix
outputs =
  inputs@{ self, ... }:
  let
    specialArgs = { desktop_environment = "plasma"; };
  in
  {
    homeConfigurations = extLib.buildHomeConfigurations { inherit inputs system specialArgs; };
    nixpkgsLibExtensionsLoginContext = {
      inherit inputs specialArgs; # the SAME values passed above -- not a second copy
    };
  };
```

Nothing else changes on the consuming side -- `loginFlakeRef =
inputs.home-manager-config;` picks this up automatically. A source that
exports nothing simply builds with the consumer's own context -- the
default described above -- which is fine as long as it needs nothing
the consumer doesn't already have.

The loginContext may also carry `homeModules` and `overlays`, which
reach the source's users' homes as described below.

**Standalone homes** (`mkHomeConfiguration`/`buildHomeConfigurations` --
which is also how a **login-managed** home is built, so the same swap
applies there) get the FULL swap: the context is built from the
loginContext alone, so every builder argument it carries (`inputs`,
`rootPath`, `specialArgs`, and core arguments such as `nixpkgs`,
`overlays`, `allowedUnfreePackages`, `inputContributions`) applies, and
the consumer's own copies of those do not. `pkgs`/`lib`/`home-manager`
are derived from the source's `inputs`. This is unconditional -- there
is no way to export only `specialArgs`/paths while leaving a standalone
consumer's own `pkgs` alone. Export this once you're fine with every
standalone consumer of your tree building against your own
nixpkgs/home-manager too. A `homeModules` list in the loginContext is
added to the home, before the consumer's own `homeModules`. `tags`,
`group` and `homeAutoUpgrade*` are not read from a loginContext: they
come from the consumer's own call.

**System-managed homes and configuration.nix files** (built into a
`mkNixosSystem` host -- the user is NOT in that host's `loginHomes`)
always share the HOST's own `nixpkgs`, so a loginContext's own
`nixpkgs`/`system`/`homeManager`/`patches`/`nixpkgsConfig`/
`allowedUnfreePackages`/`permittedInsecurePackages` can never apply
there (the build warns about them, see below). `rootPath` and
`specialArgs` apply -- to a system-managed home.nix and to a trusted
source's configuration.nix alike (e.g. one user's configuration.nix
importing a sibling's the same way, via `rootPath`).

The loginContext's `homeModules` and `overlays` apply to a
system-managed home according to `loginContextMode`:

- `"scoped"` (default): only to the homes of that source's users.
  `homeModules` join the home's own module list; `overlays` are applied
  on a package set private to that home (one extra nixpkgs evaluation
  per such user, and none when the source has no `overlays`). The host's
  `pkgs` and every other user's home are untouched. A path-valued
  module the host also collects from its own inputs is deduplicated; an
  INLINE module that both sides declare is not detected and fails with
  the module system's "already declared" error -- see [Writing a
  home.nix that works in every
  mechanism](#writing-a-homenix-that-works-in-every-mechanism) for the
  portable alternatives.
- `"shared"`: nothing of them is applied, which is the cheapest (no
  extra nixpkgs evaluation) and keeps the host's `pkgs` the single
  source. The build warns, per user, naming the dropped keys -- except
  for a path-valued module the host already collects, and an overlay
  whose attribute names the host's `pkgs` already has.

Set it host-wide with the `loginContextMode` builder argument (also in
`_defaults`/`_groups`), or for one source in the wrapper form of
`loginFlakeRef`, which wins:
`loginFlakeRef = { source = inputs.home-manager-config; loginContextMode = "shared"; };`.
`warnDroppedContext = false` in the same wrapper silences every warning
about that source's loginContext (dropped `homeModules`/`overlays`, core
keys, unknown keys). A source that already set `overlays` in its
loginContext now has them applied per home in `"scoped"` mode; set
`loginContextMode = "shared"` to keep the previous behaviour.

The source's own auto-collected modules apply to its **home.nix**
files only: the home modules exported by the inputs in its loginContext
`inputs`, except those whose NAME the host's own `inputs` also has (a
doubled, unfollowed input would otherwise declare its options twice).
They are **never** collected for a `configuration.nix`: a NixOS system
is far more likely to already carry the SAME logical input as the
source, independently and without a `follows`, than a home-manager
module is -- collecting them once threw "option already declared" for a
real source (`celler`, pulled in by both a consumer and, transitively,
by home-manager-config). A home genuinely needing the nixpkgs revision
only the source's own inputs carry must be login-managed instead -- add
it to that host's `loginHomes`. What a source's home.nix may rely on in
every mechanism is in [Writing a home.nix that works in every
mechanism](#writing-a-homenix-that-works-in-every-mechanism).

A user's own [`_defaults.nix`](#per-user-builder-arguments) gets the
same `rootPath`/`inputs` too, for the same reason: it is also a file
that came from the discovered source, not the consumer.

Exporting this changes nothing about the source's OWN build: a flake's
own `rootPath` -- the tree its own `home.nix`/`configuration.nix` come
from -- is never treated as a loginContext source for itself, even
though it now exports one for everyone else. Concretely:
home-manager-config's own users still build with its own
directly-passed `overlays`/`allowedUnfreePackages`, not the partial
`rootPath`/`specialArgs`-only context a foreign consumer would get.

Verify it took: build the consumer's `homeConfigurations."<user>"` (or
`"<user>@<host>"`, or the system-managed host itself) and confirm a
value you set via `specialArgs` actually reached it. An output-name
typo (`nixpkgsLibExtensionsLoginContext` misspelled) is silently
ignored, same failure mode as any other unrecognized flake output.

This diagram recaps the mechanism once you've already decided to
export -- see the criteria above to decide whether you need to at all:

```mermaid
flowchart TD
    A(["building a loginFlakeRef-discovered user's home.nix/configuration.nix"]) --> B{"is this the CONSUMER's<br/>own rootPath tree?"}
    B -->|yes, always| C["consumer's own rootPath/specialArgs/<br/>auto-collected modules -- no swap, ever"]
    B -->|no, a foreign source| D{"does the source export<br/>nixpkgsLibExtensionsLoginContext?"}
    D -->|no| C
    D -->|yes| E{"mkHomeConfiguration/buildHomeConfigurations<br/>(standalone or login-managed),<br/>or a mkNixosSystem host?"}
    E -->|standalone/login-managed| F["FULL swap: source's own<br/>pkgs / lib / home-manager /<br/>rootPath / specialArgs / modules"]
    E -->|system-managed host| G["source's rootPath / specialArgs --<br/>plus home modules from its inputs<br/>(names the host also has excluded)<br/>for home.nix, NEVER for configuration.nix.<br/>nixpkgs stays the HOST's own"]
    G --> H{"loginContextMode"}
    H -->|"scoped (default)"| I["source's homeModules + overlays<br/>for that source's users' homes only"]
    H -->|shared| J["not applied -- warning<br/>names what was dropped"]
```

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
   file calls `buildHomeConfigurations` itself;
2. **a consumer's login-managed build** -- the consumer's
   `buildHomeConfigurations`/`buildConfigurations` builds it from the
   source (`loginFlakeRef`) for the login bootstrap;
3. **a consumer's system-managed build** -- the consumer's
   `mkNixosSystem` host builds it through home-manager's NixOS module.

The file may rely only on what **all** of them provide. The source's own
builder call is the one place it is easy to hand a home something the
other two never see. Publishing `homeModules`/`overlays` in the
loginContext closes that gap at the cost of one more thing to keep in
sync; the portable alternatives below need no such copy.

### What reaches which build

Rows are arguments of a **source's own** builder call. The last four
columns say whether the same argument has an effect when a consumer
builds that source's user. "Only via loginContext" means the source
must also list it in its [`nixpkgsLibExtensionsLoginContext`](#a-source-flakes-own-builder-context).

| Argument in the source's call | Own standalone build | Consumer, login-managed | Consumer, system-managed |
|---|---|---|---|
| `inputs`, `rootPath`, `specialArgs` | yes | only via loginContext | only via loginContext (module arguments of the source's files) |
| `overlays` | yes | only via loginContext | only via loginContext, on that home's own `pkgs` (`loginContextMode = "scoped"`, the default); dropped with a warning in `"shared"` |
| `nixpkgs`, `patches`, `homeManager` | yes | only via loginContext | **never** (warns) |
| `allowedUnfreePackages`, `permittedInsecurePackages`, `nixpkgsConfig` | yes | only via loginContext | **never** -- the host's own (warns) |
| `inputContributions` | yes | only via loginContext | only via loginContext, and only for collecting home modules from the source's inputs |
| `homeModules` | yes | only via loginContext | only via loginContext (`"scoped"`); dropped with a warning in `"shared"` |
| `tags`, `group`, `homeAutoUpgrade*` | yes | the consumer's own call decides | the consumer's own call decides |
| `homeModules.default` / `overlays.default` **exported as flake outputs** | yes, when `self` is in `inputs` | yes (via loginContext `inputs`, which holds the source's `self`) | yes, when the consumer has the source as one of its flake `inputs` (see below) |

What a system-managed home always gets, whatever the source does: the
host's `pkgs` (home-manager's `useGlobalPkgs`; in `"scoped"` mode a
home whose source published `overlays` gets that set plus the overlays), the host's
`nixpkgsLibExtensions.*` options -- including `channels`, backed by the
HOST's `nixpkgs-*` inputs, overlays and unfree allow-list -- and the
modules and overlays the host collected from its own inputs. If the
source has a loginContext, the home modules exported by the source's
inputs are added too, except inputs whose **name** the host also has
(that exclusion is what stops a doubled input from declaring an option
twice; the source's own `self` is such a name whenever the host's
`inputs` has a `self`, so a source's own exports reach the host through
the host's input on it instead). The source's NixOS modules are never
collected from a loginContext.

### How the failure shows up

When an argument is dropped the home fails to evaluate, on the
system-managed (or login-managed) build only. With `loginContextMode =
"shared"` the build also warns, before the error, which loginContext keys
were dropped for which user:

```
error: The option `home-manager.users.alice.services.portableProbe' does not exist.
```
a module the source only passed as its own `homeModules` argument;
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
    B --> B1["export homeModules.default<br/>from the source flake"]
    C --> C1["module `package` option defaulting to<br/>pkgs.callPackage -- no overlay (preferred)"]
    C --> C2["or a NARROW exported overlays.default<br/>(reaches EVERY host's pkgs)"]
    D --> D1["config.nixpkgsLibExtensions.channels.&lt;variant&gt;.pkg<br/>+ a nixpkgs-&lt;variant&gt; input on every consumer"]
    E --> E1["name it in allowedUnfreePackages of<br/>EVERY builder that evaluates the home"]
```

Never reach for the source's builder-level `overlays` or `homeModules`
for something the home needs: those exist only in the source's own build,
unless the source also lists them in its loginContext (which every consumer
then has to apply).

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
name it, not just the source's -- otherwise the system-managed build
refuses it with nixpkgs' usual "has an unfree license" error.

### Example 2: a custom module

```nix
# WRONG: the module reaches only the source's own homes.
extLib.buildHomeConfigurations {
  inherit inputs system;
  homeModules = [ ./modules/greeting.nix ];
}
```

```nix
# RIGHT: export it; consumers collect it from their input on this flake.
# example-home-config/flake.nix
{
  outputs = inputs@{ self, ... }: {
    homeModules.default = ./modules/greeting.nix;
    homeConfigurations = extLib.buildHomeConfigurations { inherit inputs system; };
    nixpkgsLibExtensionsLoginContext = { inherit inputs; };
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

Because the flake is one of the consumer's `inputs`, the consumer
collects **everything** it exports under the conventions in [What your
inputs contribute automatically](#what-your-inputs-contribute-automatically)
-- also a `nixosModules.default` or `overlays.default`, which then reach
the host itself. Narrow or switch that off per channel with
`inputContributions."example-home-config".nixosModules = null;` (see
[Selecting what an input
contributes](#selecting-what-an-input-contributes)). A module exported
only as a non-`default` entry among several needs an explicit selection
there too.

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
| `homeModules.default`            | added to every home          |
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
