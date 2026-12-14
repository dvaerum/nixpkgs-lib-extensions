# The `inputs` MODULE ARGUMENT of a `loginFlakeRef` flake source's own files
# is the source's: `source.inputs // { self = <the source flake value>; }`,
# spliced per user like `rootPath` -- in home.nix and what it imports by
# path, a trusted configuration.nix, a `_defaults.nix` function file and a
# consumer-built standalone home. The consumer's own users and the host's
# modules keep the consumer's `inputs`; a path/string source, or a flake
# value without usable `inputs`, does too. Fixtures tree-inputs-{a,b,consumer}
# report what `inputs` holds as "<onlyA>_<onlyB>_<consumerOnly>_<self marker>".
{
  lib,
  myLib,
  sharedInternal,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  treeA = fixturesDir + "/tree-inputs-a";
  treeB = fixturesDir + "/tree-inputs-b";
  consumerDir = fixturesDir + "/tree-inputs-consumer";

  markerInput = name: marker: {
    outPath = "/nix/store/inputs-arg-${name}";
    inherit marker;
  };
  consumerInputs = inputs // {
    consumerOnly = markerInput "consumerOnly" "c";
  };

  flake =
    dir: marker: extraInputs: extra:
    {
      outPath = toString dir;
      inherit marker;
      inputs = inputs // extraInputs;
    }
    // extra;
  srcA = flake treeA "self-a" { onlyA = markerInput "onlyA" "a"; } { };
  srcB = flake treeB "self-b" { onlyB = markerInput "onlyB" "b"; } { };

  host =
    {
      loginFlakeRef,
      users,
      extra ? { },
    }:
    myLib.mkNixosSystem (
      {
        inputs = consumerInputs;
        inherit system users;
        loginFlakeRef = if builtins.isList loginFlakeRef then loginFlakeRef else [ loginFlakeRef ];
        hostname = "inputs-arg-probe";
        loginHomes = [ ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
      }
      // extra
    );

  vars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
  consumerSees = "-_-_c_-";
  aSees = "a_-_-_self-a";
in
{
  iar-system-managed-home-sees-source-inputs =
    (vars (host {
      loginFlakeRef = srcA;
      users = [ "ina" ];
    }) "ina").INPUTS_HOME == aSees;

  iar-nested-import-and-imports-list-see-source-inputs =
    let
      v = vars (host {
        loginFlakeRef = srcA;
        users = [ "ina" ];
      }) "ina";
    in
    v.INPUTS_NESTED == aSees && v.INPUTS_IN_IMPORTS or "absent" == "yes";

  iar-trusted-configuration-nix-sees-source-inputs =
    (host {
      loginFlakeRef = {
        source = srcA;
        allowNixosConfig = true;
      };
      users = [ "ina" ];
    }).config.users.groups
      ? "inputs-probe-${aSees}";

  iar-defaults-nix-and-standalone-home-see-source-inputs =
    let
      home =
        (myLib.buildHomeConfigurations {
          inputs = consumerInputs;
          inherit system;
          loginFlakeRef = srcA;
          rootPath = consumerDir;
          users = [ "ind" ];
          traceDiscoveredUsers = false;
        }).ind.config.home.sessionVariables;
    in
    home.INPUTS_DEFAULTS == "a" && home.INPUTS_HOME == aSees;

  iar-consumer-built-standalone-home-sees-source-inputs =
    (myLib.mkHomeConfiguration {
      inputs = consumerInputs;
      inherit system;
      username = "ina";
      loginFlakeRef = [ srcA ];
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
    }).config.home.sessionVariables.INPUTS_HOME == aSees;

  iar-consumer-own-user-keeps-consumer-inputs =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [
          "ina"
          "inc"
        ];
      };
    in
    (vars h "inc").INPUTS_HOME == consumerSees && (vars h "ina").INPUTS_HOME == aSees;

  iar-host-modules-keep-consumer-inputs =
    (host {
      loginFlakeRef = srcA;
      users = [ "ina" ];
      extra.modules = [
        (
          { inputs, ... }:
          {
            users.groups."host-sees-${if inputs ? consumerOnly then "consumer" else "other"}" = { };
          }
        )
      ];
    }).config.users.groups
      ? host-sees-consumer;

  iar-two-sources-each-see-their-own =
    let
      h = host {
        loginFlakeRef = [
          srcA
          srcB
        ];
        users = [
          "ina"
          "inb"
        ];
      };
    in
    (vars h "ina").INPUTS_HOME == aSees && (vars h "inb").INPUTS_HOME == "-_b_-_self-b";

  iar-path-source-keeps-consumer-inputs =
    (vars (host {
      loginFlakeRef = [ treeA ];
      users = [ "ina" ];
    }) "ina").INPUTS_HOME == consumerSees;

  # A flake value without usable `inputs` splices nothing: the home sees the
  # consumer's inputs, not an empty set plus `self`. Reports what it saw so
  # a regression is a named failure with the observed marker.
  iar-flake-value-without-inputs-keeps-consumer-inputs =
    let
      seen =
        (vars (host {
          loginFlakeRef = [
            {
              outPath = toString treeA;
              marker = "self-a";
            }
          ];
          users = [ "ina" ];
        }) "ina").INPUTS_HOME;
    in
    if seen == consumerSees then
      true
    else
      "expected the consumer's inputs (${consumerSees}), the home saw ${seen}";

  # `inputs` is a reserved name, never recovered from the source's built
  # home; the splice supplies it, so a hand-built home's own value is moot.
  iar-recovered-specialargs-never-carry-inputs =
    let
      built = inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = inputs.nixpkgs.legacyPackages.${system};
        extraSpecialArgs = {
          domain = "x.example";
          inputs.onlyB = markerInput "onlyB" "b";
        };
        modules = [
          {
            home.username = "ina";
            home.homeDirectory = "/home/ina";
            home.stateVersion = "24.05";
          }
        ];
      };
      source = srcA // {
        homeConfigurations.ina = built;
      };
      recovered = sharedInternal.recoverSpecialArgs {
        sourceRoot = source;
        username = "ina";
        hostname = "inputs-arg-probe";
        inherit system;
      };
    in
    recovered.args.domain == "x.example"
    && !(recovered.args ? inputs)
    &&
      (vars (host {
        loginFlakeRef = source;
        users = [ "ina" ];
      }) "ina").INPUTS_HOME == aSees;
}
