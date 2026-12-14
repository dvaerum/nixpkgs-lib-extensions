# A `loginFlakeRef` flake source has its home.nix files' extra module
# arguments recovered from its own built
# `homeConfigurations.<name>._module.specialArgs` (`<user>@<host>` first,
# then `<user>`), minus the names the library owns. When the source's home was built for another system
# than the host, derivation-valued arguments are dropped (nested too) with one
# warning per source and host. Fixtures: tree-recover-{source,second,consumer};
# every user's home reports which extra arguments reached it.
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
  tree = fixturesDir + "/tree-recover-source";
  treeTwo = fixturesDir + "/tree-recover-second";
  consumerDir = fixturesDir + "/tree-recover-consumer";

  otherSystem = if system == "x86_64-linux" then "aarch64-linux" else "x86_64-linux";

  fakeDrv = {
    type = "derivation";
    name = "recover-tool";
    outPath = "/nix/store/recover-tool";
  };

  srcInputs = inputs // {
    leakMarker = {
      outPath = "/nix/store/recover-leak-marker";
    };
  };

  specialArgs = {
    servicePorts = {
      web = 8080;
      mail.imap = 143;
    };
    domain = "one.example";
  };
  # a function and plain data survive; derivations do not cross systems
  extraArgs = {
    tool = fakeDrv;
    nested = {
      drv = fakeDrv;
      keep = "kept";
      fn = x: x;
      list = [
        fakeDrv
        "plain"
      ];
    };
  };

  homesOf =
    {
      dir ? tree,
      users,
      args,
      builtFor ? system,
      modules ? [ ],
    }:
    myLib.buildHomeConfigurations {
      inputs = srcInputs;
      system = builtFor;
      rootPath = dir;
      inherit users;
      specialArgs = args;
      homeModules = modules;
      traceDiscoveredUsers = false;
    };

  flake = dir: homes: {
    outPath = toString dir;
    inputs = srcInputs;
    homeConfigurations = homes;
  };
  noHomes = {
    outPath = toString tree;
    inputs = srcInputs;
  };

  baseHomes = homesOf {
    users = [
      "ana"
      "ben"
      "cleo"
    ];
    args = specialArgs // extraArgs;
  };
  baseSource = flake tree baseHomes;

  host =
    {
      loginFlakeRef,
      users ? [ "ben" ],
      hostname ? "recover-probe",
      extra ? { },
    }:
    myLib.mkNixosSystem (
      {
        inherit
          inputs
          system
          users
          hostname
          ;
        loginFlakeRef = if builtins.isList loginFlakeRef then loginFlakeRef else [ loginFlakeRef ];
        loginHomes = [ ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
      }
      // extra
    );

  vars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
  recWarnings = h: lib.filter (lib.hasInfix "recovered") h.config.warnings;

  standalone =
    {
      loginFlakeRef,
      username ? "ana",
    }:
    myLib.mkHomeConfiguration {
      inherit inputs system username;
      loginFlakeRef = [ loginFlakeRef ];
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
    };

  differentSystemHomes = homesOf {
    users = [
      "ana"
      "ben"
    ];
    args = specialArgs // extraArgs;
    builtFor = otherSystem;
  };
  differentHost = host {
    loginFlakeRef = flake tree differentSystemHomes;
    users = [
      "ana"
      "ben"
    ];
  };
in
{
  # -- recovered values reach the home ---------------------------------------

  rsa-recovered-values-reach-home-body =
    let
      h = host {
        loginFlakeRef = baseSource;
        users = [ "ana" ];
      };
    in
    (vars h "ana").RECOVER_DOMAIN == "one.example" && (vars h "ana").RECOVER_IMAP == "143";

  # the case `_module.args` cannot serve: an `imports` entry decided by the arg
  rsa-recovered-values-usable-inside-imports =
    let
      h = host {
        loginFlakeRef = baseSource;
        users = [ "ana" ];
      };
    in
    (vars h "ana").RECOVER_IN_IMPORTS or "absent" == "yes";

  rsa-nested-and-function-values-are-recovered =
    let
      h = host { loginFlakeRef = baseSource; };
    in
    (vars h "ben").RECOVER_NESTED_KEYS == "drv,fn,keep,list" && (vars h "ben").RECOVER_LIST_LEN == "2";

  rsa-trusted-configuration-nix-gets-recovered-args =
    (host {
      loginFlakeRef = {
        source = baseSource;
        allowNixosConfig = true;
      };
      users = [ "ana" ];
    }).config.users.groups
      ? recover-port-8080;

  # `inputs` is not recovered (reserved); the splice supplies the source's.
  rsa-inputs-is-the-sources-not-recovered =
    (vars (host { loginFlakeRef = baseSource; }) "ben").RECOVER_INPUTS == "source's";

  # -- clean fallbacks -------------------------------------------------------

  rsa-source-without-homeconfigurations-falls-back =
    let
      h = host { loginFlakeRef = noHomes; };
    in
    (vars h "ben").RECOVER_HAS_PORTS == "no" && (vars h "ben").RECOVER_DOMAIN == "none";

  rsa-user-without-matching-output-falls-back =
    let
      h = host {
        loginFlakeRef = baseSource;
        users = [ "dina" ];
      };
    in
    h.config.home-manager.users.dina.home.username == "dina";

  # the source's own home is broken (its builder-level module throws), the
  # consumer's build of the same user is not: reading must not break it
  rsa-source-home-that-throws-falls-back =
    let
      broken = homesOf {
        users = [ "cleo" ];
        args = specialArgs;
        modules = [ (throw "the source's own home is broken") ];
      };
      h = host {
        loginFlakeRef = flake tree broken;
        users = [ "cleo" ];
      };
    in
    h.config.home-manager.users.cleo.home.username == "cleo";

  rsa-host-specific-output-is-preferred =
    let
      hostHomes = homesOf {
        users = [ "ben" ];
        args = {
          domain = "host-specific.example";
        };
      };
      src = flake tree (baseHomes // { "ben@recover-probe" = hostHomes.ben; });
      h = host {
        loginFlakeRef = src;
        users = [
          "ben"
          "cleo"
        ];
      };
    in
    (vars h "ben").RECOVER_DOMAIN == "host-specific.example"
    &&
      (host {
        loginFlakeRef = src;
        hostname = "other-host";
      }).config.home-manager.users.ben.home.sessionVariables.RECOVER_DOMAIN == "one.example";

  # -- other origins are untouched -------------------------------------------

  rsa-consumer-tree-user-unaffected =
    let
      h = host {
        loginFlakeRef = baseSource;
        users = [
          "ben"
          "cora"
        ];
      };
    in
    (vars h "cora").RECOVER_HAS_PORTS == "no" && (vars h "ben").RECOVER_HAS_PORTS == "yes";

  rsa-path-source-unaffected =
    (vars (host { loginFlakeRef = tree; }) "ben").RECOVER_HAS_PORTS == "no";

  rsa-two-sources-recover-independently =
    let
      two = flake treeTwo (homesOf {
        dir = treeTwo;
        users = [ "eve" ];
        args = {
          domain = "two.example";
        };
      });
      h = host {
        loginFlakeRef = [
          baseSource
          two
        ];
        users = [
          "ben"
          "eve"
        ];
      };
    in
    (vars h "ben").RECOVER_DOMAIN == "one.example"
    && (vars h "eve").RECOVER_DOMAIN == "two.example"
    && (vars h "eve").RECOVER_HAS_PORTS == "no";

  # a home that was NOT built by this library: only its extraSpecialArgs show
  rsa-hand-rolled-home-recovers-its-extra-specialargs =
    let
      handRolled = inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = inputs.nixpkgs.legacyPackages.${system};
        extraSpecialArgs = {
          domain = "hand-rolled.example";
          inputs = srcInputs;
        };
        modules = [
          {
            home.username = "ben";
            home.homeDirectory = "/home/ben";
            home.stateVersion = "24.05";
          }
        ];
      };
      h = host { loginFlakeRef = flake tree { ben = handRolled; }; };
    in
    (vars h "ben").RECOVER_DOMAIN == "hand-rolled.example"
    && (vars h "ben").RECOVER_INPUTS == "source's";

  # -- another system --------------------------------------------------------

  rsa-different-system-keeps-plain-data-drops-derivations =
    (vars differentHost "ben").RECOVER_HAS_TOOL == "no"
    && (vars differentHost "ben").RECOVER_NESTED_KEYS == "fn,keep,list"
    && (vars differentHost "ben").RECOVER_LIST_LEN == "1"
    && (vars differentHost "ben").RECOVER_DOMAIN == "one.example";

  rsa-different-system-warns-once-naming-systems-and-args =
    let
      w = recWarnings differentHost;
    in
    lib.length w == 1
    && lib.hasInfix system (lib.head w)
    && lib.hasInfix otherSystem (lib.head w)
    && lib.hasInfix "tool" (lib.head w)
    && lib.hasInfix "nested.drv" (lib.head w)
    && lib.hasInfix "nested.list[0]" (lib.head w)
    && lib.hasInfix (toString tree) (lib.head w);

  rsa-different-system-warning-can-be-silenced =
    recWarnings (host {
      loginFlakeRef = {
        source = flake tree differentSystemHomes;
        warnDroppedFromSource = false;
      };
    }) == [ ];

  rsa-equal-system-keeps-everything-and-is-quiet =
    let
      h = host { loginFlakeRef = baseSource; };
    in
    (vars h "ben").RECOVER_HAS_TOOL == "yes"
    && (vars h "ben").RECOVER_NESTED_KEYS == "drv,fn,keep,list"
    && recWarnings h == [ ];

  # -- standalone (login-managed) --------------------------------------------

  rsa-standalone-recovers-and-uses-in-imports =
    let
      home = standalone { loginFlakeRef = baseSource; };
    in
    home.config.home.sessionVariables.RECOVER_IN_IMPORTS or "absent" == "yes"
    && home.config.home.sessionVariables.RECOVER_DOMAIN == "one.example";

  # -- the names stripped from a recovered set -------------------------------

  # Everything the builder itself puts into specialArgs is on the list the
  # recovery strips (so it can never leak into, or override, a home) ...
  rsa-reserved-names-cover-every-builder-specialarg =
    let
      passed =
        lib.attrNames
          (sharedInternal.mkContext null {
            inherit inputs system;
          }).mySpecialArguments;
    in
    lib.subtractLists sharedInternal.reservedSpecialArgNames passed == [ ];

  # ... and each listed name is one a specialArgs may not redefine.
  rsa-every-reserved-name-is-refused-as-a-specialarg = lib.all (
    n:
    !(builtins.tryEval (
      (sharedInternal.mkContext null {
        inherit inputs system;
        hostname = "reserved-probe";
        specialArgs.${n} = null;
      }).mySpecialArguments
    )).success
  ) sharedInternal.reservedSpecialArgNames;
}
