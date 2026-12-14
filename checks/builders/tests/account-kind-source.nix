# The account kind (`isSystemUser`) a user's function-form
# `users/<u>/_defaults.nix` decides is read with the same `rootPath` and
# `inputs` as every other evaluation of that file: a flake source's own, the
# consumer's for its own tree and for path sources. Fixtures: tree-inputs-a
# (source; user `inf`, system only when it sees `onlyA`) and
# tree-inputs-consumer (user `ing`, system only when it sees `consumerOnly`),
# each deciding through its own `account-kind.nix` found via `rootPath`.
{
  lib,
  myLib,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  treeA = fixturesDir + "/tree-inputs-a";
  consumerDir = fixturesDir + "/tree-inputs-consumer";

  consumerInputs = inputs // {
    consumerOnly = {
      outPath = "/nix/store/account-kind-consumerOnly";
    };
  };
  srcA = {
    outPath = toString treeA;
    inputs = inputs // {
      onlyA = {
        outPath = "/nix/store/account-kind-onlyA";
      };
    };
  };

  common = loginFlakeRef: {
    inputs = consumerInputs;
    inherit system;
    loginFlakeRef = [ loginFlakeRef ];
    rootPath = consumerDir;
    traceDiscoveredUsers = false;
  };

  sorted = lib.sort lib.lessThan;
  bothUsers = [
    "inf"
    "ing"
  ];

  systemManaged =
    loginFlakeRef:
    sorted
      (myLib.mkNixosSystem (
        common loginFlakeRef
        // {
          hostname = "account-kind-probe";
          loginHomes = [ ];
          users = bothUsers;
        }
      )).config.nixpkgsLibExtensions.systemUsers;

  standalone =
    loginFlakeRef: username:
    sorted
      (myLib.mkHomeConfiguration (
        common loginFlakeRef
        // {
          inherit username;
        }
      )).config.nixpkgsLibExtensions.systemUsers;

  planned =
    loginFlakeRef:
    myLib.buildConfigurations {
      _defaults = common loginFlakeRef // {
        loginHomes = [ ];
        users = bothUsers;
      };
      account-kind-probe = { };
    };
in
{
  aks-system-managed-uses-source-values =
    systemManaged srcA == [
      "inf"
      "ing"
    ];

  aks-path-source-keeps-consumer-values = systemManaged treeA == [ "ing" ];

  aks-consumer-built-standalone-uses-source-values =
    standalone srcA "inf" == [
      "inf"
      "ing"
    ];

  aks-consumer-built-standalone-path-source-keeps-consumer-values =
    standalone treeA "inf" == [ "ing" ];

  aks-planned-host-uses-source-values =
    sorted (planned srcA).nixosConfigurations.account-kind-probe.config.nixpkgsLibExtensions.systemUsers
    == [
      "inf"
      "ing"
    ];

  aks-planned-host-less-home-uses-source-values =
    sorted (planned srcA).homeConfigurations.inf.config.nixpkgsLibExtensions.systemUsers == [
      "inf"
      "ing"
    ];
}
