# One home.nix, three mechanisms: the SOURCE flake's own standalone build,
# a consumer's login-managed build, and a consumer's system-managed build.
# Pins what each carries over from the source's builder arguments, so the
# worked examples in docs/getting-started.md ("Writing a home.nix that
# works in every mechanism") cannot drift from the library's behaviour.
# The fixture homes live in fixtures/tree-portable-source.
{
  lib,
  myLib,
  inputs,
  system,
  mkProbeSystem,
  fixturesDir,
  exampleDir,
  nixpkgs,
  ...
}:
let
  sourceDir = fixturesDir + "/tree-portable-source";
  greetingModule = sourceDir + "/modules/greeting.nix";
  allModules = sourceDir + "/modules/default.nix";

  # An overlay defining its OWN attribute, as a source's standalone build
  # would -- exactly what a home must not depend on.
  privateOverlay = final: prev: {
    unstable = nixpkgs.legacyPackages.${prev.stdenv.hostPlatform.system};
  };
  # What a source flake would export as `overlays.default`.
  toolOverlay = final: prev: {
    portable-tool = final.callPackage (sourceDir + "/modules/tool-package.nix") { };
  };

  mkSource =
    {
      exports ? { },
      context ? { },
    }:
    let
      self = {
        outPath = toString sourceDir;
      }
      // exports;
    in
    self
    // {
      nixpkgsLibExtensionsLoginContext = {
        inputs = inputs // {
          inherit self;
        };
      }
      // context;
    };

  # Publishes only `inputs`: the source's own builder arguments stay private.
  plainSource = mkSource { };
  # The same, exporting its module and overlay as flake outputs.
  exportingSource = mkSource {
    exports = {
      homeModules.default = allModules;
      overlays.default = toolOverlay;
    };
  };

  forced =
    cfg:
    let
      probe = builtins.tryEval (builtins.deepSeq (map (p: p.name) cfg.home.packages) cfg.home.packages);
    in
    probe.success;

  # The source building its own users, passing builder-level arguments.
  ownHome =
    user: args:
    (myLib.mkHomeConfiguration (
      {
        inputs = inputs // {
          self = {
            outPath = toString sourceDir;
          };
        };
        inherit system;
        rootPath = sourceDir;
        username = user;
        traceDiscoveredUsers = false;
      }
      // args
    ));

  # A consumer building a source's user as a login-managed (standalone) home.
  loginManagedHome =
    source: user:
    (myLib.mkHomeConfiguration {
      inherit inputs system;
      rootPath = exampleDir;
      loginFlakeRef = source;
      username = user;
      traceDiscoveredUsers = false;
    });

  # A consumer building the same users system-managed.
  systemManaged =
    {
      source,
      users,
      consumerInputs ? inputs,
      extra ? { },
    }:
    (myLib.mkNixosSystem (
      {
        inputs = consumerInputs;
        inherit system users;
        hostname = "portable-probe";
        loginHomes = [ ];
        loginFlakeRef = source;
        rootPath = exampleDir;
        traceDiscoveredUsers = false;
      }
      // extra
    ));

  sharedHost = mkProbeSystem {
    inherit inputs system;
    hostname = "portable-shared";
    users = [
      "uses-private-overlay"
      "uses-channel"
      "uses-channel-unfree"
      "uses-greeting"
    ];
    loginHomes = [ ];
    loginFlakeRef = plainSource;
    rootPath = exampleDir;
  };
  sharedHomes = sharedHost.config.home-manager.users;

  exportingHomes =
    (systemManaged {
      source = exportingSource;
      consumerInputs = inputs // {
        example-home-config = exportingSource;
      };
      users = [
        "uses-greeting"
        "uses-package-option"
        "uses-overlay-package"
      ];
    }).config.home-manager.users;

  unrarOf =
    homes:
    lib.findFirst (
      p: lib.getName p == "unrar"
    ) (throw "unrar is not among the home's packages") homes.uses-channel-unfree.home.packages;

  # A host WITHOUT the source's `nixpkgs-unstable` input.
  hostWithoutUnstable =
    (systemManaged {
      source = plainSource;
      consumerInputs = removeAttrs inputs [ "nixpkgs-unstable" ];
      users = [ "uses-channel" ];
    }).config.home-manager.users;
in
{
  # -- standalone: the source's own build gets every builder argument -----

  portable-own-build-private-overlay-works =
    (ownHome "uses-private-overlay" { overlays = [ privateOverlay ]; }).pkgs ? unstable
    && forced (ownHome "uses-private-overlay" { overlays = [ privateOverlay ]; }).config;

  portable-own-build-homemodules-argument-works =
    (ownHome "uses-greeting" { homeModules = [ greetingModule ]; })
    .config.home.sessionVariables.PORTABLE_GREETING == "hello";

  portable-own-build-channel-works = forced (ownHome "uses-channel" { }).config;

  portable-own-build-picks-up-own-exports =
    (ownHome "uses-greeting" {
      inputs = inputs // {
        self = exportingSource;
      };
    }).config.home.sessionVariables.PORTABLE_GREETING == "hello";

  # -- system-managed: the builder-level arguments are NOT carried ---------

  portable-system-managed-channel-works = forced sharedHomes.uses-channel;

  portable-system-managed-private-overlay-attribute-missing =
    sharedHost.config.home-manager.useGlobalPkgs && !(sharedHost.pkgs ? unstable);

  portable-system-managed-private-module-option-missing =
    !(builtins.tryEval sharedHomes.uses-greeting.services.portableProbe.greeting).success;

  # An unfree package reached through `channels` needs the HOST's
  # allowedUnfreePackages, not the source's.
  portable-system-managed-unfree-channel-refused-without-host-allowlist =
    !(builtins.tryEval (unrarOf sharedHomes).drvPath).success;

  portable-system-managed-unfree-channel-allowed-by-host-allowlist =
    lib.isString
      (unrarOf
        (systemManaged {
          source = plainSource;
          users = [ "uses-channel-unfree" ];
          extra.allowedUnfreePackages = [ "unrar" ];
        }).config.home-manager.users
      ).drvPath;

  # `channels` is backed by the HOST's own `nixpkgs-*` inputs.
  portable-system-managed-channels-come-from-host-inputs =
    sharedHomes.uses-channel.nixpkgsLibExtensions.channels ? unstable
    && !(hostWithoutUnstable.uses-channel.nixpkgsLibExtensions.channels ? unstable);

  # -- exported outputs reach system-managed homes via the consumer's input

  portable-exported-module-reaches-system-managed =
    exportingHomes.uses-greeting.home.sessionVariables.PORTABLE_GREETING == "hello"
    && forced exportingHomes.uses-package-option;

  portable-exported-overlay-reaches-system-managed = forced exportingHomes.uses-overlay-package;

  # -- login-managed: only what the source's loginContext publishes --------

  portable-login-managed-builder-overlay-not-carried =
    !((loginManagedHome plainSource "uses-private-overlay").pkgs ? unstable);

  portable-login-managed-loginContext-overlays-carried =
    (loginManagedHome (mkSource {
      context.overlays = [ privateOverlay ];
    }) "uses-private-overlay").pkgs
      ? unstable;

  portable-login-managed-module-argument-not-carried =
    !(builtins.tryEval (loginManagedHome plainSource "uses-greeting")
      .config.services.portableProbe.greeting).success;

  portable-login-managed-exported-module-carried =
    (loginManagedHome exportingSource "uses-greeting").config.home.sessionVariables.PORTABLE_GREETING
    == "hello";

  # -- system-managed: a loginContext's `overlays` are ignored --------------

  portable-system-managed-loginContext-overlays-ignored =
    !(systemManaged {
      source = mkSource { context.overlays = [ privateOverlay ]; };
      users = [ "uses-private-overlay" ];
    }).pkgs
      ? unstable;

  # A `homeModules` key in the loginContext is not read by either route.
  portable-loginContext-homemodules-key-ignored =
    let
      source = mkSource { context.homeModules = [ greetingModule ]; };
    in
    !(builtins.tryEval (loginManagedHome source "uses-greeting").config.services.portableProbe.greeting)
    .success
    && !(builtins.tryEval
      (systemManaged {
        inherit source;
        users = [ "uses-greeting" ];
      }).config.home-manager.users.uses-greeting.services.portableProbe.greeting
    ).success;
}
