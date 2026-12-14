{
  dmaCfgOptional ? "cfg-default",
  ...
}:
{
  users.groups."dma-${dmaCfgOptional}" = { };
}
