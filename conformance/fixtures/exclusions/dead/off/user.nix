# The gui mode carries an exclusion and is never enabled: dead data, like any other setting of a
# mode nothing builds (ADR-0029).
{
  contract.cli.enable = true;
  contract.gui.excludedSystems = [ "aarch64-linux" ];
}
