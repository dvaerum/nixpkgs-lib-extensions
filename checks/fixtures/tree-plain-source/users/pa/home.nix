{
  rootPath,
  inputs,
  probeArg,
  modulesPath,
  ...
}:
{
  home.username = "pa";
  home.homeDirectory = "/home/pa";
  home.stateVersion = "24.05";
  home.sessionVariables.PX_ROOT = baseNameOf (toString rootPath);
  home.sessionVariables.PX_INPUTS = inputs.pxInput.marker or "absent";
  home.sessionVariables.PX_ARG = probeArg;
  # the source's `modulesPath` extraSpecialArg is reserved: the module system's own wins
  home.sessionVariables.PX_MODULES_PATH = if modulesPath == "/recovered-bad" then "leaked" else "ok";
}
