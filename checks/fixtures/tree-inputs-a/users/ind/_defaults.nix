{ inputs, ... }:
{
  homeModules = [
    {
      home.sessionVariables.INPUTS_DEFAULTS = if inputs ? onlyA then inputs.onlyA.marker else "-";
    }
  ];
}
