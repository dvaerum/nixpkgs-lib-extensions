# Vdev-topology validation shared by declareZfsDataDisk and
# declareZfsRootDisk: both take the same `vdevs` list, so both must reject
# the same malformed ones with the same messages.
{ lib }:
rec {
  # A vdev group's `mode` dictates the MINIMUM number of devicePaths it can
  # possibly mean something with -- disko itself does not enforce this (its
  # `mode` type is just a string enum, with no tie to a vdev's member
  # count), so an under-sized raidz would otherwise surface only as an
  # opaque `zpool create` failure at install time instead of an eval-time
  # throw naming the offending entry.
  modeMinDevices =
    functionName: index: mode:
    if mode == null then
      1
    else if
      lib.elem mode [
        "mirror"
        "raidz"
        "raidz1"
      ]
    then
      2
    else if mode == "raidz2" then
      3
    else if mode == "raidz3" then
      4
    else
      throw "${functionName}: `vdevs.[${toString index}].mode` must be `null`, `\"mirror\"`, `\"raidz\"`, `\"raidz1\"`, `\"raidz2\"`, or `\"raidz3\"`, but is `${builtins.toJSON mode}`.";

  checkVdev =
    functionName: index: vdev:
    if !(lib.isAttrs vdev) then
      throw "${functionName}: `vdevs.[${toString index}]` must be an attrset (`{ mode ? null; devicePaths; }`), but is a value of type `${builtins.typeOf vdev}`"
    else
      let
        mode = vdev.mode or null;
        devicePaths =
          if !(vdev ? devicePaths) then
            throw "${functionName}: `vdevs.[${toString index}]` is missing `devicePaths`"
          else if !(lib.isList vdev.devicePaths) then
            throw "${functionName}: `vdevs.[${toString index}].devicePaths` must be a list, but is a value of type `${builtins.typeOf vdev.devicePaths}`"
          else
            vdev.devicePaths;
        count = lib.length devicePaths;
        minDevices = modeMinDevices functionName index mode;
      in
      if mode == null && count != 1 then
        throw "${functionName}: `vdevs.[${toString index}]` has `mode = null` (an independent, unmirrored disk) but ${toString count} `devicePaths` -- `null` only ever means exactly ONE disk; list each additional disk as its own `vdevs` entry instead."
      else if count < minDevices then
        throw "${functionName}: `vdevs.[${toString index}]` has `mode = ${builtins.toJSON mode}`, which needs at least ${toString minDevices} `devicePaths`, but only ${toString count} were given."
      else
        {
          inherit mode devicePaths;
        };

  # The validated `vdevs` as a list of `{ mode; devicePaths; }`: shape,
  # per-mode minimum sizes, and no device in two places.
  checkVdevs =
    functionName: vdevs:
    let
      checked =
        if !(lib.isList vdevs) then
          throw "${functionName}: `vdevs` must be a list, but is a value of type `${builtins.typeOf vdevs}`"
        else if vdevs == [ ] then
          throw "${functionName}: `vdevs` is empty -- a pool needs at least one vdev."
        else
          lib.imap0 (checkVdev functionName) vdevs;
      allDevicePaths = lib.concatMap (v: v.devicePaths) checked;
      duplicateDevicePaths = lib.unique (
        lib.filter (p: lib.count (q: q == p) allDevicePaths > 1) allDevicePaths
      );
    in
    if duplicateDevicePaths == [ ] then
      checked
    else
      throw "${functionName}: the same device path is used in more than one `vdevs` entry (${lib.concatStringsSep ", " duplicateDevicePaths}); each device can only belong to one vdev.";

  # `null` -> disko's own `""` (the "independent single disk" marker in its
  # vdev-topology type); any other mode is disko's own string verbatim.
  diskoModeFor = mode: if mode == null then "" else mode;
}
