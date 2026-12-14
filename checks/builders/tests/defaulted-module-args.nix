# A module file's argument WITH a default (`{ optionalArg ? "none", ... }:`)
# behaves as in a plain nixpkgs module: a value supplied by the module system,
# the library's special arguments, a source's recovered specialArgs or a user's
# `specialArgs` wins; otherwise the default is used. An argument WITHOUT a
# default that nobody supplies still fails. Fixtures: tree-defaulted-consumer
# (users da, db, dr) and tree-defaulted-source (sa, sb, sr); each user's
# home.nix reports what it received, `da`/`sa` also through a nested import.
{
  lib,
  myLib,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  consumerDir = fixturesDir + "/tree-defaulted-consumer";
  sourceDir = fixturesDir + "/tree-defaulted-source";
  pkgs0 = inputs.nixpkgs.legacyPackages.${system};

  plain =
    user: extraSpecialArgs:
    inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = pkgs0;
      inherit extraSpecialArgs;
      modules = [
        {
          home.username = user;
          home.homeDirectory = "/home/${user}";
          home.stateVersion = "24.05";
        }
      ];
    };

  source = {
    outPath = toString sourceDir;
    inherit inputs;
    homeConfigurations.sb = plain "sb" { dmaSupplied = "recovered"; };
  };

  host =
    {
      users,
      loginFlakeRef ? null,
      mode ? null,
    }:
    myLib.mkNixosSystem (
      {
        inherit inputs system users;
        hostname = "dma-host";
        rootPath = consumerDir;
        loginHomes = [ ];
        traceDiscoveredUsers = false;
        specialArgs = hostSpecialArgs;
      }
      // lib.optionalAttrs (loginFlakeRef != null) { inherit loginFlakeRef; }
      // lib.optionalAttrs (mode != null) { sourceOverlayMode = mode; }
    );

  standalone =
    {
      users,
      loginFlakeRef ? null,
    }:
    myLib.buildHomeConfigurations (
      {
        inherit inputs system users;
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
        specialArgs = hostSpecialArgs;
      }
      // lib.optionalAttrs (loginFlakeRef != null) { inherit loginFlakeRef; }
    );

  vars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
  svars = hs: u: hs.${u}.config.home.sessionVariables;
  evaluates = v: (builtins.tryEval (builtins.deepSeq v true)).success;
  is = want: got: if got == want then true else "expected `${want}`, got `${got}`";
  firstFailure = checks: lib.findFirst (c: c != true) true checks;
  pick = v: names: lib.concatStringsSep "|" (map (n: v.${n} or "absent") names);

  optionalKeys = [
    "DMA_OPTIONAL"
    "DMA_NESTED"
    "DMA_CTX"
  ];
  suppliedKeys = [
    "DMA_ROOT"
    "DMA_INPUTS"
    "DMA_SUPPLIED"
    "DMA_HOST_ARG"
    "DMA_USERNAME"
  ];
  hostSpecialArgs.dmaHostArg = "from-host";

  consumerHost = host {
    users = [
      "da"
      "db"
    ];
  };
  sourceHost =
    mode:
    host {
      users = [
        "sa"
        "sb"
      ];
      loginFlakeRef = source;
      inherit mode;
    };
in
{
  # -- a defaulted argument nobody supplies uses its default ------------------------

  dma-consumer-home-nix-defaulted-arg-uses-default = is "none|nested-default|ctx-default" (
    pick (vars consumerHost "da") optionalKeys
  );

  dma-source-home-nix-defaulted-arg-uses-default-shared = is "none|nested-default|absent" (
    pick (vars (sourceHost "shared") "sa") optionalKeys
  );

  dma-source-home-nix-defaulted-arg-uses-default-scoped = is "none|nested-default|absent" (
    pick (vars (sourceHost "scoped") "sa") optionalKeys
  );

  dma-standalone-consumer-home-defaulted-arg-uses-default = is "none|nested-default|ctx-default" (
    pick (svars (standalone { users = [ "da" ]; }) "da") optionalKeys
  );

  dma-standalone-source-home-defaulted-arg-uses-default = is "none|nested-default|absent" (
    pick (svars (standalone {
      users = [ "sa" ];
      loginFlakeRef = source;
    }) "sa") optionalKeys
  );

  dma-consumer-configuration-nix-defaulted-arg-uses-default =
    consumerHost.config.users.groups ? dma-cfg-default;

  dma-source-configuration-nix-defaulted-arg-uses-default =
    (host {
      users = [ "sa" ];
      loginFlakeRef = {
        source = source;
        allowNixosConfig = true;
      };
    }).config.users.groups
      ? dma-cfg-default;

  # -- a supplied value wins over the default ----------------------------------------

  dma-consumer-supplied-rootpath-inputs-and-userspecialargs-win = is "tree-defaulted-consumer|supplied|from-defaults|from-host|db" (
    pick (vars consumerHost "db") suppliedKeys
  );

  dma-source-supplied-rootpath-inputs-and-recovered-specialargs-win-shared = is "tree-defaulted-source|supplied|recovered|from-host|sb" (
    pick (vars (sourceHost "shared") "sb") suppliedKeys
  );

  dma-source-supplied-rootpath-inputs-and-recovered-specialargs-win-scoped = is "tree-defaulted-source|supplied|recovered|from-host|sb" (
    pick (vars (sourceHost "scoped") "sb") suppliedKeys
  );

  dma-standalone-source-supplied-values-win =
    is "tree-defaulted-source|supplied|recovered|from-host|sb"
      (
        pick (svars (standalone {
          users = [ "sb" ];
          loginFlakeRef = source;
        }) "sb") suppliedKeys
      );

  dma-standalone-consumer-supplied-values-win =
    is "tree-defaulted-consumer|supplied|from-defaults|from-host|db"
      (pick (svars (standalone { users = [ "db" ]; }) "db") suppliedKeys);

  # -- an argument without a default that nobody supplies still fails ---------------

  dma-consumer-required-arg-missing-still-fails =
    !(evaluates (vars (host { users = [ "dr" ]; }) "dr"));

  dma-source-required-arg-missing-still-fails =
    !(evaluates (
      vars (host {
        users = [ "sr" ];
        loginFlakeRef = source;
      }) "sr"
    ));

  dma-standalone-required-arg-missing-still-fails =
    !(evaluates (svars (standalone { users = [ "dr" ]; }) "dr"));

  # -- the documented limit: a name delivered only through `_module.args` ----------
  # (home-manager's `pkgs`) cannot be told apart from an absent one while the
  # module's `imports` are collected (reading `_module.args` then is an
  # infinite recursion, for the module system itself too), so a DEFAULTED
  # `pkgs` takes its default; declared without a default it is supplied.

  dma-defaulted-module-args-only-name-takes-its-default = firstFailure [
    (is "default" (vars (host { users = [ "dm" ]; }) "dm").DMA_PKGS)
    (is "default"
      (vars (host {
        users = [ "sm" ];
        loginFlakeRef = source;
      }) "sm").DMA_PKGS
    )
    (is "default" (svars (standalone { users = [ "dm" ]; }) "dm").DMA_PKGS)
  ];

  dma-required-module-args-only-name-is-supplied = firstFailure [
    (is "supplied" (vars (host { users = [ "dn" ]; }) "dn").DMA_PKGS)
    (is "supplied"
      (vars (host {
        users = [ "sn" ];
        loginFlakeRef = source;
      }) "sn").DMA_PKGS
    )
    (is "supplied" (svars (standalone { users = [ "dn" ]; }) "dn").DMA_PKGS)
  ];
}
