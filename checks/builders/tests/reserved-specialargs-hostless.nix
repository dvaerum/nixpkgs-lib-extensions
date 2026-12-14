# A reserved name in `specialArgs` throws -- for a host-less (standalone) home
# too, where there is no hostname to put in the message. The throw must be an
# ordinary, catchable one carrying the intended text. A throw's text is not
# readable in-language, so it is pinned through the message function (exposed
# as data, like `stringFlakeRefWarning`); the builders are pinned to throw.
# Fixtures: tree-userovr-consumer (uy), tree-userovr-a (uf, whose
# `_defaults.nix` sets the reserved `inputs`).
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
  consumerDir = fixturesDir + "/tree-userovr-consumer";
  badDefaultsDir = fixturesDir + "/tree-userovr-a";

  throws = v: !(builtins.tryEval (builtins.deepSeq v true)).success;
  message = sharedInternal.reservedSpecialArgsMessage;

  standaloneHome =
    {
      dir,
      user,
      specialArgs ? { },
    }:
    (myLib.buildHomeConfigurations {
      inherit inputs system specialArgs;
      rootPath = dir;
      users = [ user ];
      traceDiscoveredUsers = false;
    }).${user}.config.home.username;
in
{
  rsa-standalone-reserved-specialarg-throws =
    throws (standaloneHome {
      dir = consumerDir;
      user = "uy";
      specialArgs.tags = [ "nope" ];
    })
    && !(throws (standaloneHome {
      dir = consumerDir;
      user = "uy";
      specialArgs.fine = "ok";
    }));

  rsa-mkhomeconfiguration-reserved-specialarg-throws = throws (
    (myLib.mkHomeConfiguration {
      inherit inputs system;
      username = "uy";
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
      specialArgs.rootPath = "/elsewhere";
    }).config.home.username
  );

  rsa-standalone-user-defaults-reserved-specialarg-throws = throws (standaloneHome {
    dir = badDefaultsDir;
    user = "uf";
  });

  rsa-message-for-a-host-names-the-host =
    let
      m = message "web1" [ "tags" ];
    in
    lib.hasInfix "host `web1`: specialArgs may not redefine the reserved name(s) tags." m
    && lib.hasInfix "host `web1`'s own entry" m;

  rsa-message-for-a-hostless-home-says-so =
    let
      m = message null [
        "tags"
        "rootPath"
      ];
    in
    lib.hasInfix "a host-less home: specialArgs may not redefine the reserved name(s) tags, rootPath." m
    && lib.hasInfix "a host's own entry" m
    && !(lib.hasInfix "null" m);
}
