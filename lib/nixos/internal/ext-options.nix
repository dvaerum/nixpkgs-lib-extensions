# PRIVATE, per the calling convention documented in ./shared.nix.
#
# The `nixpkgsLibExtensions` options namespace: the builder-derived
# per-host values (`tags`, `group`, `allUsers`, `systemUsers`,
# `normalUsers`, `inputPkgs`, `channels`), declared as REAL module options
# rather than specialArgs. specialArgs are import-time constants -- no
# merging, no priorities, no docs, and a shadow-throw would be needed to
# guard every name. As options, `tags` MERGES contributions from several
# modules, the read-only values carry types and descriptions, and the
# module system itself rejects a module trying to redefine what only the
# builder can know. Only the true import-time values (`inputs`,
# `rootPath`, `extLib`, `builderPkgs`) are specialArgs -- see
# internal/context.nix.
{ lib, self, ... }:
let
  inherit (lib) mkOption types literalMD;
  inherit (import ./priorities.nix { inherit lib; }) builderDefaultPriority mkBuilderDefault;

  # One options module serves BOTH module systems (NixOS and home-manager);
  # only `hostname` differs -- see extHomeOptionsModule below.

  # The option declarations shared by both variants. `tags` is the one
  # MERGING option: the builder's `tags` argument arrives as an ordinary
  # definition (see mkConfig), so modules can contribute further tags and
  # the lists merge. Everything else is derived by the builder from its own
  # arguments and inputs -- a module redefining one would change what other
  # modules SEE without changing what the builder DID (the old
  # specialArg-shadowing split-brain), so those are readOnly.
  sharedOptions =
    {
      group,
      allUsers,
      systemUsers,
      normalUsers,
      inputPkgs,
      channels,
    }:
    {
      tags = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = ''
          Free-form host tags. Seeded by the builder's `tags` argument;
          modules ADD to the list by defining this option (list
          definitions merge). The builder labels the boot menu with the
          merged value (`system.nixos.tags`, mkDefault).
        '';
      };
      group = mkOption {
        type = types.nullOr types.str;
        readOnly = true;
        default = group;
        defaultText = literalMD "the builder's `group` argument";
        description = ''
          The builder's `group` argument: free-form host classification
          (by default it also selects the hosts/<group>/ config folder;
          the `hostFolder` argument overrides that). Read-only -- set
          the builder argument instead.
        '';
      };
      allUsers = mkOption {
        type = types.listOf types.str;
        readOnly = true;
        default = allUsers;
        defaultText = literalMD "derived from the users tree";
        description = ''
          Every one of the host's users, derived from the users tree
          keys -- both system and normal accounts. Read-only -- the
          users tree is the single source.
        '';
      };
      systemUsers = mkOption {
        type = types.listOf types.str;
        readOnly = true;
        default = systemUsers;
        defaultText = literalMD "derived from each user's `_defaults.nix`";
        description = ''
          The subset of `allUsers` resolved as SYSTEM accounts: those
          whose `users/<name>/_defaults.nix` declares
          `isSystemUser = true;` (`root` always resolves here too,
          regardless of `_defaults.nix` -- NixOS fixes its uid at 0).
          Resolved entirely at builder time, before any module
          evaluation -- never by reading `config.users.users`, which
          would risk the exact cross-namespace recursion this scheme
          exists to avoid (see user-defaults.nix). Read-only.
        '';
      };
      normalUsers = mkOption {
        type = types.listOf types.str;
        readOnly = true;
        default = normalUsers;
        defaultText = literalMD "derived from each user's `_defaults.nix`";
        description = ''
          The subset of `allUsers` resolved as NORMAL accounts: every
          user NOT in `systemUsers`. Declaring
          `isNormalUser = true;` in `users/<name>/_defaults.nix` is
          equivalent to declaring nothing at all -- normal is the
          default. Read-only.
        '';
      };
      inputPkgs = mkOption {
        type = types.raw;
        readOnly = true;
        default = inputPkgs;
        defaultText = literalMD "derived from the builder's `inputs`, per system";
        description = ''
          Every input's packages pre-selected for the host's system,
          keyed by input name (e.g. `inputPkgs.disko.disko-install`).
          Read-only; deliberately not merged into `pkgs`.
        '';
      };
      channels = mkOption {
        type = types.lazyAttrsOf types.raw;
        readOnly = true;
        default = channels;
        defaultText = literalMD "one instantiated package set per `nixpkgs-*` input";
        description = ''
          The package set of every `nixpkgs-<variant>` input, keyed by
          variant (e.g. `channels.unstable` for `inputs.nixpkgs-unstable`),
          instantiated with the same overlays and config as the primary
          `pkgs`. Read-only.
        '';
      };
    };

  mkConfig = tags: {
    nixpkgsLibExtensions.tags = tags;
  };
in
{
  # The `home.stateVersion` default, shared by both home mechanisms:
  # mk-system.nix wires it into `home-manager.sharedModules` (system-managed
  # homes), mk-home.nix into the standalone module list (login-managed).
  # The value stays the CURRENT nixpkgs release -- the convenience that
  # makes a first home build work -- but a home that actually RELIES on it
  # is warned: stateVersion exists to be pinned, and a default that
  # silently tracks the moving release defeats it. The default is emitted
  # at mkBuilderDefault strength (see ./priorities.nix: below mkDefault,
  # above the option default): the warning itself recommends pinning via a
  # shared homeModules entry, and such an entry naturally writes
  # `lib.mkDefault` -- at equal priority that recipe would COLLIDE with
  # this very default instead of beating it. Detection is by definition
  # priority (the same technique as the platform warnings in
  # mk-system.nix): any definition beating builderDefaultPriority is a
  # pin, and for a pinned home neither the warning nor the default value
  # is ever evaluated -- losing definitions are discarded by priority
  # alone, unforced. The message lands twice on purpose: as an
  # eval warning on the value (visible wherever the home is evaluated) and
  # as a `warnings` entry (testable data; NixOS and home-manager surface
  # it through their normal warning plumbing).
  homeStateVersionModule = hostname: {
    _file = ./ext-options.nix;
    imports = [
      (
        # `username` is the module ARGUMENT both mechanisms wire per home
        # (`_module.args.username`) -- NOT config.home.username, whose
        # home-manager default is itself selected by stateVersion, so
        # reading it here would be infinite recursion.
        {
          options,
          lib,
          username,
          ...
        }:
        let
          relies = options.home.stateVersion.highestPrio >= builderDefaultPriority;
          msg = "nixpkgs-lib-extensions: ${
            if hostname == null then "the host-less home" else "host `${hostname}`: the home"
          } of `${username}` does not pin `home.stateVersion` (no definition beats the builder's default priority -- a `lib.mkOptionDefault` definition is still unpinned), so it follows the CURRENT nixpkgs release (now ${lib.trivial.release}) and changes meaning on every nixpkgs bump. Pin it in that user's home.nix (`home.stateVersion = \"${lib.trivial.release}\";`), or fleet-wide via a `homeModules = [ { home.stateVersion = \"${lib.trivial.release}\"; } ];` entry in `_defaults` (every host) or a `_groups` entry.";
        in
        {
          home.stateVersion = mkBuilderDefault (lib.warn msg lib.trivial.release);
          warnings = lib.optional relies msg;
        }
      )
    ];
  };

  # The always-imported NixOS module. All values are the builder's own:
  # mk-system.nix closes over them per host.
  extNixosOptionsModule =
    {
      group,
      tags,
      allUsers,
      systemUsers,
      normalUsers,
      inputPkgs,
      channels,
    }:
    {
      _file = ./ext-options.nix;
      options.nixpkgsLibExtensions = sharedOptions {
        inherit
          group
          allUsers
          systemUsers
          normalUsers
          inputPkgs
          channels
          ;
      };
      config = mkConfig tags;
    };

  # The home-manager twin: the same namespace and values inside every home,
  # whichever mechanism built it -- mk-system.nix puts it into
  # `home-manager.sharedModules` for SYSTEM-managed homes, mk-home.nix into
  # the module list of the standalone (LOGIN) evaluation. Declares
  # `hostname` in addition: a home has no `networking.hostName` to read.
  extHomeOptionsModule =
    {
      hostname,
      group,
      tags,
      allUsers,
      systemUsers,
      normalUsers,
      inputPkgs,
      channels,
      sourceOverlays ? [ ],
      sourceHomeModules ? [ ],
    }:
    {
      _file = ./ext-options.nix;
      options.nixpkgsLibExtensions =
        sharedOptions {
          inherit
            group
            allUsers
            systemUsers
            normalUsers
            inputPkgs
            channels
            ;
        }
        // {
          # The home builder's own `overlays` and `homeModules` arguments,
          # recorded so a consumer that takes this home's user from a
          # `loginFlakeRef` flake can apply them (registry.nix's
          # `recoverRecorded`). `types.raw`: the values are neither merged
          # nor forced. Metadata only: nothing in the home reads them, so
          # the home's derivation does not depend on them.
          sourceOverlays = mkOption {
            type = types.listOf types.raw;
            readOnly = true;
            default = sourceOverlays;
            defaultText = literalMD "the builder's `overlays` argument (none for a system-managed home)";
            description = ''
              The `overlays` argument of the builder that built this home,
              exactly as given (after the user's `_defaults.nix` was merged
              in): not the overlays collected from inputs. A consumer applies
              them to this home's user. Read-only.
            '';
          };
          sourceHomeModules = mkOption {
            type = types.listOf types.raw;
            readOnly = true;
            default = sourceHomeModules;
            defaultText = literalMD "the builder's `homeModules` argument (none for a system-managed home)";
            description = ''
              The `homeModules` argument of the builder that built this
              home, exactly as given (after the user's `_defaults.nix` was
              merged in): not the modules collected from inputs, not the
              library's own. A consumer applies them to this home's user.
              Read-only.
            '';
          };
          hostname = mkOption {
            type = types.nullOr types.str;
            readOnly = true;
            default = hostname;
            defaultText = literalMD "the builder's `hostname` argument, or `null` for a host-less home";
            description = ''
              The host this home configuration is built for, or `null` for
              a HOST-LESS home -- one built from a user's directory alone,
              with no `hosts/<host>/` override applying, and exported as
              `homeConfigurations."<user>"` rather than
              `homeConfigurations."<user>@<host>"`. Read-only. NixOS
              modules read `config.networking.hostName` instead.
            '';
          };
        };
      config = mkConfig tags;
    };
}
