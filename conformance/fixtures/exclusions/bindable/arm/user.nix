# The control: the same declaration, excluding a system a seat CAN run on.
{
  contract.cli.enable = true;
  contract.gui = {
    enable = true;
    excludedSystems = [ "aarch64-linux" ];
  };
}
