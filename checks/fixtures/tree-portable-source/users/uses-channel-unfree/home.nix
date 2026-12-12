{ config, ... }:
{
  home.stateVersion = "24.05";
  home.packages = [ config.nixpkgsLibExtensions.channels.unstable.unrar ];
}
