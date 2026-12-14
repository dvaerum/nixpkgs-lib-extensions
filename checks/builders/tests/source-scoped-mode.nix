# What a `loginFlakeRef` source's own `homeModules.default` and
# `overlays.default` do for a SYSTEM-managed home: the module always reaches
# that source's users; the overlay applies to that one home ("scoped", the
# default) or is dropped with a warning ("shared"). Also pins the standalone
# merge of `homeModules`, the mode resolution and the wrapper keys. Uses the fixtures of tree-portable-source: the source's users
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
      outputs ? { },
      wrapper ? { },
      # inputs only the SOURCE has: its homes get their modules, the consumer's do not
      sourceInputs ? { },
    }:
    let
      self = {
        outPath = toString sourceDir;
      };
      flake = self // { inputs = inputs // sourceInputs; } // outputs;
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
      // lib.optionalAttrs (mode != null) { sourceOverlayMode = mode; }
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
  ctxWarnings = h: lib.filter (lib.hasInfix "standard output `overlays.default`") h.config.warnings;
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

  moduleSource = mkSource { outputs.homeModules.default = greetingModule; };
  overlaySource = mkSource { outputs.overlays.default = scopedOverlay; };
in
{
  # -- scoped (default): homeModules ---------------------------------------

  lcs-scoped-applies-source-homemodules =
    greeting (host {
      source = moduleSource;
      users = [ "uses-greeting" ];
    }) "uses-greeting" == "hello";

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
      source = mkSource { outputs.homeModules.default = greetingModule; };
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
      source = mkSource {
        outputs.homeModules.default = greetingModule;
        sourceInputs.dup = {
          outPath = "/nix/store/scoped-dup-greeting";
          homeModules.default = greetingModule;
        };
      };
      users = [ "uses-greeting" ];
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
        source = mkSource {
          outputs.homeModules.default = inline;
          sourceInputs.dup = {
            outPath = "/nix/store/scoped-dup-inline";
            homeModules.default = inline;
          };
        };
        users = [ "uses-greeting" ];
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

  # -- scoped: standalone ----------------------------------------------------

  lcs-standalone-merges-source-then-call-homemodules =
    let
      home = standalone (mkSource {
        outputs.homeModules.default.imports = [
          greetingModule
          (orderModule "/order-1-source")
        ];
      }) { homeModules = [ (orderModule "/order-2-consumer") ]; };
    in
    home.config.services.portableProbe.greeting == "hello"
    # the source's own module comes before the call's own
    &&
      ordered home.config.home.sessionPath == [
        "/order-1-source"
        "/order-2-consumer"
      ];

  # -- scoped / shared order ------------------------------------------------

  lcs-scoped-source-modules-before-consumer-modules =
    let
      h = host {
        source = mkSource {
          outputs.homeModules.default.imports = [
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

  lcs-shared-applies-the-module-but-not-the-overlay =
    let
      h = host {
        source = mkSource {
          outputs = {
            homeModules.default = greetingModule;
            overlays.default = scopedOverlay;
          };
        };
        mode = "shared";
      };
    in
    (homesOf h).uses-channel.services ? portableProbe && probeOf h "uses-channel" == "absent";

  lcs-shared-warns-with-user-output-and-docs =
    let
      w = ctxWarnings (host {
        source = overlaySource;
        mode = "shared";
      });
    in
    lib.length w == 1
    && lib.all (s: lib.hasInfix s (lib.head w)) [
      "`uses-channel`"
      "Writing a home.nix that works in every mechanism"
      "What a source flake brings"
      "sourceOverlayMode"
      "warnDroppedFromSource"
    ];

  lcs-shared-quiet-when-overlay-attributes-already-in-host-pkgs-without-forcing-them = quiet (host {
    source = mkSource { outputs.overlays.default = poisonOverlay; };
    mode = "shared";
    extra.overlays = [ hostPoisonOverlay ];
  });

  lcs-shared-warns-when-overlay-attributes-are-missing-in-host-pkgs =
    !(quiet (host {
      source = mkSource { outputs.overlays.default = poisonOverlay; };
      mode = "shared";
    }));

  lcs-shared-overlay-warning-silenced-per-source = quiet (host {
    source = mkSource {
      outputs.overlays.default = scopedOverlay;
      wrapper.warnDroppedFromSource = false;
    };
    mode = "shared";
  });

  lcs-no-outputs-no-warning = quiet (host {
    source = mkSource { };
    mode = "shared";
  });

  lcs-no-outputs-no-warning-scoped = quiet (host {
    source = mkSource { };
  });

  # -- mode resolution -------------------------------------------------------

  lcs-mode-default-is-scoped =
    probeOf (host { source = overlaySource; }) "uses-channel" == "from-source-overlay";

  lcs-mode-host-shared-applies-to-all-sources =
    probeOf (host {
      source = overlaySource;
      mode = "shared";
    }) "uses-channel" == "absent";

  lcs-mode-per-source-wins-over-host =
    let
      scopedSource = mkSource {
        outputs.overlays.default = scopedOverlay;
        wrapper.sourceOverlayMode = "scoped";
      };
      sharedSource = mkSource {
        outputs.overlays.default = scopedOverlay;
        wrapper.sourceOverlayMode = "shared";
      };
    in
    probeOf (host {
      source = scopedSource;
      mode = "shared";
    }) "uses-channel" == "from-source-overlay"
    && probeOf (host { source = sharedSource; }) "uses-channel" == "absent";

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
          outputs.homeModules.default = greetingModule;
          wrapper.sourceOverlayMode = "bogus";
        };
      }).config.warnings
    ).success;

  lcs-wrapper-unknown-key-throws =
    !(builtins.tryEval
      (host {
        source = mkSource {
          outputs.homeModules.default = greetingModule;
          wrapper.sourceOverlayModes = "scoped";
        };
      }).config.warnings
    ).success;

  # -- keys a system-managed home can never apply -----------------------------

  # -- gaps --------------------------------------------------------------------

  lcs-scoped-two-users-same-source-both-get-it =
    let
      h = host {
        source = mkSource {
          outputs.overlays.default = scopedOverlay;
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

  # -- gaps: one user from two sources, loginHomes users -----------------------

  # The same username in two sources is rejected by the registry whatever
  # the modes or per-source keys: no source's option can be silently picked.
  lcs-same-user-from-two-sources-throws =
    let
      a = mkSource {
        outputs.homeModules.default = greetingModule;
        wrapper.sourceOverlayMode = "shared";
      };
      b = mkSource {
        outputs.overlays.default = scopedOverlay;
        wrapper = {
          sourceOverlayMode = "scoped";
          warnDroppedFromSource = false;
        };
      };
      throws =
        mode:
        !(builtins.tryEval
          (host {
            source = a;
            inherit mode;
            extra.loginFlakeRef = [
              a
              b
            ];
          }).config.warnings
        ).success;
    in
    throws null && throws "scoped" && throws "shared";

  # Warnings describe system-managed homes only: a loginHomes user is
  # built standalone at first login, so its source's keys never warn,
  # whatever the per-source mode or `warnDroppedFromSource`.
  lcs-loginhomes-user-gets-no-context-warning =
    let
      outputs.overlays.default = scopedOverlay;
      warns =
        wrapper:
        ctxWarnings (host {
          source = mkSource { inherit outputs wrapper; };
          single = true;
          users = [ "uses-greeting" ];
          extra.loginHomes = [ "uses-greeting" ];
        });
      mixed = ctxWarnings (host {
        source = mkSource {
          inherit outputs;
          wrapper.sourceOverlayMode = "shared";
        };
        single = true;
        users = [
          "uses-greeting"
          "uses-channel"
        ];
        extra.loginHomes = [ "uses-greeting" ];
      });
    in
    warns { sourceOverlayMode = "shared"; } == [ ]
    &&
      warns {
        sourceOverlayMode = "shared";
        warnDroppedFromSource = true;
      } == [ ]
    &&
      warns {
        sourceOverlayMode = "shared";
        warnDroppedFromSource = false;
      } == [ ]
    && lib.length mixed == 1
    && lib.hasInfix "home of `uses-channel`" (lib.head mixed)
    && !(lib.hasInfix "uses-greeting" (lib.head mixed));
}
