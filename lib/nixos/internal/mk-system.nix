# PRIVATE, per the calling convention documented in ./shared.nix.
#
# `mkSystem` is the mkNixosSystem implementation with the
# evaluation core as an EXPLICIT parameter rather than a `_core` key smuggled
# through the public argument attrset. That is the whole reason this file
# exists: planHosts has a core to hand over, and everything reachable from
# `self` is public, so an internal entry point has to live here.
#
# `core = null` means "compute one from these arguments" (the direct-call
# case); a plan hands over the core it already built, so N hosts that stick
# to `_defaults` share ONE nixpkgs evaluation.
#
# Arguments arrive ALREADY VALIDATED -- the public wrapper and planHosts each
# validate before calling, with their own function name in the message.
{ lib, self, ... }:
let
  inherit (import ./context.nix { inherit lib self; }) mkContext;
  inherit (import ./ext-options.nix { inherit lib self; })
    extNixosOptionsModule
    extHomeOptionsModule
    homeStateVersionModule
    ;
  inherit (import ./registry.nix { inherit lib self; })
    resolveUser
    usersFromRegistry
    usersWithHome
    loginUsersWithHome
    resolveUsers
    filterUsers
    loginFlakeRefSources
    sourceRootForUser
    sourceOptionsForUser
    sourceFileArgs
    contextInputsAndRootPathFor
    retiredOutputWarningMessage
    checkSourceOverlayMode
    sourceHomeModules
    sourceScopedOverlays
    recoverSpecialArgs
    recoverRecorded
    recoveryFailures
    recoveryFailureMessage
    recordedUse
    recoveryWarningMessage
    wrapModuleWithOverrides
    spliceArgs
    ;
  inherit (import ./context.nix { inherit lib self; }) reservedSpecialArgNames;
  inherit (import ./priorities.nix { inherit lib; }) builderDefaultPriority mkBuilderDefault;
  inherit (import ./user-defaults.nix { inherit lib self; })
    allowedUserDefaultsArgs
    userDefaultsPath
    readUserDefaults
    resolveAccountKind
    layerUserOverrides
    ;
in
{
  mkSystem =
    core:
    {
      inputs,
      hostname,
      system,
      modules ? [ ],
      loginHomes ? [ ],
      homeModules ? [ ],
      loginFlakeRef ? null,
      loginReactivate ? "never",
      systemAutoUpgrade ? true,
      systemAutoUpgradeFlakeRef ? null,
      systemAutoUpgradeAcceptFlakeConfig ? false,
      systemGarbageCollect ? false,
      traceDiscoveredUsers ? true,
      wrapHomeManagerSwitch ? true,
      tags ? [ ],
      group ? null,
      hostFolder ? null,
      ...
    }@args:
    let
      ctx = mkContext core args;
      inherit (ctx)
        lib
        pkgs
        selectedSrc
        mySpecialArguments
        autoNixosModules
        autoHomeModules
        home-manager
        nixpkgsInput
        nixpkgsPatched
        ;

      # The builder-derived values every module reads as the
      # `nixpkgsLibExtensions.*` options (plus `hostname` for the home
      # variant, where no networking.hostName exists).
      extOptionValues = {
        inherit group tags;
        allUsers = hostUsers;
        inherit systemUsers normalUsers;
        inherit (ctx) inputPkgs channels;
      };

      # The users tree. A plan hands one in already-resolved (as
      # `{ tree; untrustedUsers; }`, the shape resolveUsers returns) so a
      # fleet shares ONE scan; a direct call scans rootPath/loginFlakeRef
      # itself -- loginFlakeRefSources turns loginFlakeRef into the
      # ordered, trust-tagged source list resolveUsers scans (see its own
      # doc comment in registry.nix for the null/list/replace forms).
      discoveredTree =
        if args ? usersTree then
          args.usersTree
        else
          resolveUsers {
            sources = loginFlakeRefSources loginFlakeRef (args.rootPath or (inputs.self or null));
            label = "host `${hostname}`";
            inherit traceDiscoveredUsers;
          };
      # a host's own `users` list narrows the tree (`[ ]` = no users here)
      userTree = filterUsers "mkNixosSystem" hostname (args.users or null) discoveredTree.tree;
      # Usernames whose source had `allowNixosConfig` unset/false --
      # their configuration.nix is dropped in userNixosConfigs below,
      # even though they still get an account (userModule) and their
      # home.nix (system-managed home) applies normally.
      untrustedUsers = discoveredTree.untrustedUsers;

      # The host's users: everyone whose directory applies here -- their
      # own, plus anyone existing only via a `hosts/<hostname>` override
      # for THIS host. `loginHomes` selects a SUBSET whose homes are
      # login-managed; everyone else's home is system-managed. Disjoint by
      # construction.
      hostUsers = usersFromRegistry userTree hostname;

      # Each tree user's resolved account kind -- read from
      # `users/<u>/_defaults.nix` at THIS, builder-time phase, never from
      # `config.users.users` (see user-defaults.nix's own comment on why:
      # a real infinite recursion, once account-kind was inferred by
      # reading the merged uid from inside account-creation modules).
      # `root` is always a system account regardless of `_defaults.nix`
      # -- NixOS fixes its uid at 0, a platform invariant, the same
      # by-name special case `declareZfsRootDisk` uses for the identical
      # reason (see lib/disko/declare-zfs-root-disk.nix).
      #
      # ONE read of the base file serves both this and the home-shaping
      # arguments below (`userOverridesFor`).
      userDefaultsContext =
        u:
        contextInputsAndRootPathFor discoveredTree u inputs mySpecialArguments.rootPath
        // {
          inherit hostname lib;
          username = u;
          extLib = self;
        };
      baseDefaultsFor =
        u: readUserDefaults allowedUserDefaultsArgs false (userTree.${u} or null) (userDefaultsContext u);
      accountKindForUser =
        username:
        if username == "root" then
          {
            isSystemUser = true;
            isNormalUser = false;
          }
        else
          resolveAccountKind (userDefaultsPath (userTree.${username} or null)) (baseDefaultsFor username);

      # The per-user builder arguments of a user's home (base file, then its
      # `hosts/<h>` layer with the `extra` semantics -- the function the
      # standalone path uses), read only for users whose home is system-managed
      # here. What a system-managed home can apply of them: `homeModules`,
      # `overlays`, `specialArgs` (below); the host-owned keys warn.
      userOverridesFor =
        u:
        layerUserOverrides "mkNixosSystem" (_: userDefaultsContext u) (userTree.${u} or null) hostname { } (
          baseDefaultsFor u
        );

      systemUsers = lib.filter (u: (accountKindForUser u).isSystemUser) hostUsers;
      normalUsers = lib.filter (u: (accountKindForUser u).isNormalUser) hostUsers;

      # Explicit `null` (or any other caller-supplied function) wins, same
      # as before -- `args ? userModule` (not the destructured pattern
      # above, which normalUserModule's new binary signature can no
      # longer serve as a default for directly) distinguishes "not
      # supplied" from "explicitly disabled". The tree-resolved default
      # pre-binds each user's own resolved `isNormalUser`, so
      # `normalUserModule` itself never needs `config.users.users` at all.
      userModule =
        if args ? userModule then
          args.userModule
        else
          (u: self.normalUserModule u (accountKindForUser u).isNormalUser);

      perUserModules = lib.optionals (userModule != null) (lib.forEach hostUsers userModule);

      # `null` unless `u` was discovered from a `loginFlakeRef` flake source
      # -- applies identically to a user's home.nix (below) and their
      # configuration.nix (userNixosConfigs): both are just modules a
      # foreign, trusted source may need its OWN `rootPath` to resolve
      # (e.g. one user's configuration.nix importing a sibling's via
      # `rootPath + /users/<other>/configuration.nix`, exactly like
      # home.nix's `imports.nix` split). Every such source gets its own
      # `rootPath`, its `inputs` and its recovered `specialArgs`. `pkgs`/`nixpkgs`/
      # `overlays` of a NixOS system always stay the HOST's own -- see the
      # home.nix comment below for why -- a NixOS system has even less of a
      # per-file boundary to hang a different package set on than
      # home-manager's per-user submodules do.
      #
      # The source's own specialArgs for `u` (registry.nix's
      # `recoverSpecialArgs`); one read per user, shared by the overrides and
      # the warning below.
      recoveredFor = lib.genAttrs (lib.attrNames userTree) (
        u:
        recoverSpecialArgs {
          sourceRoot = sourceRootFor u;
          username = u;
          inherit hostname system;
        }
      );
      sourceRootFor = u: sourceRootForUser (discoveredTree.userSourceRoot or { }) u;

      # What the source passed to ITS builder for this user (`null`: no
      # record), and which of it applies here -- it replaces the source's
      # exported `overlays.default`/`homeModules.default` and already contains
      # the user's own `_defaults.nix` layer (registry.nix's `recordedUse`).
      recordedFor =
        u:
        recoverRecorded {
          sourceRoot = sourceRootFor u;
          username = u;
          inherit hostname;
        };
      recordedNow =
        u:
        recordedUse {
          recorded = recordedFor u;
          inherit (sourceOptionsFor u) inputContributions;
        };

      sourceOverridesFor =
        u:
        let
          sourceRootPath = sourceRootFor u;
        in
        if sourceRootPath == null then
          null
        else
          sourceFileArgs sourceRootPath
          // lib.optionalAttrs (recoveredFor.${u} != null) recoveredFor.${u}.args;

      # What is spliced into a system-managed HOME's own files: the source's
      # (rootPath, inputs, recovered specialArgs) with the user's own
      # `_defaults.nix` `specialArgs` on top (`{ }` when there is nothing).
      homeOverridesFor =
        u:
        let
          userSpecialArgs = (userOverridesFor u).specialArgs or { };
          reserved = lib.genAttrs reservedSpecialArgNames (_: null);
          shadowed = lib.attrNames (lib.intersectAttrs reserved userSpecialArgs);
          base = sourceOverridesFor u;
        in
        if shadowed != [ ] then
          throw "nixpkgs-lib-extensions: host `${hostname}`: users/${u}/_defaults.nix `specialArgs` may not redefine the reserved name(s) ${lib.concatStringsSep ", " shadowed} -- they are builder-owned or module-system names (see the `specialArgs` entry of mkNixosSystem)."
        else
          spliceArgs (if base == null then { } else base) userSpecialArgs;

      # Every matched user directory may ship a configuration.nix
      # (e.g. creating the user's account and groups); all of them are
      # applied to the system automatically -- for login-managed users too
      # -- EXCEPT an untrusted user's (see loginFlakeRefSources): that
      # file gets full, unrestricted NixOS module authority, so a source
      # this host does not fully trust does not get it by default.
      # Deliberately NOT auto-collecting the source's own NixOS modules
      # here (unlike home.nix's autoHomeModules, below): a NixOS system
      # is far more likely to already carry the SAME logical input as
      # the source, independently and without a `follows` tying them to
      # one resolved copy (system-level components are commonly shared
      # across sibling repos under common authorship, exactly nixos-
      # developer-system's and home-manager-config's relationship) --
      # unlike a home-manager module, which the consumer's own system
      # essentially never already has. Tried once (a real celler.
      # nixosModules.cellerd, pulled in independently by both), which
      # then throws "already declared" the instant a consumer's own
      # top-level input and a source's own happen to overlap
      # unfollowed -- a real regression, on its first real exercise,
      # for a capability the original bug report never asked for.
      userNixosConfigs = lib.concatMap (
        u:
        if lib.elem u untrustedUsers then
          [ ]
        else
          let
            overrides = sourceOverridesFor u;
            nixosModules = (resolveUser userTree hostname u).nixosModules;
          in
          map (wrapModuleWithOverrides (if overrides == null then { } else overrides)) nixosModules
      ) hostUsers;

      # SYSTEM-MANAGED HOMES: the home.nix of every user NOT in
      # `loginHomes` is wired into the system via home-manager's NixOS
      # module -- homes ship with the system and activate on
      # nixos-rebuild switch. No flake outputs, no bootstrap involved.
      systemUsersWithHome = lib.filter (u: !(lib.elem u loginHomes)) (usersWithHome userTree hostname);
      hmNixosModule =
        if home-manager == null then
          null
        else
          home-manager.nixosModules.default or home-manager.nixosModules.home-manager or null;
      # Users would be getting NOTHING for their home.nix -- fail loudly
      # instead of silently building a homeless system.
      wantSystemHomes =
        if systemUsersWithHome != [ ] && hmNixosModule == null then
          lib.warn "mkNixosSystem: host `${hostname}`: user(s) ${lib.concatStringsSep ", " systemUsersWithHome} have a home.nix, but no home-manager input (or none exposing a NixOS module) exists -- their SYSTEM-managed homes are NOT built. Add a home-manager input, or move them to loginHomes." false
        else
          systemUsersWithHome != [ ] && hmNixosModule != null;
      # What a source's own `overlays.default` does for a SYSTEM-managed
      # home, per user. `scoped` applies it to that one user's home;
      # `shared` applies nothing and warns (see `sourceContextWarnings`).
      hostSourceOverlayMode = checkSourceOverlayMode "host `${hostname}`" (
        args.sourceOverlayMode or "scoped"
      );
      sourceOptionsFor = u: sourceOptionsForUser (discoveredTree.userSourceOptions or { }) u;
      modeFor =
        u:
        let
          perSource = (sourceOptionsFor u).sourceOverlayMode;
        in
        if perSource == null then hostSourceOverlayMode else perSource;

      # Applied to the host's own pkgs as both final and prev, only the
      # attribute NAMES are taken, so no package is evaluated.
      overlayProvided =
        o:
        let
          probe = builtins.tryEval (lib.all (n: pkgs ? ${n}) (lib.attrNames (o pkgs pkgs)));
        in
        probe.success && probe.value;

      # The auto-collected input modules a home gets: its discovery
      # origin's, never both sets (registry.nix's `sourceHomeModules`). An
      # origin without inputs of its own gets the consumer's.
      userAutoHomeModules =
        u:
        let
          fromSource =
            sourceHomeModules (sourceRootFor u) (sourceOptionsFor u).inputContributions
              (recordedNow u).homeModules;
        in
        if fromSource == null then autoHomeModules else fromSource;

      # One warning per source and host, from the first of its system-managed
      # users whose recovered specialArgs cross systems; it names the
      # derivation-valued arguments dropped for any of that source's users.
      recoveryWarnings =
        u:
        let
          key = x: toString (sourceRootForUser (discoveredTree.userSourceRoot or { }) x).outPath;
          crossing = lib.filter (
            x:
            sourceRootForUser (discoveredTree.userSourceRoot or { }) x != null
            && key x == key u
            && recoveredFor.${x} != null
            && recoveredFor.${x}.differs
          ) systemUsersWithHome;
        in
        lib.optional
          (
            sourceRootForUser (discoveredTree.userSourceRoot or { }) u != null
            && crossing != [ ]
            && lib.head crossing == u
            && (sourceOptionsFor u).warnDroppedFromSource
          )
          (recoveryWarningMessage {
            where = "host `${hostname}`";
            sourceRoot = sourceRootForUser (discoveredTree.userSourceRoot or { }) u;
            inherit (recoveredFor.${u}) sourceSystem;
            inherit system;
            dropped = lib.unique (lib.concatMap (x: recoveredFor.${x}.dropped) crossing);
          });

      # One warning per user and kind: something the source's home holds could
      # not be read (registry.nix's `recoveryFailures`).
      recoveryFailureWarnings =
        u:
        lib.optionals ((sourceOptionsFor u).warnDroppedFromSource && sourceRootFor u != null) (
          map
            (
              failure:
              recoveryFailureMessage {
                where = "host `${hostname}`";
                sourceRoot = sourceRootFor u;
                inherit failure;
              }
            )
            (recoveryFailures {
              sourceRoot = sourceRootFor u;
              username = u;
              inherit hostname;
            })
        );

      # What is added to a user's private pkgs: the overlays of the source's
      # inputs, then its own `overlays.default` -- less whatever the host's
      # pkgs already carry (registry.nix's `sourceScopedOverlays`) -- then the
      # user's own `_defaults.nix` overlays.
      scopedFor =
        u:
        sourceScopedOverlays {
          sourceRoot = sourceRootForUser (discoveredTree.userSourceRoot or { }) u;
          recorded = recordedFor u;
          inherit (sourceOptionsFor u) inputContributions;
          consumerInputs = inputs;
          consumerContributions = args.inputContributions or { };
        };
      # the user's own `_defaults.nix` overlays, last: the user wins -- unless
      # the record applies, which already holds them
      defaultsOverlaysFor =
        u: lib.optionals (!(scopedFor u).recordedUsed) ((userOverridesFor u).overlays or [ ]);
      ownOverlaysFor = u: (scopedFor u).overlays ++ defaultsOverlaysFor u;

      # `shared` mode: the overlays of a source's user reach it nowhere, unless
      # the host's pkgs already carry their attribute names. The warning names
      # only the kinds of overlay that are really dropped for this user.
      sharedDroppedKinds =
        u:
        let
          scoped = scopedFor u;
          dropped = overlays: lib.filter (o: !(overlayProvided o)) overlays != [ ];
        in
        lib.optional (dropped scoped.fromInputs) "the overlays of the source's inputs"
        ++ lib.optional (dropped scoped.own) (
          if scoped.recordedUsed then
            "the overlays recorded from the source's own builder call"
          else
            "its standard output `overlays.default`"
        )
        ++ lib.optional (dropped (defaultsOverlaysFor u)) "the overlays set in users/${u}/_defaults.nix";
      sourceContextWarnings =
        u:
        let
          kinds = sharedDroppedKinds u;
        in
        lib.optional ((sourceOptionsFor u).warnDroppedFromSource && modeFor u == "shared" && kinds != [ ]) (
          if sourceRootFor u == null then
            sharedUserOverlaysMessage u
          else
            "nixpkgs-lib-extensions: host `${hostname}`: the system-managed home of `${u}` comes from a loginFlakeRef source whose overlays -- ${lib.concatStringsSep ", " kinds} -- are NOT applied to it (sourceOverlayMode is \"shared\": the host's pkgs are used as they are). Make the home portable instead (docs/getting-started.md, \"Writing a home.nix that works in every mechanism\"), or set `sourceOverlayMode = \"scoped\"` to apply it to this home only. Silence with `warnDroppedFromSource = false;` in the source's `{ source; ... }` loginFlakeRef wrapper (docs/getting-started.md, \"What a source flake brings\")."
        );

      # The same case for a user of the consumer's own tree: only its own
      # `_defaults.nix` overlays are at stake, and there is no wrapper to
      # silence it with.
      sharedUserOverlaysMessage =
        u:
        "nixpkgs-lib-extensions: host `${hostname}`: the system-managed home of `${u}` has `overlays` in users/${u}/_defaults.nix that are NOT applied to it (sourceOverlayMode is \"shared\": the host's pkgs are used as they are). Set `sourceOverlayMode = \"scoped\"` to apply them to this home only, or move them to the host.";

      # The `_defaults.nix` keys only the host can decide (its pkgs, nixpkgs
      # configuration and architecture are the host's, and unfree permission is
      # the host owner's consent to give): one warning per source user, naming
      # them. A user of the consumer's own tree is not warned -- there is no
      # per-source switch to silence it with, and the file is the consumer's own.
      hostOwnedKeys = [
        "system"
        "nixpkgsConfig"
        "allowedUnfreePackages"
        "permittedInsecurePackages"
      ];
      hostOwnedWarnings =
        u:
        let
          keys = lib.filter (k: (userOverridesFor u) ? ${k}) hostOwnedKeys;
        in
        lib.optional (sourceRootFor u != null && (sourceOptionsFor u).warnDroppedFromSource && keys != [ ])
          "nixpkgs-lib-extensions: host `${hostname}`: users/${u}/_defaults.nix sets ${
            lib.concatMapStringsSep ", " (k: "`${k}`") keys
          }, which a system-managed home cannot apply: the host owns its package set, nixpkgs configuration and architecture, and unfree permission is the host owner's decision to give (docs/getting-started.md, \"Unfree packages: the host decides\"). Set them on the host instead (builder arguments of the same name); a standalone home built from this file still applies them. Silence with `warnDroppedFromSource = false;` in the source's `{ source; ... }` loginFlakeRef wrapper.";

      # One warning per source and host: the source still exports the output
      # this library no longer reads. Anchored on the first user of the
      # source on this host.
      retiredOutputWarnings =
        u:
        let
          key = x: toString (sourceRootFor x).outPath;
          sameSource = lib.filter (
            x: sourceRootFor x != null && (sourceOptionsFor x).retiredOutput && key x == key u
          ) hostUsers;
        in
        lib.optional
          (
            sourceRootFor u != null
            && (sourceOptionsFor u).retiredOutput
            && lib.head sameSource == u
            && (sourceOptionsFor u).warnDroppedFromSource
          )
          (retiredOutputWarningMessage {
            where = "host `${hostname}`";
            sourceRoot = sourceRootFor u;
          });

      # The per-home addition of `scoped` mode: the source's own
      # `overlays.default`, on a pkgs private to this home.
      # `pkgs` here is the builder's package set (not the module
      # argument), which is what keeps the `_module.args.pkgs` override
      # from recursing; module-level `nixpkgs.overlays` would hit the whole
      # host, so it is not used.
      scopedSourceModules =
        u:
        let
          overlays = ownOverlaysFor u;
        in
        lib.optional (modeFor u == "scoped" && overlays != [ ]) {
          _file = ./mk-system.nix;
          _module.args.pkgs = lib.mkForce (pkgs.appendOverlays overlays);
        };

      systemHomesModule = {
        _file = ../mk-nixos-system.nix;
        imports = lib.optional wantSystemHomes (
          { ... }:
          {
            imports = [ hmNixosModule ];
            warnings = lib.seq hostSourceOverlayMode (
              lib.concatMap sourceContextWarnings systemUsersWithHome
              ++ lib.concatMap hostOwnedWarnings systemUsersWithHome
              ++ lib.concatMap recoveryWarnings systemUsersWithHome
              ++ lib.concatMap recoveryFailureWarnings systemUsersWithHome
            );
            home-manager = {
              # the system's package set, not a second nixpkgs eval;
              # both mkDefault: override in your own modules if needed
              useGlobalPkgs = lib.mkDefault true;
              useUserPackages = lib.mkDefault true;
              extraSpecialArgs = mySpecialArguments;
              sharedModules = homeModules ++ [
                # the same `nixpkgsLibExtensions.*` options inside every
                # home that the system's own modules see
                (extHomeOptionsModule (extOptionValues // { inherit hostname; }))
                # home.stateVersion default (current release) -- with a
                # warning for any home that RELIES on it
                (homeStateVersionModule hostname)
                # Options only, never a unit: a SYSTEM-managed home
                # switches with nixos-rebuild, so a timer running
                # `home-manager switch` against it would fight it over
                # one profile. Injected all the same because ONE
                # users/<user>/home.nix is evaluated by both mechanisms
                # -- an option that existed only on the standalone side
                # would make that same file fail to evaluate here.
                (self.homeManagerAutoUpgradeModule { systemManaged = true; })
              ];
              users = lib.genAttrs systemUsersWithHome (
                u:
                let
                  # A system-managed home shares the SYSTEM's own
                  # pkgs/nixpkgs by construction (useGlobalPkgs above) -- a
                  # source's own core-shaping arguments cannot apply here,
                  # so only `rootPath`/`specialArgs`, the source's own
                  # auto-collected home modules and, in `scoped` mode, its
                  # `overlays.default` (`scopedSourceModules`) are used. A home that genuinely needs the source's own
                  # nixpkgs must be login-managed instead (added to
                  # `loginHomes`).
                  #
                  # `rootPath`/`specialArgs` cannot vary per user
                  # through home-manager's `extraSpecialArgs` (ONE shared
                  # value for the whole `home-manager.users` set) or
                  # through `_module.args` (nixpkgs' own module-arg
                  # resolution, lib/modules.nix's `applyModuleArgs`,
                  # prefers a name already in specialArgs over the SAME
                  # name in `_module.args` -- and `rootPath` always is,
                  # since `builderOwned` sets it unconditionally; worse,
                  # `_module.args` only resolves AFTER module collection,
                  # so it cannot supply a value a home.nix uses inside its
                  # OWN `imports` list, which is exactly how `rootPath` is
                  # meant to be used). Instead, the source's own home.nix
                  # -- and everything it transitively `imports` by path,
                  # e.g. home-manager-config's own home.nix -> imports.nix
                  # split -- is resolved directly via
                  # `wrapModuleWithOverrides`, splicing the override in at
                  # the Nix-expression level, bypassing specialArgs
                  # entirely (see its own doc comment in registry.nix).
                  # `userNixosConfigs` above needs the exact same
                  # override, hence the shared `sourceOverridesFor`.
                  overrides = {
                    username = u;
                  }
                  // homeOverridesFor u;
                  # the record already holds the user's own modules
                  userModules =
                    if (recordedNow u).homeModules then
                      (recordedFor u).homeModules
                    else
                      (userOverridesFor u).homeModules or [ ];
                in
                {
                  # `username` as a module arg (extraSpecialArgs cannot
                  # vary per user); safe via `_module.args` because it is
                  # only ever used in ordinary config bodies, never inside
                  # an `imports` list (see the comment above).
                  _module.args.username = u;
                  imports =
                    map (wrapModuleWithOverrides overrides) (resolveUser userTree hostname u).homeModules
                    ++ userAutoHomeModules u
                    # the user's own `_defaults.nix` modules, after the
                    # source-level ones, with the same splice as its files
                    ++ map (wrapModuleWithOverrides overrides) userModules
                    ++ scopedSourceModules u;
                }
              );
            };
          }
        );
      };

      # The host's own configuration, by convention relative to `rootPath`
      # (default: the consuming flake, `inputs.self`): either
      # hosts/<hostname>.nix or hosts/<hostname>/configuration.nix -- and
      # when `group` (or its override `hostFolder`, which decouples the
      # folder from the classification) is set, grouped one level deeper
      # under hosts/<segment>/.
      autoHostModules =
        let
          folderSegment = if hostFolder != null then hostFolder else group;
          hostsDir =
            mySpecialArguments.rootPath
            + (if folderSegment == null then "/hosts" else "/hosts/${folderSegment}");
          file = hostsDir + "/${hostname}.nix";
          dir = hostsDir + "/${hostname}/configuration.nix";
          fileExists = lib.pathExists file;
          dirExists = lib.pathExists dir;
        in
        if fileExists && dirExists then
          throw ''
            mkNixosSystem: host `${hostname}` has both
            ${toString file} and ${toString dir}; keep only one.
          ''
        else
          lib.optional fileExists file ++ lib.optional dirExists dir;

      # LOGIN-MANAGED HOMES: for `loginHomes` the bootstrap runs
      # `home-manager switch --flake <loginFlakeRef>#<user>@<host>` on
      # first login, against whichever of `<user>@<host>` / `<user>` that
      # flake exports (homeManagerBootstrapModule's attrFor decides). Self-gating: empty module
      # when no login user matches or no home-manager input exists.
      bootstrapModule = self.homeManagerBootstrapModule {
        inherit
          inputs
          hostname
          system
          loginHomes
          loginFlakeRef
          loginReactivate
          ;
        users = userTree;
        # the context's pick (honoring the homeManager override), so the
        # bootstrap cannot detect a DIFFERENT input than the system homes
        homeManager = home-manager;
      };

      # THE HOST ITSELF: nixpkgs' system.autoUpgrade as the build engine,
      # with the reboot decision -- activate now, or wait for whoever is
      # logged in -- owned here. Self-gating: options only, no units,
      # when no ref is configured.
      autoUpgradeModule = self.systemAutoUpgradeModule {
        enable = systemAutoUpgrade;
        flakeRef = systemAutoUpgradeFlakeRef;
        acceptFlakeConfig = systemAutoUpgradeAcceptFlakeConfig;
        # the auto-upgrade builds the newly fetched commit, so during a
        # run inputs.self IS the flake being upgraded to
        flakeNixConfig = (import ./flake-nix-config.nix { inherit lib; }).read (inputs.self or null);
      };

      # Nothing else removes a generation, so without this a host grows
      # them forever -- one per rebuild, one per auto-upgrade run. Kept
      # separate from the upgrade module because it is the only
      # destructive thing here and defaults OFF accordingly.
      garbageCollectModule = self.systemGarbageCollectModule {
        enable = systemGarbageCollect;
      };

      # A login-managed user otherwise has NO way to manually re-run
      # `home-manager switch` between logins -- only the bootstrap service
      # itself ever invokes it. Wrapped, not the bare package: `switch`'s
      # own activation restarts every user unit whose store path changed,
      # which can include the very unit the invoking shell's cgroup lives
      # in (tmux-server.service, ...), TERMing itself mid-activation -- see
      # interceptingWrapper/detachedRun's own doc comments for the
      # mechanism. `homeManagerSwitchPkg` duplicates
      # homeManagerBootstrapModule's own computation rather than threading
      # it through, same "that module's own argument shape is its public
      # contract" reasoning as homeManagerBootstrapModule's own
      # effectiveFlakeRef.
      homeManagerSwitchPkg =
        if home-manager == null then null else home-manager.packages.${system}.home-manager;
      wantHomeManagerSwitchWrapper =
        wrapHomeManagerSwitch
        && homeManagerSwitchPkg != null
        && loginUsersWithHome userTree hostname loginHomes != [ ];
      homeManagerSwitchWrapperModule = {
        _file = ../mk-nixos-system.nix;
        environment.systemPackages = lib.optional wantHomeManagerSwitchWrapper (
          self.systemd.interceptingWrapper pkgs {
            package = homeManagerSwitchPkg;
            binary = "home-manager";
            shouldDetach = ''[ "''${1:-}" = "switch" ]'';
            label = "hm-switch";
          }
        );
      };
      # Every user with a home.nix, not just loginHomes: a system-managed
      # user can still have a standalone home switched on this host
      # (hm-auto-upgrade, a manual `home-manager switch`), and that
      # activation's GC root needs this directory.
      homeGcRootsDirModule = {
        _file = ../mk-nixos-system.nix;
        systemd.tmpfiles.settings = import ./home-gcroots-tmpfiles.nix (usersWithHome userTree hostname);
      };
    in
    # What BOTH evaluation routes below receive. `system` is deliberately
    # not among the eval-config arguments anymore: that set the legacy
    # `nixpkgs.system` option, while the inline module pins
    # `nixpkgs.hostPlatform` instead (current upstream practice). With
    # `pkgs` passed in, neither is used to CONSTRUCT the package set --
    # the nixpkgs module wraps the given one -- but modules and tooling
    # read `config.nixpkgs.hostPlatform`, so it must hold a value.
    let
      evalArgs = {
        inherit lib pkgs;
        specialArgs = mySpecialArguments;
        modules = [
          # the builder-derived values as declared options -- always imported
          (extNixosOptionsModule extOptionValues)
          # nixpkgs' `nixosModules.readOnlyPkgs` -- upstream's companion to
          # passing `nixpkgs.pkgs` -- is deliberately NOT imported here. It
          # replaces the whole nixpkgs module and turns `nixpkgs.overlays`
          # into a hard error (types.unique), but this builder BLESSES
          # module-level `nixpkgs.overlays`: nixpkgs composes them onto the
          # injected set via `cfg.pkgs.appendOverlays cfg.overlays` (see
          # below, pinned by the module-level-overlay-applies test), and
          # third-party modules bringing their own overlays rely on exactly
          # that. What readOnlyPkgs would guard beyond overlays is covered
          # without it: `nixpkgs.config` hard-fails nixpkgs' own assertion,
          # and hostPlatform/buildPlatform definitions get the warnings
          # below instead of being silently ignored.
          (
            { config, options, ... }:
            {
              _file = ../mk-nixos-system.nix;
              networking.hostName = lib.mkDefault hostname;
              # mkBuilderDefault (see ./priorities.nix), not mkDefault: a
              # module's own mkDefault definition would otherwise sit at
              # EQUAL priority and collide with this pin instead of
              # winning it (and then being warned about below)
              nixpkgs.hostPlatform = mkBuilderDefault system;
              # host tags label the boot entry too -- the MERGED option value,
              # so tags contributed by modules land there as well; a host
              # setting the option itself overrides this
              system.nixos.tags = lib.mkDefault config.nixpkgsLibExtensions.tags;
              # Module-level `nixpkgs.overlays` are NOT ignored, despite
              # the builder providing `pkgs`: passing `pkgs` as an
              # eval-config ARGUMENT sets the `nixpkgs.pkgs` option
              # (nixos/lib/eval-config.nix), and the nixpkgs module then
              # builds `cfg.pkgs.appendOverlays cfg.overlays`
              # (nixos/modules/misc/nixpkgs.nix) -- so a module's overlays
              # compose on top of ours as usual. `nixpkgs.config` is not
              # silently dropped either: nixpkgs asserts it must be empty
              # when pkgs is passed in, which is why `nixpkgsConfig` is the
              # only route for THAT one. (The nixpkgs warning about ignored
              # options applies to `specialArgs.pkgs`, which this builder
              # deliberately does not use -- see internal/context.nix.)
              #
              # The PLATFORM options genuinely are ignored with `pkgs`
              # injected, so a module defining one deserves a word.
              # Detected by definition PRIORITY, not isDefined: an option
              # DEFAULT registers as an (mkOptionDefault) definition too,
              # so anything beating the builder's own pin above
              # (builderDefaultPriority, for hostPlatform) or the option
              # default (for buildPlatform; upstream's hasBuildPlatform
              # does the same) is a foreign definition -- a module's plain
              # or mkDefault definition alike.
              warnings =
                lib.concatMap retiredOutputWarnings hostUsers
                ++
                  lib.optional (options.nixpkgs.hostPlatform.highestPrio < builderDefaultPriority)
                    "mkNixosSystem: host `${hostname}`: a module sets `nixpkgs.hostPlatform`, which is IGNORED: the builder passes an externally built package set (`nixpkgs.pkgs`), whose platform comes from the builder's `system` argument. Set that argument instead."
                ++
                  lib.optional (options.nixpkgs.buildPlatform.highestPrio < (lib.mkOptionDefault null).priority)
                    "mkNixosSystem: host `${hostname}`: a module sets `nixpkgs.buildPlatform`, which is IGNORED: the builder passes an externally built package set (`nixpkgs.pkgs`), and nixpkgs derives both platforms from it. Cross-compile by giving the builder a `nixpkgs`/`system` combination that builds the package set you mean.";
            }
          )
          bootstrapModule
          autoUpgradeModule
          garbageCollectModule
          systemHomesModule
          homeManagerSwitchWrapperModule
          homeGcRootsDirModule
        ]
        ++ autoNixosModules
        ++ autoHostModules
        ++ modules
        ++ perUserModules
        ++ userNixosConfigs;
      };
    in
    # Returned BARE (like mkHomeConfiguration): assign it to
    # `nixosConfigurations.<hostname>` yourself, or let
    # buildNixosConfigurations key a whole set of hosts.
    #
    # Two evaluation routes:
    # - UNPATCHED nixpkgs flake (the common case): `nixpkgs.lib.nixosSystem`,
    #   the entry point nixpkgs maintains for flakes. It injects
    #   `nixpkgs.flake.source`, so registry/NIX_PATH pinning (`nix run
    #   nixpkgs#hello`, `<nixpkgs>`) resolves to the exact tree the system
    #   was built from -- a raw eval-config import silently loses that.
    # - PATCHED tree (or a `nixpkgs` input exposing no lib.nixosSystem):
    #   the standard workaround -- eval-config imported from the SELECTED
    #   tree -- plus an explicit `nixpkgs.flake.source` pointing at that
    #   tree, so the pinning follows the patched source too.
    if !nixpkgsPatched && (nixpkgsInput.lib or { }) ? nixosSystem then
      nixpkgsInput.lib.nixosSystem evalArgs
    else
      import (selectedSrc + "/nixos/lib/eval-config.nix") (
        evalArgs
        // {
          # eval-config's `system` DEFAULT is builtins.currentSystem; null
          # removes that impure entry point (hostPlatform is set above),
          # exactly as lib.nixosSystem does
          system = null;
          modules = evalArgs.modules ++ [
            {
              _file = ../mk-nixos-system.nix;
              # what lib.nixosSystem would have injected, pointed at the
              # selected tree (string coercion: selectedSrc may be the
              # applyPatches derivation)
              nixpkgs.flake.source = "${selectedSrc}";
            }
          ];
        }
      );
}
