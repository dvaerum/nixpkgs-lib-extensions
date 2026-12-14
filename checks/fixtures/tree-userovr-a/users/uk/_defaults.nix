# function form: `extra` with a path reached through the source's rootPath
{ rootPath, ... }:
{
  extra.homeModules = [ (rootPath + "/ud-module.nix") ];
}
