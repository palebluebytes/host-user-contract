# The gui home is excluded on a triple: the same platform as `x86_64-linux`, and bindable, but no
# build is ever keyed by that spelling, so it would exclude nothing (ADR-0029).
{
  contract.cli.enable = true;
  contract.gui = {
    enable = true;
    excludedSystems = [ "x86_64-unknown-linux-gnu" ];
  };
}
