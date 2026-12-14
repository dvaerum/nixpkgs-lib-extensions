# Per lib/default.nix's `{ lib, self, ... }` calling convention (see there).
# Shared machinery lives in ./internal/shared.nix.
{ self, lib, ... }:
let
  shared = import ./internal/shared.nix { inherit lib self; };
in
{
  /**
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

    # Example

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

    # Type

    ```
    mkHomeConfiguration :: Attribute -> HomeManagerConfiguration
    ```

    # Arguments

    inputs
    : The flake's `inputs` set. The home-manager input is detected by capability.

    hostname
    : The host name the home is built for -- it selects the
    : `users/<username>/hosts/<hostname>/` override, when one exists.
    : OMIT it for the host-less home: no override applies and
    : `nixpkgsLibExtensions.hostname` is `null`.

    username
    : The user whose home to build.

    system
    : The system double, e.g. `"x86_64-linux"`.

    users
    : Accepted and IGNORED here, so one argument set can be shared with
    : `mkNixosSystem` (where it selects which of the tree a host takes).
    : This function builds the ONE user named by `username`, so there is
    : nothing to select. Users are declared by DIRECTORIES under
    : `users/` (read from `rootPath`, default `inputs.self`, optionally
    : combined with `loginFlakeRef` -- same forms as `mkNixosSystem`'s
    : own `loginFlakeRef` entry, though its trust dimension is moot
    : here: this builder only ever reads one user's `home.nix`, never a
    : `configuration.nix`). Which of those files make up this home is
    : described above and under `hostname`. A user discovered in a
    : flake source gets that source's tree as `rootPath`, its recovered
    : `specialArgs`, the modules and overlays of its own inputs, the
    : `overlays`/`homeModules` its own builder recorded in the home (else its
    : `homeModules.default`/`overlays.default`) (see `mkNixosSystem`'s
    : `loginFlakeRef` entry); `pkgs`, `lib` and `home-manager` stay the
    : consumer's.

    homeModules
    : home-manager modules added to the home configuration, on top of those
    : auto-collected from `inputs`. Default `[ ]`.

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

    nixpkgs, group, specialArgs, tags, patches, nixpkgsConfig, overlays, allowedUnfreePackages, permittedInsecurePackages, rootPath, homeManager, inputContributions, traceDiscoveredUsers, homeAutoUpgrade, homeAutoUpgradeFlakeRef, homeAutoUpgradeAcceptFlakeConfig
    : Shared options (see `mkNixosSystem`). The last three are live here:
    : this builder produces exactly the standalone homes
    : `homeManagerAutoUpgradeModule` times.
  */
  # The long definition-list term above must stay on ONE line: gen-docs
  # recognizes a term by a one-line lookahead to the `:` marker, and a
  # wrapped term renders mangled (half prose, half bolded term).
  # See mkNixosSystem: validate here, delegate with no core.
  # `username` is this builder's own argument, hence the extra allowance.
  mkHomeConfiguration =
    args: shared.mkHome null (shared.validateBuilderArgs "mkHomeConfiguration" [ "username" ] args);
}
