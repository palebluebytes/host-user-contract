# The system-exclusion fixture

One-member users repos for `conformance/declaration.nix`'s exclusion claims (ADR-0029). Each
differs from the control in one value:

- `bindable/arm/` — **the control**: excludes its gui home on `aarch64-linux`, and reads back.
- `unbindable/mac/` — excludes `aarch64-darwin`, a system no contract seat runs on (ADR-0028).
- `misspelt/tri/` — excludes `x86_64-unknown-linux-gnu`: bindable, but not nixpkgs' own spelling,
  so it would match no build and exclude nothing.
- `dead/off/` — carries an exclusion on a gui mode it never enables: dead data.

`mkMembers` pointed at any directory but `bindable/` refuses by name.
