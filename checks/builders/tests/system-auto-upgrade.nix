# The host-level auto-upgrade wiring (systemAutoUpgradeModule): what the
# builder seeds into nixpkgs' `system.autoUpgrade` engine, which units
# the reboot policy produces, and how policy reaches the script as
# flags. The script's own behaviour (what counts as a login, the
# reminder ladder, the deadline) is covered by
# checks/system-auto-upgrade/script.nix.
{
  lib,
  myLib,
  inputs,
  system,
  ...
}:
let
  liveRef = "git+https://example.org/nixos-config.git";

  hostWith =
    extra:
    (myLib.buildNixosConfigurations {
      _defaults = {
        inherit inputs system;
        traceDiscoveredUsers = false;
        users = [ ];
      }
      // extra;
      upgradehost = { };
    }).upgradehost;

  withRef = (hostWith { systemAutoUpgradeFlakeRef = liveRef; }).config;
  withoutRef = (hostWith { }).config;
  disabled = (hostWith { systemAutoUpgrade = false; }).config;

  # the flake being built (inputs.self) carries a nixConfig; rootPath
  # stays on the example so nothing else about the host changes
  withNixConfig =
    fixture: extra:
    (hostWith (
      {
        inputs = inputs // {
          self = {
            outPath = toString fixture;
          };
        };
        rootPath = inputs.self;
      }
      // extra
    )).config;
  nixConfigWarnings = cfg: lib.filter (w: lib.hasInfix "--accept-flake-config" w) cfg.warnings;
  ignoringHost = withNixConfig ../../fixtures/flake-nixconfig {
    systemAutoUpgradeFlakeRef = liveRef;
  };

  # the ExecStart is one escaped command line; asserting on its TEXT is
  # what proves an option actually reaches the script rather than merely
  # being declared
  execOf = cfg: cfg.systemd.services.nixos-upgrade-policy.serviceConfig.ExecStart;
  execWith =
    homeModules: execOf (hostWith ({ systemAutoUpgradeFlakeRef = liveRef; } // homeModules)).config;
in
{
  # ── the engine: build and stage, never activate, never reboot ──
  system-auto-upgrade-engine-seeded =
    let
      u = withRef.system.autoUpgrade;
    in
    u.enable && u.flake == liveRef && u.operation == "boot" && u.allowReboot == false;

  # nixpkgs' own `system.autoUpgrade.upgrade` defaults to `true`, and its
  # generated script appends a bare `--upgrade` to the nixos-rebuild
  # invocation whenever `channel` is unset (exactly our case: we only
  # ever set `flake`) -- its own doc comment names flake-based upgrades
  # as precisely when to turn this off. Left unset, every host using
  # this module silently runs `nixos-rebuild boot --refresh --flake
  # <ref> --upgrade`, updating root's nix-channel subscription on every
  # unattended run -- confirmed live on a real deployed host.
  system-auto-upgrade-engine-does-not-touch-channels = withRef.system.autoUpgrade.upgrade == false;

  # ── the flake's nixConfig: off by default, one builder arg turns it on ──
  system-auto-upgrade-flake-config-off-by-default =
    !(lib.elem "--accept-flake-config" withRef.system.autoUpgrade.flags)
    && withRef.services.systemAutoUpgrade.acceptFlakeConfig == false;

  system-auto-upgrade-flake-config-accepted-when-enabled =
    lib.elem "--accept-flake-config"
      (hostWith {
        systemAutoUpgradeFlakeRef = liveRef;
        systemAutoUpgradeAcceptFlakeConfig = true;
      }).config.system.autoUpgrade.flags;

  # off + a nixConfig Nix would ignore -> say so, naming exactly the
  # ignored settings: not the always-applied bash-prompt, not the empty
  # extra-trusted-substituters
  system-auto-upgrade-warns-about-ignored-flake-config =
    let
      ws = nixConfigWarnings ignoringHost;
      w = lib.head ws;
    in
    lib.length ws == 1
    && lib.hasInfix "extra-substituters, extra-trusted-public-keys" w
    && lib.hasInfix "systemAutoUpgradeAcceptFlakeConfig" w
    && !(lib.hasInfix "bash-prompt" w)
    && !(lib.hasInfix "extra-trusted-substituters" w);

  # nothing the upgrade would miss -> nothing to warn about
  system-auto-upgrade-no-warning-for-harmless-flake-config =
    nixConfigWarnings (
      withNixConfig ../../fixtures/flake-nixconfig-harmless { systemAutoUpgradeFlakeRef = liveRef; }
    ) == [ ];

  system-auto-upgrade-no-warning-when-flake-config-accepted =
    nixConfigWarnings (
      withNixConfig ../../fixtures/flake-nixconfig {
        systemAutoUpgradeFlakeRef = liveRef;
        systemAutoUpgradeAcceptFlakeConfig = true;
      }
    ) == [ ];

  # no engine (switched off, or no ref to track) -> the flag would affect
  # nothing, so neither would the warning
  system-auto-upgrade-no-flake-config-warning-without-engine =
    nixConfigWarnings (
      withNixConfig ../../fixtures/flake-nixconfig {
        systemAutoUpgradeFlakeRef = liveRef;
        systemAutoUpgrade = false;
      }
    ) == [ ]
    && nixConfigWarnings (withNixConfig ../../fixtures/flake-nixconfig { }) == [ ];

  # `boot` is the whole point: with `switch` upstream would activate a
  # new kernel's userspace behind our back, and the reboot decision
  # would have nothing left to decide
  system-auto-upgrade-engine-schedule = withRef.system.autoUpgrade.dates == "04:45";

  # ── the policy: a service always, a timer unless polling is off ──
  system-auto-upgrade-units-present =
    withRef.systemd.services ? nixos-upgrade-policy && withRef.systemd.timers ? nixos-upgrade-policy;

  # ... and NOT bound to the engine. bindsTo on a Type=oneshot target
  # that has already exited stops this unit the instant it is ordered to
  # start -- the bug that kept the hand-rolled version from ever running.
  system-auto-upgrade-policy-not-bound =
    let
      s = withRef.systemd.services.nixos-upgrade-policy;
    in
    s.after == [ "nixos-upgrade.service" ]
    && s.wantedBy == [ "nixos-upgrade.service" ]
    && (s.bindsTo or [ ]) == [ ];

  # ── the unit must not be in its own restart set ─────────────────────
  # It runs `switch-to-configuration switch`, which stops every unit
  # whose store path changed -- including THIS one. Observed for real on
  # 2026-09-10: "stopping the following units: nixos-upgrade-policy.service
  # / Main process exited, code=killed, status=15/TERM", leaving the
  # activation half-applied. It fires precisely when the upgrade changes
  # the module itself, i.e. on every library bump.
  #
  # switch-to-configuration reads X-RestartIfChanged off the NEW unit and
  # puts it in units_to_skip (switch-to-configuration-ng/src/main.rs:738),
  # so assert both the option and the rendered key -- the option is what
  # we set, the key is what upstream actually reads.
  system-auto-upgrade-policy-not-in-its-own-restart-set =
    withRef.systemd.services.nixos-upgrade-policy.restartIfChanged == false;

  system-auto-upgrade-policy-emits-restart-if-changed-key = lib.hasInfix "X-RestartIfChanged=false" (
    builtins.readFile "${
      withRef.systemd.units."nixos-upgrade-policy.service".unit
    }/nixos-upgrade-policy.service"
  );

  system-auto-upgrade-poll-timer-defaults =
    let
      t = withRef.systemd.timers.nixos-upgrade-policy.timerConfig;
    in
    t.OnUnitActiveSec == "900s" && t.RandomizedDelaySec == "0s";

  # polling off means the poll TIMER goes away, and the script is told
  # so (0) rather than left to guess -- that is what makes it arm its
  # own wakeups instead of assuming something else will
  system-auto-upgrade-poll-disabled =
    let
      cfg =
        (hostWith {
          systemAutoUpgradeFlakeRef = liveRef;
          modules = [ { services.systemAutoUpgrade.pollIntervalSec = null; } ];
        }).config;
    in
    !(cfg.systemd.timers ? nixos-upgrade-policy) && lib.hasInfix "--poll-interval 0" (execOf cfg);

  # ── no ref: warn, create nothing ──
  system-auto-upgrade-no-units-without-ref = !(withoutRef.systemd.services ? nixos-upgrade-policy);

  system-auto-upgrade-warns-without-ref = lib.any (
    w: lib.hasInfix "no flake reference is configured" w
  ) withoutRef.warnings;

  # `systemAutoUpgrade = false` is the single off switch: nothing AND no nag
  system-auto-upgrade-disabled-is-silent =
    !(disabled.systemd.services ? nixos-upgrade-policy) && disabled.warnings == [ ];

  # ── a host's own definition beats the builder-seeded default ──
  system-auto-upgrade-consumer-overrides-builder =
    (hostWith {
      systemAutoUpgradeFlakeRef = liveRef;
      modules = [ { system.autoUpgrade.dates = "02:00"; } ];
    }).config.system.autoUpgrade.dates == "02:00";

  # ── policy reaches the script as flags ──
  system-auto-upgrade-window-wired = lib.hasInfix "--reboot-window 04:00-06:00" (execWith {
    modules = [
      {
        services.systemAutoUpgrade.rebootWindow = {
          lower = "04:00";
          upper = "06:00";
        };
      }
    ];
  });

  system-auto-upgrade-triggers-wired =
    lib.hasInfix "--reboot-triggers kernel,initrd,kernel-modules" (execOf withRef)
    && lib.hasInfix "--reboot-triggers kernel,initrd" (execWith {
      modules = [
        {
          services.systemAutoUpgrade.rebootTriggers = [
            "kernel"
            "initrd"
          ];
        }
      ];
    });

  system-auto-upgrade-reminder-ladder-wired = lib.hasInfix "--reminders 24:360,4:60,1:15" (
    execOf withRef
  );

  # the deadline is OFF by default, and "off" has to mean the flag is
  # ABSENT -- a --force-after with some placeholder value would quietly
  # reboot people
  system-auto-upgrade-no-deadline-by-default = !(lib.hasInfix "--force-after" (execOf withRef));

  system-auto-upgrade-deadline-wired = lib.hasInfix "--force-after 601200" (execWith {
    modules = [
      {
        services.systemAutoUpgrade.forceRebootAfter = {
          days = 6;
          hours = 23;
        };
      }
    ];
  });

  system-auto-upgrade-dry-run-wired = lib.hasInfix "--dry-run" (execWith {
    modules = [ { services.systemAutoUpgrade.dryRun = true; } ];
  });

  # switching is the DEFAULT, and "default" has to mean the flag is
  # ABSENT; a stray --no-activate would silently stop every fleet updating
  system-auto-upgrade-activates-by-default = !(lib.hasInfix "--no-activate" (execOf withRef));
  system-auto-upgrade-activation-defaults-to-switch =
    withRef.services.systemAutoUpgrade.activation == "switch";

  system-auto-upgrade-boot-activation-wired = lib.hasInfix "--no-activate" (execWith {
    modules = [ { services.systemAutoUpgrade.activation = "boot"; } ];
  });

  # the explicit default spelling must behave like leaving it unset
  system-auto-upgrade-switch-activation-wired =
    !(lib.hasInfix "--no-activate" (execWith {
      modules = [ { services.systemAutoUpgrade.activation = "switch"; } ];
    }));

  # `boot` composes with the other flags rather than replacing them
  system-auto-upgrade-boot-activation-keeps-other-flags =
    let
      exec = execWith {
        modules = [
          {
            services.systemAutoUpgrade.activation = "boot";
            services.systemAutoUpgrade.dryRun = true;
          }
        ];
      };
    in
    lib.hasInfix "--no-activate" exec
    && lib.hasInfix "--dry-run" exec
    && lib.hasInfix "--desktop-notify" exec;

  # a typo'd mode must be an eval error, not silently "switch"
  system-auto-upgrade-activation-rejects-unknown =
    !(builtins.tryEval (
      builtins.deepSeq (execWith {
        modules = [ { services.systemAutoUpgrade.activation = "stage"; } ];
      }) true
    )).success;

  system-auto-upgrade-desktop-notify-default = lib.hasInfix "--desktop-notify" (execOf withRef);

  # ── the engine's runtime cap must be one systemd actually honours ──
  # nixpkgs' nixos-upgrade is Type=oneshot, and systemd ignores
  # RuntimeMaxSec= on a oneshot ("has no effect in combination with
  # Type=oneshot. Ignoring.", logged on every reload), so the cap that
  # stops a hung unattended build never applied. TimeoutStartSec= is the
  # oneshot equivalent: it bounds the whole run.
  system-auto-upgrade-engine-is-oneshot =
    withRef.systemd.services.nixos-upgrade.serviceConfig.Type == "oneshot";

  system-auto-upgrade-engine-runtime-cap-not-ignored =
    !(withRef.systemd.services.nixos-upgrade.serviceConfig ? RuntimeMaxSec);

  system-auto-upgrade-engine-runtime-cap-via-timeout-start =
    toString (withRef.systemd.services.nixos-upgrade.serviceConfig.TimeoutStartSec or null)
    == toString withRef.services.systemAutoUpgrade.runtimeMaxSec;

  # ── credentials reach the ENGINE unit as environment, not as files ──
  # the hand-rolled version wrote /root/.git-credentials and left a
  # global credential.helper behind that its own postStop never undid
  system-auto-upgrade-git-credentials-wired =
    let
      env =
        (hostWith {
          systemAutoUpgradeFlakeRef = liveRef;
          modules = [
            { services.systemAutoUpgrade.gitCredentialsFile = "/run/secrets/nixos-upgrade-creds"; }
          ];
        }).config.systemd.services.nixos-upgrade.environment;
    in
    env.GIT_TERMINAL_PROMPT == "0"
    && env.GIT_CONFIG_VALUE_0 == ""
    && env.GIT_CONFIG_VALUE_1 == "store --file=/run/secrets/nixos-upgrade-creds";

  # with no file configured the chain is STILL narrowed to store-only:
  # GIT_TERMINAL_PROMPT does not govern a credential HELPER, so an
  # ambient oauth helper would otherwise wait on a browser forever
  system-auto-upgrade-credential-chain-always-reset =
    withRef.systemd.services.nixos-upgrade.environment.GIT_CONFIG_VALUE_1 == "store";

  system-auto-upgrade-ssh-key-wired =
    let
      env =
        (hostWith {
          systemAutoUpgradeFlakeRef = liveRef;
          modules = [
            {
              services.systemAutoUpgrade = {
                sshKeyPath = "/run/secrets/upgrade-key";
                sshExtraOptions = [ "StrictHostKeyChecking=accept-new" ];
              };
            }
          ];
        }).config.systemd.services.nixos-upgrade.environment;
    in
    lib.hasInfix "-i /run/secrets/upgrade-key" env.GIT_SSH_COMMAND
    && lib.hasInfix "IdentitiesOnly=yes" env.GIT_SSH_COMMAND
    && lib.hasInfix "BatchMode=yes" env.GIT_SSH_COMMAND
    && lib.hasInfix "StrictHostKeyChecking=accept-new" env.GIT_SSH_COMMAND;

  # ── reporting ──
  system-auto-upgrade-status-installed = lib.any (
    p: (p.name or "") == "nixos-upgrade-status"
  ) withRef.environment.systemPackages;

  system-auto-upgrade-status-line-wired = lib.hasInfix "nixos-upgrade-status --only-news" withRef.environment.interactiveShellInit;

  # ... and it must actually be VISIBLE in each shell exactly once.
  # NixOS pipes environment.interactiveShellInit into fish through
  # `fenv source ... > /dev/null`, which discards output -- so with the
  # default (useBabelfish = false) fish needs its own definition, and
  # with babelfish it must NOT get one or the line prints twice.
  system-auto-upgrade-status-line-fish-fenv =
    let
      cfg =
        (hostWith {
          systemAutoUpgradeFlakeRef = liveRef;
          modules = [ { programs.fish.enable = true; } ];
        }).config;
    in
    lib.hasInfix "nixos-upgrade-status" cfg.programs.fish.interactiveShellInit;

  system-auto-upgrade-status-line-fish-babelfish =
    let
      cfg =
        (hostWith {
          systemAutoUpgradeFlakeRef = liveRef;
          modules = [
            {
              programs.fish.enable = true;
              programs.fish.useBabelfish = true;
            }
          ];
        }).config;
    in
    !(lib.hasInfix "nixos-upgrade-status" cfg.programs.fish.interactiveShellInit);

  # a host with no fish at all gets no fish definition
  system-auto-upgrade-status-line-no-fish =
    !(lib.hasInfix "nixos-upgrade-status" withRef.programs.fish.interactiveShellInit);

  # ── the guard against two things racing to reboot ──
  system-auto-upgrade-asserts-allow-reboot-off =
    let
      failing = lib.filter (a: !a.assertion) (
        (hostWith {
          systemAutoUpgradeFlakeRef = liveRef;
          modules = [ { system.autoUpgrade.allowReboot = true; } ];
        }).config.assertions
      );
    in
    lib.any (a: lib.hasInfix "owns the reboot decision" a.message) failing;

  # ── switch-to-configuration is needed in EVERY mode ──
  # the default mode runs it to activate; the engine (`nixos-rebuild boot`)
  # runs it to write the boot entry, so stage-only needs it too. A host
  # without it is a misconfiguration, refused at eval rather than left to
  # move the profile and then fail
  system-auto-upgrade-asserts-switch-when-activating =
    let
      failing = lib.filter (a: !a.assertion) (
        (hostWith {
          systemAutoUpgradeFlakeRef = liveRef;
          modules = [ { system.switch.enable = false; } ];
        }).config.assertions
      );
    in
    lib.any (a: lib.hasInfix "system.switch.enable = false" a.message) failing;

  system-auto-upgrade-asserts-switch-when-staging-only =
    let
      failing = lib.filter (a: !a.assertion) (
        (hostWith {
          systemAutoUpgradeFlakeRef = liveRef;
          modules = [
            {
              system.switch.enable = false;
              services.systemAutoUpgrade.activation = "boot";
            }
          ];
        }).config.assertions
      );
    in
    lib.any (a: lib.hasInfix "system.switch.enable = false" a.message) failing;

  # the assertion lives under `mkIf wanted`: an image-based appliance that
  # does not use the module at all must keep building without switch
  system-auto-upgrade-no-switch-ok-when-unwanted =
    let
      failing = lib.filter (a: !a.assertion) (
        (hostWith {
          modules = [ { system.switch.enable = false; } ];
        }).config.assertions
      );
    in
    !(lib.any (a: lib.hasInfix "system.switch.enable = false" a.message) failing);

  # ── it reaches through the combined builder too ──
  system-auto-upgrade-through-build-configurations =
    let
      out = myLib.buildConfigurations {
        _defaults = {
          inherit inputs system;
          traceDiscoveredUsers = false;
          users = [ ];
          systemAutoUpgradeFlakeRef = liveRef;
        };
        combohost = { };
      };
    in
    out.nixosConfigurations.combohost.config.system.autoUpgrade.flake == liveRef;

  # ...and so does the activation mode, whichever builder produced the host
  system-auto-upgrade-activation-through-build-configurations =
    let
      out = myLib.buildConfigurations {
        _defaults = {
          inherit inputs system;
          traceDiscoveredUsers = false;
          users = [ ];
          systemAutoUpgradeFlakeRef = liveRef;
          modules = [ { services.systemAutoUpgrade.activation = "boot"; } ];
        };
        combohost = { };
      };
    in
    lib.hasInfix "--no-activate" (execOf out.nixosConfigurations.combohost.config);
}
