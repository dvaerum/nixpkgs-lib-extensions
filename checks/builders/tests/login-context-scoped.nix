# What a `loginFlakeRef` source's `nixpkgsLibExtensionsLoginContext` does
# for a SYSTEM-managed home: `homeModules` and `overlays` apply to that
# one home ("scoped", the default) or are dropped with a warning
# ("shared"). Also pins the standalone merge of `homeModules`, the mode
# resolution, and the warnings for keys a system-managed home never
# applies. Uses the fixtures of tree-portable-source: the source's users
# need a module option (uses-greeting) or an overlay attribute.
{
  lib,
  myLib,
  sharedInternal,
  inputs,
  system,
  mkProbeSystem,
  fixturesDir,
  exampleDir,
  ...
}:
let
  sourceDir = fixturesDir + "/tree-portable-source";
  consumerDir = fixturesDir + "/tree-per";
  greetingModule = sourceDir + "/modules/greeting.nix";

  # Overlay attributes are plain strings: no package is built by a probe.
  scopedOverlay = final: prev: { scoped-probe = "from-source-overlay"; };
  # An attribute that must never be forced: the "already provided" check
  # takes attribute NAMES only.
  poisonOverlay = final: prev: { scoped-poison = throw "an overlay attribute was forced"; };
  hostPoisonOverlay = final: prev: { scoped-poison = "provided-by-host"; };

  mkSource =
    {
      context ? { },
      wrapper ? { },
    }:
    let
      self = {
        outPath = toString sourceDir;
      };
      flake = self // {
        nixpkgsLibExtensionsLoginContext = {
          inputs = inputs // {
            inherit self;
          };
        }
        // context;
      };
    in
    if wrapper == { } then flake else wrapper // { source = flake; };

  # Reads the pkgs a home actually got, and says which module list
  # defined its `pkgs` argument.
  probeModule =
    { pkgs, ... }:
    {
      home.sessionVariables.SCOPED_PROBE = pkgs.scoped-probe or "absent";
    };

  # `per` comes from the consumer's own tree, the other users from the source.
  host =
    {
      source,
      users ? [ "uses-channel" ],
      mode ? null,
      extraInputs ? null,
      single ? false,
      extra ? { },
    }:
    let
      args = {
        inherit inputs;
        inherit system users;
        hostname = "scoped-probe";
        loginHomes = [ ];
        loginFlakeRef = if single then source else [ source ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
        homeModules = [ probeModule ];
      }
      // lib.optionalAttrs (mode != null) { loginContextMode = mode; }
      // extra;
    in
    # a probe shares one core, so one that changes a core input (`inputs`,
    # `overlays`) must build its own
    if extraInputs != null || args ? overlays then
      myLib.mkNixosSystem (
        args // { inputs = inputs // (if extraInputs == null then { } else extraInputs); }
      )
    else
      mkProbeSystem args;

  homesOf = h: h.config.home-manager.users;
  probeOf = h: u: (homesOf h).${u}.home.sessionVariables.SCOPED_PROBE;
  ctxWarnings = h: lib.filter (lib.hasInfix "nixpkgsLibExtensionsLoginContext") h.config.warnings;
  quiet = h: ctxWarnings h == [ ];

  greeting = h: u: (homesOf h).${u}.services.portableProbe.greeting;

  orderModule = marker: { home.sessionPath = [ marker ]; };
  ordered = paths: lib.filter (p: lib.hasPrefix "/order-" p) paths;
  standalone =
    source: args:
    myLib.mkHomeConfiguration (
      {
        inherit inputs system;
        rootPath = exampleDir;
        loginFlakeRef = source;
        username = "uses-greeting";
        traceDiscoveredUsers = false;
      }
      // args
    );

  moduleSource = mkSource { context.homeModules = [ greetingModule ]; };
  overlaySource = mkSource { context.overlays = [ scopedOverlay ]; };
in
{
  # -- scoped (default): homeModules ---------------------------------------

  lcs-scoped-applies-source-homemodules =
    greeting (host {
      source = moduleSource;
      users = [ "uses-greeting" ];
    }) "uses-greeting" == "hello";

  lcs-scoped-empty-lists-are-fine =
    let
      h = host {
        source = mkSource {
          context = {
            homeModules = [ ];
            overlays = [ ];
          };
        };
      };
    in
    quiet h && probeOf h "uses-channel" == "absent";

  # -- scoped: overlays ----------------------------------------------------

  lcs-scoped-overlays-only-for-that-home =
    let
      h = host {
        source = overlaySource;
        users = [
          "uses-channel"
          "per"
        ];
      };
    in
    probeOf h "uses-channel" == "from-source-overlay"
    && probeOf h "per" == "absent"
    && !(h.pkgs ? scoped-probe);

  # Without source overlays the home's `pkgs` stays the host's own: the
  # library adds no `pkgs` definition of its own to it.
  lcs-scoped-no-overlays-leaves-pkgs-alone =
    let
      pkgsDefinitions = h: (homesOf h).uses-channel.nixpkgsLibExtensions.probePkgsDefinitions;
      probe =
        { options, ... }:
        {
          options.nixpkgsLibExtensions.probePkgsDefinitions = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = map (d: toString d.file) (
              lib.filter (d: d.value ? pkgs) options._module.args.definitionsWithLocations
            );
          };
        };
      libraryFile = toString (../../../lib/nixos/internal/mk-system.nix);
      has = h: lib.elem libraryFile (pkgsDefinitions h);
    in
    !(has (host {
      source = mkSource { context.homeModules = [ greetingModule ]; };
      extra.homeModules = [
        probeModule
        probe
      ];
    }))
    && has (host {
      source = overlaySource;
      extra.homeModules = [
        probeModule
        probe
      ];
    });

  # -- scoped: duplicates --------------------------------------------------

  lcs-scoped-same-path-module-is-deduplicated =
    greeting (host {
      source = moduleSource;
      users = [ "uses-greeting" ];
      extraInputs = {
        dup = {
          outPath = "/nix/store/scoped-dup-greeting";
          homeModules.default = greetingModule;
        };
      };
    }) "uses-greeting" == "hello";

  # Pins the documented limit: only path-valued modules are deduplicated.
  lcs-scoped-inline-module-both-ways-is-already-declared =
    let
      inline =
        { lib, ... }:
        {
          options.services.portableProbe.greeting = lib.mkOption {
            type = lib.types.str;
            default = "";
          };
        };
    in
    !(builtins.tryEval (
      greeting (host {
        source = mkSource { context.homeModules = [ inline ]; };
        users = [ "uses-greeting" ];
        extraInputs = {
          dup = {
            outPath = "/nix/store/scoped-dup-inline";
            homeModules.default = inline;
          };
        };
      }) "uses-greeting"
    )).success;

  lcs-scoped-overlay-both-ways-applies =
    let
      h = host {
        source = overlaySource;
        extra.overlays = [ scopedOverlay ];
      };
    in
    probeOf h "uses-channel" == "from-source-overlay" && h.pkgs ? scoped-probe;

  # The source's `self` is dropped by the name rule, as for its auto-collected modules.
  lcs-scoped-source-self-homemodules-still-excluded =
    let
      selfModule = {
        home.sessionVariables.SOURCE_SELF_MODULE = "applied";
      };
      source = mkSource { };
      withSelfModule = source // {
        nixpkgsLibExtensionsLoginContext = source.nixpkgsLibExtensionsLoginContext // {
          inputs = source.nixpkgsLibExtensionsLoginContext.inputs // {
            self = source.nixpkgsLibExtensionsLoginContext.inputs.self // {
              homeModules.default = selfModule;
            };
          };
        };
      };
      h = host {
        source = withSelfModule;
        extraInputs.self = {
          outPath = toString exampleDir;
        };
      };
    in
    !((homesOf h).uses-channel.home.sessionVariables ? SOURCE_SELF_MODULE);

  # -- scoped: standalone ----------------------------------------------------

  lcs-standalone-merges-source-then-call-homemodules =
    let
      home = standalone (mkSource {
        context.homeModules = [
          greetingModule
          (orderModule "/order-1-source")
        ];
      }) { homeModules = [ (orderModule "/order-2-consumer") ]; };
    in
    home.config.services.portableProbe.greeting == "hello"
    # the module list is source, then call; the module system lists a
    # later module's list items first
    &&
      ordered home.config.home.sessionPath == [
        "/order-2-consumer"
        "/order-1-source"
      ];

  lcs-standalone-own-build-ignores-own-loginContext =
    let
      source = mkSource { context.homeModules = [ (orderModule "/order-1-source") ]; };
      home = myLib.mkHomeConfiguration {
        inputs = inputs // {
          self = source;
        };
        inherit system;
        username = "uses-greeting";
        traceDiscoveredUsers = false;
        homeModules = [ greetingModule ];
      };
    in
    ordered home.config.home.sessionPath == [ ];

  # -- scoped / shared order ------------------------------------------------

  lcs-scoped-source-modules-before-consumer-modules =
    let
      h = host {
        source = mkSource {
          context.homeModules = [
            greetingModule
            (orderModule "/order-1-source")
          ];
        };
        users = [ "uses-greeting" ];
        extra.homeModules = [
          probeModule
          (orderModule "/order-2-consumer")
        ];
      };
    in
    ordered (homesOf h).uses-greeting.home.sessionPath == [
      "/order-1-source"
      "/order-2-consumer"
    ];

  # -- shared: nothing applied, a warning says what was dropped ---------------

  lcs-shared-applies-nothing =
    let
      h = host {
        source = mkSource {
          context = {
            homeModules = [ greetingModule ];
            overlays = [ scopedOverlay ];
          };
        };
        mode = "shared";
      };
    in
    !((homesOf h).uses-channel.services ? portableProbe) && probeOf h "uses-channel" == "absent";

  lcs-shared-warns-with-dropped-keys-user-source-and-docs =
    let
      w = ctxWarnings (host {
        source = mkSource {
          context = {
            homeModules = [ greetingModule ];
            overlays = [ scopedOverlay ];
          };
        };
        mode = "shared";
      });
    in
    lib.length w == 1
    && lib.all (s: lib.hasInfix s (lib.head w)) [
      "`uses-channel`"
      "`homeModules`, `overlays`"
      "Writing a home.nix that works in every mechanism"
      "loginContextMode"
      "warnDroppedContext"
    ];

  lcs-shared-warning-names-only-the-dropped-keys =
    let
      w = ctxWarnings (host {
        source = overlaySource;
        mode = "shared";
      });
    in
    lib.length w == 1
    && lib.hasInfix "`overlays` (" (lib.head w)
    && !(lib.hasInfix "`homeModules`" (lib.head w));

  lcs-shared-quiet-when-module-path-already-collected = quiet (host {
    source = moduleSource;
    mode = "shared";
    extraInputs = {
      dup = {
        outPath = "/nix/store/scoped-dup-greeting";
        homeModules.default = greetingModule;
      };
    };
  });

  lcs-shared-warns-for-inline-module-even-if-equal =
    let
      inline = { };
    in
    !(quiet (host {
      source = mkSource { context.homeModules = [ inline ]; };
      mode = "shared";
      extraInputs = {
        dup = {
          outPath = "/nix/store/scoped-dup-inline";
          homeModules.default = inline;
        };
      };
    }));

  lcs-shared-quiet-when-overlay-attributes-already-in-host-pkgs-without-forcing-them = quiet (host {
    source = mkSource { context.overlays = [ poisonOverlay ]; };
    mode = "shared";
    extra.overlays = [ hostPoisonOverlay ];
  });

  lcs-shared-warns-when-overlay-attributes-are-missing-in-host-pkgs =
    !(quiet (host {
      source = mkSource { context.overlays = [ poisonOverlay ]; };
      mode = "shared";
    }));

  lcs-shared-warning-silenced-per-source = quiet (host {
    source = mkSource {
      context = {
        homeModules = [ greetingModule ];
        overlays = [ scopedOverlay ];
        nixpkgs = inputs.nixpkgs;
        someUnknownKey = true;
      };
      wrapper.warnDroppedContext = false;
    };
    mode = "shared";
  });

  lcs-no-new-keys-no-warning = quiet (host {
    source = mkSource { };
    mode = "shared";
  });

  lcs-no-new-keys-no-warning-scoped = quiet (host {
    source = mkSource { };
  });

  # -- mode resolution -------------------------------------------------------

  lcs-mode-default-is-scoped =
    (homesOf (host {
      source = moduleSource;
    })).uses-channel.services
      ? portableProbe;

  lcs-mode-host-shared-applies-to-all-sources =
    !(homesOf (host {
      source = moduleSource;
      mode = "shared";
    })).uses-channel.services
      ? portableProbe;

  lcs-mode-per-source-wins-over-host =
    let
      scopedSource = mkSource {
        context.homeModules = [ greetingModule ];
        wrapper.loginContextMode = "scoped";
      };
      sharedSource = mkSource {
        context.homeModules = [ greetingModule ];
        wrapper.loginContextMode = "shared";
      };
    in
    (homesOf (host {
      source = scopedSource;
      mode = "shared";
    })).uses-channel.services
      ? portableProbe
    && !(homesOf (host {
      source = sharedSource;
    })).uses-channel.services
      ? portableProbe;

  lcs-mode-invalid-host-value-throws =
    !(builtins.tryEval
      (host {
        source = mkSource { };
        mode = "bogus";
      }).config.warnings
    ).success;

  lcs-mode-invalid-per-source-value-throws =
    !(builtins.tryEval
      (host {
        source = mkSource {
          context.homeModules = [ greetingModule ];
          wrapper.loginContextMode = "bogus";
        };
      }).config.warnings
    ).success;

  lcs-wrapper-unknown-key-throws =
    !(builtins.tryEval
      (host {
        source = mkSource {
          context.homeModules = [ greetingModule ];
          wrapper.loginContextModes = "scoped";
        };
      }).config.warnings
    ).success;

  # -- keys a system-managed home can never apply -----------------------------

  lcs-core-keys-warn-in-both-modes =
    let
      source = mkSource {
        context = {
          nixpkgs = inputs.nixpkgs;
          nixpkgsConfig = { };
          patches = [ ];
        };
      };
      check =
        mode:
        let
          w = ctxWarnings (host {
            inherit source mode;
          });
        in
        lib.length w == 1
        && lib.hasInfix "`nixpkgs`, `patches`, `nixpkgsConfig`" (lib.head w)
        && lib.hasInfix "loginHomes" (lib.head w);
    in
    check "scoped" && check "shared";

  lcs-unknown-keys-warn-in-both-modes =
    let
      source = mkSource { context.someUnknownKey = true; };
      check =
        mode:
        let
          w = ctxWarnings (host {
            inherit source mode;
          });
        in
        lib.length w == 1 && lib.hasInfix "`someUnknownKey`" (lib.head w);
    in
    check "scoped" && check "shared";

  lcs-read-keys-never-warn = quiet (host {
    source = mkSource {
      context = {
        specialArgs = { };
        rootPath = sourceDir;
        inputContributions = { };
      };
    };
  });

  # -- gaps --------------------------------------------------------------------

  lcs-scoped-two-users-same-source-both-get-it =
    let
      h = host {
        source = mkSource {
          context.overlays = [ scopedOverlay ];
        };
        users = [
          "uses-channel"
          "uses-private-overlay"
        ];
      };
    in
    probeOf h "uses-private-overlay" == "from-source-overlay"
    && probeOf h "uses-channel" == "from-source-overlay";

  lcs-scoped-loginhomes-user-unaffected =
    let
      h = host {
        source = overlaySource;
        single = true;
        users = [
          "uses-greeting"
          "uses-channel"
        ];
        extra.loginHomes = [ "uses-greeting" ];
      };
    in
    !((homesOf h) ? uses-greeting) && probeOf h "uses-channel" == "from-source-overlay";

  # `useGlobalPkgs = false` gives each home its own nixpkgs instance; the
  # source's overlays still reach that home.
  lcs-scoped-overlays-without-useglobalpkgs =
    let
      h = host {
        source = overlaySource;
        extra.modules = [ { home-manager.useGlobalPkgs = false; } ];
      };
    in
    probeOf h "uses-channel" == "from-source-overlay";
}
