# Conformance fixtures

`members/` is a synthetic users directory for the member-set derivation — a member, a half-added
directory, and a non-directory entry. It has its own README.

`reference-contract-package/` and `reference-contract-package-gui/` are `contractPackage`-shaped
directories (an `activate` stub + a `contract-manifest.json` sidecar), the manifest schema's worked
example. Nothing binds them any more: a bind binds an account and follows the home (ADR-0011).

Their `contract-manifest.json` is **not hand-maintained**: it is byte-for-byte the output of the
manifest module's `writeManifest`. The two differ only in the frozen `mode` (`cli` and `gui`),
which is what lets `conformance/contract-package.nix` prove the mode coupling guard with a control
— the same host accepts one and refuses the other. That domain asserts each file equals
`writeManifest`'s output for its fields, so the fixtures cannot silently drift from the schema. To
regenerate after a schema change, copy `writeManifest`'s output for the same fields back into the
file (the equivalence assertion tells you when they diverge).

`sources/` holds committed SOURCE TREES — what a host pins: `users/<u>/identity.json` and
`users/<u>/published.json`, nothing else. `three-up` and `elsewhere` drive `bindContractUsers` over a
whole source (selection of a subset, `all`, a per-user source, a member with no index);
`follow-seat` is the pin the follow VMs bind. Each `published.json` is the renderer's output for the
member it describes, and `conformance/turnkey-bind.nix` claims so: when the contract version moves,
that claim fails first — rewrite each file's `version` (the VMs read the same files).

`private-repo-identity.json` is an identity carrying a `$6$` sha512crypt hash — legal under the
private-repo credential posture, and therefore the offender a `require = "yescrypt"` check must
reject.
