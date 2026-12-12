# RIGHT: `channels.unstable` is declared in every home, whichever
# mechanism builds it.
{ config, ... }:
{
  home.stateVersion = "24.05";
  home.packages = [ config.nixpkgsLibExtensions.channels.unstable.hello ];
}
