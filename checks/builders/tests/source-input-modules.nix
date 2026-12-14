# Which auto-collected input home modules a SYSTEM-managed home gets:
# strictly those of where its user was discovered. A consumer-tree user (and a
# user from a path source, which carries no inputs) gets the consumer's; a user
# from a flake source gets the modules of THAT source's inputs -- its
# `source.inputs`, narrowed by the wrapper's `inputContributions` -- and none
# of the consumer's. Fixtures: tree-rootpath-{a,b,consumer} (users ana, ben,
# cora); every module here sets a session variable (or declares an option) that
# names its origin.
{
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

  # An input whose only export is a home module setting one variable.
  markerInput = name: {
    outPath = "/nix/store/origin-probe-${name}";
    homeModules.default.home.sessionVariables."ORIGIN_${name}" = "yes";
  };

  # Declares an option AND sets a variable naming `which`: two copies at
  # different store paths clash on the option when one home gets both.
  clashInput = which: {
    outPath = "/nix/store/origin-probe-clash-${which}";
    homeModules.default =
      { lib, ... }:
      {
        options.programs.originClash.enable = lib.mkEnableOption "origin clash probe";
        config.home.sessionVariables.ORIGIN_CLASH = which;
      };
  };

  # A flake-shaped source: `outPath` plus its own resolved `inputs`.
  flakeSource = dir: sourceInputs: {
    outPath = toString dir;
    inputs = sourceInputs;
  };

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
        # a list keeps the consumer's own tree (cora) next to the sources
        loginFlakeRef = if builtins.isList loginFlakeRef then loginFlakeRef else [ loginFlakeRef ];
        hostname = "input-modules-probe";
        loginHomes = [ ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
      }
      // extra
    );

  vars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
  has =
    h: u: n:
    (vars h u) ? ${n};

  consumerOnlyInput = {
    consumerOnly = markerInput "consumerOnly";
  };
  srcA = {
    srcA = markerInput "srcA";
  };
  srcB = {
    srcB = markerInput "srcB";
  };
in
{
  # -- a source user gets its own source's inputs' modules -----------------

  iom-source-user-gets-source-input-module = has (host {
    loginFlakeRef = flakeSource treeA srcA;
  }) "ana" "ORIGIN_srcA";

  # -- ... and none of the consumer's (strict per-origin) ------------------

  iom-source-user-does-not-get-consumer-input-module =
    let
      h = host {
        consumerInputs = consumerOnlyInput;
        loginFlakeRef = flakeSource treeA srcA;
      };
    in
    !(has h "ana" "ORIGIN_consumerOnly") && has h "ana" "ORIGIN_srcA";

  # -- the consumer's own users, and path sources, keep the consumer's -----

  iom-consumer-user-gets-consumer-input-module-not-source =
    let
      h = host {
        consumerInputs = consumerOnlyInput;
        loginFlakeRef = flakeSource treeA srcA;
      };
    in
    has h "cora" "ORIGIN_consumerOnly" && !(has h "cora" "ORIGIN_srcA");

  iom-path-source-user-falls-back-to-consumer-modules = has (host {
    consumerInputs = consumerOnlyInput;
    loginFlakeRef = treeA;
  }) "ana" "ORIGIN_consumerOnly";

  # a flake-shaped source with no `inputs` at all cannot be collected from
  iom-source-without-inputs-falls-back-to-consumer-modules = has (host {
    consumerInputs = consumerOnlyInput;
    loginFlakeRef = {
      outPath = toString treeA;
    };
  }) "ana" "ORIGIN_consumerOnly";

  # -- two sources ---------------------------------------------------------

  iom-two-sources-each-get-only-their-own =
    let
      h = host {
        consumerInputs = consumerOnlyInput;
        loginFlakeRef = [
          (flakeSource treeA srcA)
          (flakeSource treeB srcB)
        ];
        users = [
          "ana"
          "ben"
          "cora"
        ];
      };
    in
    has h "ana" "ORIGIN_srcA"
    && !(has h "ana" "ORIGIN_srcB")
    && has h "ben" "ORIGIN_srcB"
    && !(has h "ben" "ORIGIN_srcA")
    && !(has h "ana" "ORIGIN_consumerOnly")
    && !(has h "ben" "ORIGIN_consumerOnly")
    && has h "cora" "ORIGIN_consumerOnly";

  # -- the same input name on both sides -----------------------------------

  # Unfollowed: two different copies. Each side gets its own, and the
  # option they both declare is never merged into one home.
  iom-same-name-different-contents-each-gets-own =
    let
      h = host {
        consumerInputs.clash = clashInput "consumer";
        loginFlakeRef = flakeSource treeA { clash = clashInput "source"; };
      };
    in
    (vars h "ana").ORIGIN_CLASH == "source" && (vars h "cora").ORIGIN_CLASH == "consumer";

  # `follows`: the very same input on both sides.
  iom-same-name-identical-input-works =
    let
      shared = clashInput "shared";
      h = host {
        consumerInputs.clash = shared;
        loginFlakeRef = flakeSource treeA { clash = shared; };
      };
    in
    (vars h "ana").ORIGIN_CLASH == "shared" && (vars h "cora").ORIGIN_CLASH == "shared";

  # -- the wrapper's inputContributions ------------------------------------

  iom-wrapper-input-contributions-narrow-the-collection =
    let
      h = host {
        loginFlakeRef = {
          source = flakeSource treeA (srcA // srcB);
          inputContributions.srcA.homeModules = null;
        };
      };
    in
    !(has h "ana" "ORIGIN_srcA") && has h "ana" "ORIGIN_srcB";

  # the wrapper key narrows the source's inputs only, never the consumer's
  iom-wrapper-input-contributions-leave-consumer-users-alone =
    let
      h = host {
        consumerInputs = consumerOnlyInput;
        loginFlakeRef = {
          source = flakeSource treeA srcA;
          inputContributions.consumerOnly.homeModules = null;
        };
      };
    in
    has h "cora" "ORIGIN_consumerOnly";

  iom-wrapper-input-contributions-apply-to-standalone-homes =
    let
      home = myLib.mkHomeConfiguration {
        inherit inputs system;
        username = "ana";
        loginFlakeRef = [
          {
            source = flakeSource treeA (srcA // srcB);
            inputContributions.srcA.homeModules = null;
          }
        ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
      };
    in
    !(home.config.home.sessionVariables ? ORIGIN_srcA)
    && home.config.home.sessionVariables ? ORIGIN_srcB;

  # same validation and messages as the builder argument of that name
  iom-wrapper-input-contributions-validation-throws =
    let
      accepted =
        contributions:
        (builtins.tryEval (
          (host {
            loginFlakeRef = {
              source = flakeSource treeA srcA;
              inputContributions = contributions;
            };
          }).config.home-manager.users.ana.home.sessionVariables.ORIGIN_srcA
        )).success;
    in
    !(accepted { nope.homeModules = null; })
    && !(accepted { srcA.nope = null; })
    && !(accepted { srcA.homeModules = [ "nope" ]; })
    && accepted { srcA.homeModules = "*"; };

  # -- what still reaches EVERY home ---------------------------------------

  iom-explicit-home-modules-and-library-modules-reach-source-user =
    let
      h = host {
        consumerInputs = consumerOnlyInput;
        loginFlakeRef = flakeSource treeA srcA;
        extra.homeModules = [
          { home.sessionVariables.ORIGIN_EXPLICIT = "yes"; }
        ];
      };
    in
    has h "ana" "ORIGIN_EXPLICIT"
    && has h "cora" "ORIGIN_EXPLICIT"
    && h.config.home-manager.users.ana.nixpkgsLibExtensions.hostname == "input-modules-probe";

  # -- the source's own `self` ---------------------------------------------

  # A flake's `inputs` does not list `self`, so the source's own outputs
  # are collected as an input named `self`: its `homeModules.default`
  # reaches its users (and not the consumer's -- see source-own-outputs.nix).
  iom-source-own-homemodules-are-collected = has (host {
    loginFlakeRef = (flakeSource treeA srcA) // {
      homeModules.default.home.sessionVariables.ORIGIN_SELF = "yes";
    };
  }) "ana" "ORIGIN_SELF";

  # -- the standalone (login-managed) mechanism follows the same rule -------

  iom-standalone-source-user-gets-source-modules-not-consumer =
    let
      home = myLib.mkHomeConfiguration {
        inputs = inputs // consumerOnlyInput;
        inherit system;
        username = "ana";
        loginFlakeRef = [ (flakeSource treeA srcA) ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
      };
    in
    home.config.home.sessionVariables ? ORIGIN_srcA
    && !(home.config.home.sessionVariables ? ORIGIN_consumerOnly);
}
