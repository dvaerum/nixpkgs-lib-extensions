# Needs an option that a module must declare -- see modules/greeting.nix.
{ ... }:
{
  home.stateVersion = "24.05";
  services.portableProbe.greeting = "hello";
}
