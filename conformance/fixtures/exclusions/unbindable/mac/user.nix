# The gui home is excluded on a Mac — a system no contract seat runs on, so the exclusion excludes
# nothing the contract would ever build (ADR-0028, ADR-0029). Every line is well-typed; the value
# is what is wrong.
{
  contract.cli.enable = true;
  contract.gui = {
    enable = true;
    excludedSystems = [ "aarch64-darwin" ];
  };
}
