# The overlays of a `loginFlakeRef` flake source's OWN inputs reach that
# source's users -- on the pkgs private to their home, in ONE appendOverlays
# together with the source's own `overlays.default` (inputs' first, own last),
# the way those inputs' MODULES already do. Same collector and rules as the
# consumer's (default/sole-entry, `inputContributions` per input: `null`, a
# name list, `"*"`; unknown names throw). An input the consumer has too (same
# `outPath`) is already in the host's pkgs and is not applied again; one with
# the same name but another `outPath` is applied for the source's users, the
# source's copy winning. `shared` mode applies nothing and warns.
# Fixtures: tree-rootpath-{a,b,consumer} (users ana, ben, cora); a counter
# overlay makes "applied twice" visible as a count of 2.
{
  lib,
  myLib,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  treeA = fixturesDir + "/tree-rootpath-a";
  treeB = fixturesDir + "/tree-rootpath-b";
  consumerDir = fixturesDir + "/tree-rootpath-consumer";

  # An input whose `overlays.default` marks the package set and counts how
  # many times it was applied.
  overlayInput =
    {
      path,
      marker,
    }:
    {
      outPath = "/nix/store/${path}";
      overlays.default = final: prev: {
        sioPkg = marker;
        sioCount = (prev.sioCount or 0) + 1;
      };
    };
  dep = overlayInput {
    path = "sio-dep";
    marker = "dep";
  };
  depOther = overlayInput {
    path = "sio-dep-other";
    marker = "consumer-dep";
  };

  probeModule =
    { pkgs, ... }:
    {
      home.sessionVariables.SIO_PKG = pkgs.sioPkg or "absent";
      home.sessionVariables.SIO_COUNT = toString (pkgs.sioCount or 0);
      home.sessionVariables.SIO_SEEN = pkgs.sioSeen or "absent";
      home.sessionVariables.SIO_A = pkgs.sioA or "absent";
      home.sessionVariables.SIO_B = pkgs.sioB or "absent";
    };

  source =
    {
      dir ? treeA,
      sourceInputs ? { },
      outputs ? { },
    }:
    {
      outPath = toString dir;
      inputs = sourceInputs;
    }
    // outputs;
  srcA = source { sourceInputs.dep = dep; };

  host =
    {
      consumerInputs ? { },
      loginFlakeRef,
      users ? [
        "ana"
        "cora"
      ],
      extra ? { },
    }:
    myLib.mkNixosSystem (
      {
        inputs = inputs // consumerInputs;
        inherit system users;
        loginFlakeRef = if builtins.isList loginFlakeRef then loginFlakeRef else [ loginFlakeRef ];
        hostname = "input-overlays-probe";
        loginHomes = [ ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
        homeModules = [ probeModule ];
      }
      // extra
    );

  vars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
  pkgOf = h: u: (vars h u).SIO_PKG;
  count = h: u: (vars h u).SIO_COUNT;
  sharedWarnings = h: lib.filter (lib.hasInfix "overlays of the source's inputs") h.config.warnings;

  standalone =
    {
      loginFlakeRef,
      consumerInputs ? { },
      extra ? { },
    }:
    (myLib.mkHomeConfiguration (
      {
        inputs = inputs // consumerInputs;
        inherit system;
        username = "ana";
        loginFlakeRef = [ loginFlakeRef ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
        homeModules = [ probeModule ];
      }
      // extra
    )).config.home.sessionVariables;

  catalogInput = {
    outPath = "/nix/store/sio-catalog";
    overlays = {
      a = final: prev: { sioA = "a"; };
      b = final: prev: { sioB = "b"; };
    };
  };
in
{
  # -- reaches the source's users, and only them -----------------------------

  sio-source-input-overlay-reaches-source-user-only =
    let
      h = host { loginFlakeRef = srcA; };
    in
    pkgOf h "ana" == "dep" && count h "ana" == "1" && pkgOf h "cora" == "absent" && !(h.pkgs ? sioPkg);

  sio-path-source-and-source-without-inputs-are-unchanged =
    let
      h = host { loginFlakeRef = [ treeA ]; };
      noInputs = host {
        loginFlakeRef = [
          {
            outPath = toString treeA;
            overlays.default = final: prev: { sioPkg = "own"; };
          }
        ];
      };
    in
    pkgOf h "ana" == "absent" && pkgOf noInputs "ana" == "own";

  # -- the consumer has the same input too -----------------------------------

  sio-same-input-in-consumer-is-applied-once =
    let
      h = host {
        consumerInputs.dep = dep;
        loginFlakeRef = srcA;
      };
    in
    count h "ana" == "1" && count h "cora" == "1" && (h.pkgs.sioCount or 0) == 1;

  # same input under another name in the consumer: identity is the outPath
  sio-same-outpath-under-another-name-is-applied-once =
    let
      h = host {
        consumerInputs.renamed = dep;
        loginFlakeRef = srcA;
      };
    in
    count h "ana" == "1";

  sio-same-name-other-outpath-source-copy-wins-for-source-user =
    let
      h = host {
        consumerInputs.dep = depOther;
        loginFlakeRef = srcA;
      };
    in
    pkgOf h "ana" == "dep"
    && count h "ana" == "2"
    && pkgOf h "cora" == "consumer-dep"
    && count h "cora" == "1"
    && h.pkgs.sioPkg == "consumer-dep";

  # the consumer switched its host-wide copy off: the source's users keep theirs
  sio-consumer-opt-out-still-applies-for-source-user =
    let
      h = host {
        consumerInputs.dep = dep;
        loginFlakeRef = srcA;
        extra.inputContributions.dep.overlays = null;
      };
    in
    count h "ana" == "1" && count h "cora" == "0";

  # -- the wrapper's inputContributions --------------------------------------

  sio-wrapper-can-switch-an-input-off =
    let
      h = host {
        loginFlakeRef = {
          source = srcA;
          inputContributions.dep.overlays = null;
        };
      };
    in
    pkgOf h "ana" == "absent";

  sio-wrapper-narrows-by-name =
    let
      s = source { sourceInputs.catalog = catalogInput; };
      h = host {
        loginFlakeRef = {
          source = s;
          inputContributions.catalog.overlays = [ "a" ];
        };
      };
      all = host {
        loginFlakeRef = {
          source = s;
          inputContributions.catalog.overlays = "*";
        };
      };
    in
    (vars h "ana").SIO_A == "a"
    && (vars h "ana").SIO_B == "absent"
    && (vars all "ana").SIO_A == "a"
    && (vars all "ana").SIO_B == "b";

  sio-catalog-without-default-throws-unless-narrowed =
    let
      s = source { sourceInputs.catalog = catalogInput; };
    in
    !(builtins.tryEval (pkgOf (host { loginFlakeRef = s; }) "ana")).success
    && (builtins.tryEval (
      pkgOf (host {
        loginFlakeRef = {
          source = s;
          inputContributions.catalog.overlays = null;
        };
      }) "ana"
    )).success;

  sio-unknown-overlay-name-throws =
    !(builtins.tryEval (
      pkgOf (host {
        loginFlakeRef = {
          source = source { sourceInputs.catalog = catalogInput; };
          inputContributions.catalog.overlays = [ "nope" ];
        };
      }) "ana"
    )).success;

  # -- order: inputs' overlays first, the source's own last ------------------

  sio-own-overlay-comes-after-input-overlays =
    let
      h = host {
        loginFlakeRef = source {
          sourceInputs.dep = dep;
          outputs.overlays.default = final: prev: {
            sioPkg = "own";
            sioSeen = prev.sioPkg or "none";
          };
        };
      };
      v = vars h "ana";
    in
    v.SIO_PKG == "own" && v.SIO_SEEN == "dep";

  # -- shared mode -----------------------------------------------------------

  sio-shared-mode-applies-nothing-and-warns-naming-input-overlays =
    let
      h = host {
        loginFlakeRef = {
          source = srcA;
          sourceOverlayMode = "shared";
        };
      };
    in
    pkgOf h "ana" == "absent"
    && lib.length (sharedWarnings h) == 1
    && lib.hasInfix "getting-started.md" (lib.head (sharedWarnings h));

  sio-shared-mode-warning-is-quiet-when-host-has-the-overlay =
    let
      h = host {
        consumerInputs.dep = dep;
        loginFlakeRef = {
          source = srcA;
          sourceOverlayMode = "shared";
        };
      };
    in
    sharedWarnings h == [ ];

  sio-shared-mode-warning-can-be-silenced =
    let
      h = host {
        loginFlakeRef = {
          source = srcA;
          sourceOverlayMode = "shared";
          warnDroppedFromSource = false;
        };
      };
    in
    sharedWarnings h == [ ];

  # -- no extra pkgs when nothing applies ------------------------------------

  sio-no-overlays-anywhere-leaves-pkgs-alone =
    let
      pkgsDefinitions =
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
      has =
        s:
        lib.elem libraryFile
          (host {
            loginFlakeRef = s;
            extra.homeModules = [
              probeModule
              pkgsDefinitions
            ];
          }).config.home-manager.users.ana.nixpkgsLibExtensions.probePkgsDefinitions;
    in
    !(has (source {
      sourceInputs.quiet = {
        outPath = "/nix/store/sio-quiet";
        homeModules.default = { };
      };
    }))
    && !(has {
      source = srcA;
      inputContributions.dep.overlays = null;
    })
    && has srcA;

  # -- two sources stay apart ------------------------------------------------

  sio-two-sources-each-get-their-own-input-overlays =
    let
      depB = overlayInput {
        path = "sio-dep-b";
        marker = "dep-b";
      };
      h = host {
        loginFlakeRef = [
          srcA
          (source {
            dir = treeB;
            sourceInputs.dep = depB;
          })
        ];
        users = [
          "ana"
          "ben"
          "cora"
        ];
      };
    in
    pkgOf h "ana" == "dep"
    && pkgOf h "ben" == "dep-b"
    && count h "ana" == "1"
    && count h "ben" == "1"
    && pkgOf h "cora" == "absent";

  # -- standalone (consumer-built) path stays consistent ---------------------

  sio-standalone-gets-source-input-overlays =
    let
      v = standalone { loginFlakeRef = srcA; };
    in
    v.SIO_PKG == "dep" && v.SIO_COUNT == "1";

  sio-standalone-does-not-apply-an-input-the-consumer-has =
    (standalone {
      consumerInputs.dep = dep;
      loginFlakeRef = srcA;
    }).SIO_COUNT == "1";

  sio-standalone-same-name-other-outpath-source-copy-wins =
    let
      v = standalone {
        consumerInputs.dep = depOther;
        loginFlakeRef = srcA;
      };
    in
    v.SIO_PKG == "dep" && v.SIO_COUNT == "2";

  # the consumer switched its own copy off: the standalone home keeps the source's
  sio-standalone-consumer-opt-out-still-applies =
    (standalone {
      consumerInputs.dep = dep;
      loginFlakeRef = srcA;
      extra.inputContributions.dep.overlays = null;
    }).SIO_COUNT == "1";

  sio-standalone-wrapper-contributions-apply =
    (standalone {
      loginFlakeRef = {
        source = srcA;
        inputContributions.dep.overlays = null;
      };
    }).SIO_PKG == "absent";

  sio-standalone-own-overlay-comes-last =
    let
      v = standalone {
        loginFlakeRef = source {
          sourceInputs.dep = dep;
          outputs.overlays.default = final: prev: {
            sioPkg = "own";
            sioSeen = prev.sioPkg or "none";
          };
        };
      };
    in
    v.SIO_PKG == "own" && v.SIO_SEEN == "dep";
}
