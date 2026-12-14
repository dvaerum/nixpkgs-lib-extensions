{
  servicePorts,
  domain,
  lib,
  ...
}:
{
  # `servicePorts` decides an `imports` entry: only a specialArg can do that
  imports = lib.optional (servicePorts.web == 8080) {
    home.sessionVariables.RECOVER_IN_IMPORTS = "yes";
  };
  home.username = "ana";
  home.homeDirectory = "/home/ana";
  home.stateVersion = "24.05";
  home.sessionVariables.RECOVER_DOMAIN = domain;
  home.sessionVariables.RECOVER_IMAP = toString servicePorts.mail.imap;
}
