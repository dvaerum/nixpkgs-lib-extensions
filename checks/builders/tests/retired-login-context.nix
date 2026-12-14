# A source flake that still exports `nixpkgsLibExtensionsLoginContext` has it
# IGNORED: nothing it carries changes `rootPath`, the collected input modules,
# `specialArgs`, `homeModules` or `overlays`, and the build warns once per
# source and host (`warnDroppedFromSource = false` silences it). Fixtures:
# tree-rootpath-{a,b,consumer} (users ana, ben, cora) and tree-recover-source
# (user ben reports which specialArgs reached it).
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
  recoverTree = fixturesDir + "/tree-recover-source";

  markerInput = name: {
    outPath = "/nix/store/retired-probe-${name}";
    homeModules.default.home.sessionVariables."ORIGIN_${name}" = "yes";
  };
  ctxOverlay = final: prev: { ctxMarker = "ctx"; };
  probeModule =
    { pkgs, ... }:
    {
      home.sessionVariables.CTX_MARKER = pkgs.ctxMarker or "absent";
    };

  # Every key the output used to carry.
  publishedEverything = {
    inputs = {
      ctxOnly = markerInput "ctxOnly";
    };
    rootPath = treeB;
    specialArgs.domain = "published.example";
    homeModules = [ { home.sessionVariables.CTX_MODULE = "yes"; } ];
    overlays = [ ctxOverlay ];
    inputContributions.srcA.homeModules = null;
    nixpkgs = inputs.nixpkgs;
    system = "x86_64-linux";
    nixpkgsConfig = { };
  };

  source =
    {
      dir ? treeA,
      published ? null,
      publishes ? published != null,
    }:
    {
      outPath = toString dir;
      inputs.srcA = markerInput "srcA";
    }
    // lib.optionalAttrs publishes { nixpkgsLibExtensionsLoginContext = published; };

  host =
    {
      loginFlakeRef,
      users ? [ "ana" ],
    }:
    myLib.mkNixosSystem {
      inherit inputs system users;
      loginFlakeRef = if builtins.isList loginFlakeRef then loginFlakeRef else [ loginFlakeRef ];
      hostname = "retired-probe";
      loginHomes = [ ];
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
      homeModules = [ probeModule ];
    };

  vars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
  retiredWarnings = h: lib.filter (lib.hasInfix "nixpkgsLibExtensionsLoginContext") h.config.warnings;

  published = host { loginFlakeRef = source { published = publishedEverything; }; };
  plain = host { loginFlakeRef = source { }; };
in
{
  # -- a published output has no effect ---------------------------------------

  rlc-published-rootpath-is-ignored = (vars published "ana").TREE_MARKER == "tree-a";

  rlc-published-inputs-are-ignored =
    (vars published "ana") ? ORIGIN_srcA && !((vars published "ana") ? ORIGIN_ctxOnly);

  # the published `inputContributions` does not narrow the source's inputs
  rlc-published-input-contributions-are-ignored = (vars published "ana") ? ORIGIN_srcA;

  rlc-published-homemodules-and-overlays-are-ignored =
    !((vars published "ana") ? CTX_MODULE) && (vars published "ana").CTX_MARKER == "absent";

  rlc-published-core-keys-do-not-change-the-host =
    published.pkgs.stdenv.hostPlatform.system == system;

  rlc-published-specialargs-are-ignored =
    let
      h = myLib.mkNixosSystem {
        inherit inputs system;
        users = [ "ben" ];
        loginFlakeRef = [
          {
            outPath = toString recoverTree;
            inputs = { };
            nixpkgsLibExtensionsLoginContext.specialArgs.domain = "published.example";
          }
        ];
        hostname = "retired-probe-specialargs";
        loginHomes = [ ];
        rootPath = fixturesDir + "/tree-recover-consumer";
        traceDiscoveredUsers = false;
      };
    in
    (vars h "ben").RECOVER_DOMAIN == "none";

  rlc-published-output-is-ignored-for-standalone-homes =
    let
      home = myLib.mkHomeConfiguration {
        inherit inputs system;
        username = "ana";
        loginFlakeRef = [ (source { published = publishedEverything; }) ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
        homeModules = [ probeModule ];
      };
    in
    home.config.home.sessionVariables.TREE_MARKER == "tree-a"
    && !(home.config.home.sessionVariables ? ORIGIN_ctxOnly)
    && !(home.config.home.sessionVariables ? CTX_MODULE)
    && home.config.home.sessionVariables.CTX_MARKER == "absent";

  # -- the migration warning ---------------------------------------------------

  rlc-warns-once-naming-source-and-docs =
    let
      w = retiredWarnings published;
    in
    lib.length w == 1
    && lib.all (s: lib.hasInfix s (lib.head w)) [
      "host `retired-probe`"
      (toString treeA)
      "no longer read"
      "What a source flake brings"
      "warnDroppedFromSource"
      "`inputs` (its modules and overlays, and as a module argument of its files: the source's own `inputs` plus `self`)"
    ]
    && !(lib.hasInfix "No replacement: `inputs`" (lib.head w));

  rlc-warns-once-per-source-not-per-user =
    lib.length (
      retiredWarnings (host {
        loginFlakeRef = source {
          dir = recoverTree;
          published = { };
        };
        users = [
          "cleo"
          "ben"
        ];
      })
    ) == 1;

  rlc-warns-once-per-source =
    lib.length (
      retiredWarnings (host {
        loginFlakeRef = [
          (source { published = { }; })
          (source {
            dir = treeB;
            published = { };
          })
        ];
        users = [
          "ana"
          "ben"
        ];
      })
    ) == 2;

  rlc-warning-can-be-silenced =
    retiredWarnings (host {
      loginFlakeRef = {
        source = source { published = publishedEverything; };
        warnDroppedFromSource = false;
      };
    }) == [ ];

  rlc-no-output-no-warning = retiredWarnings plain == [ ];

  # the output's contents are never evaluated: an unevaluable value still
  # only warns
  rlc-contents-are-not-evaluated =
    lib.length (
      retiredWarnings (host {
        loginFlakeRef = source {
          publishes = true;
          published = throw "the retired output was evaluated";
        };
      })
    ) == 1;

  rlc-consumer-own-tree-is-not-warned =
    retiredWarnings (
      myLib.mkNixosSystem {
        inherit inputs system;
        users = [ "cora" ];
        hostname = "retired-probe-own";
        loginHomes = [ ];
        rootPath = {
          outPath = toString consumerDir;
          nixpkgsLibExtensionsLoginContext = { };
        };
        traceDiscoveredUsers = false;
      }
    ) == [ ];
}
