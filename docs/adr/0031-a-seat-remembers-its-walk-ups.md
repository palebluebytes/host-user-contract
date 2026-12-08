# A seat remembers its walk-ups

**Status:** Accepted (2026-12-08). Closes an account-takeover hole in the greeter of
[0018](0018-greeter-runtime-flow.md); applies the serial of [0019](0019-host-is-the-trust-anchor.md)
at the greeter, as [0011](0011-prebuilt-binding-mode.md) already applies it to a follow.

A walk-up's account persists on a tier-1 seat, and every login re-provisions it from the
`identity.json` in whatever tree the login fetched: the password, the login keys, the groups. A
follow holds a bound account to the newest signed tree it has run. The greeter held a walk-up to
nothing. The URL a walk-up types is not pinned, and the greeter compared no serial. Two attacks
followed from that:

- **Replay.** A signature never expires. Anyone holding an older signed tree of a walk-up, from
  before they changed their password, could host it anywhere, type its URL, log in with the old
  password, and provisioning would set the account's password back to the old hash.
- **Takeover by another wildcard key.** Any key in `contract.greeter.trustedSigners` may publish
  for any name. So anyone holding such a key could sign a tree for an existing walk-up's name, and
  provisioning would rewrite that account.

## Decision

**A seat keeps a walk-up record per walk-up name: the newest publish serial it accepted, and, for a
name a wildcard key published, the fingerprint of the key that published it first.**

- **A first login** (no record for the name) accepts any serial and any key the seat trusts. Once
  the person is admitted, and before the account is provisioned, the seat records the serial and,
  if a wildcard key signed, that key.
- **A name the host pins keys for** (`contract.trustedSigners.<user>`) is governed by the host's
  pin. Only those keys may sign it, and a wildcard key does not reach it. The seat records no key of
  its own for it, but it still records and checks the serial. The pin can move without the seat's
  operator, because the host already owns it.
- **A returning walk-up** is refused if its tree's serial is older than the recorded one, or, for a
  name the seat pinned, if a different key signed it. The refusal comes after signature verification
  and before the password is compared. Nothing is provisioned or activated, and the message names
  the reason: *is publish 3, older than publish 5 that dana runs*, or *is signed by a different key
  than dana was first published with here — ask this machine's operator*.
- **The record is root-owned seat state** and stays until an operator removes it, **even if the
  account is deleted**. A deleted walk-up's name stays pinned, so a stranger cannot reuse it.
  Freeing a name is a deliberate operator act. The record is the home-arrival route's own state for
  the name, written when a greeter calls the route, at `/var/lib/contract-greeter/walk-ups/<user>/`
  (`serial` and `key`). One program reads and writes it, so the follow's *never goes back* and the
  walk-up's are one rule (revised 2026-12-09, below).
- **Only a walk-up has a record.** An account the seat did not provision — root, a service account,
  an account the host declares and perhaps follows — is refused by the gate before its password is
  compared, and before the route writes anything for the name.
- **Recovery is operator-only.** A walk-up who loses or rotates their key asks the seat's operator,
  who removes the record. The next login then pins afresh.
- **Migration is a first login.** A walk-up provisioned before seats kept records has no record,
  so its next login records one.

The work lives on the **home-arrival route** a greeter login runs, as a follow does
([0011](0011-prebuilt-binding-mode.md)). `contract-verify` picks the keys that govern the name — a
host pin for it, else the keys trusted for any name — and reports which key it accepted and which
governed. The route's plan (`follow-plan.nix`) refuses an older serial and, for a name governed by
keys for any name, a key other than the recorded one, before the route's gate asks for the
password; its answer says which key to record. The route writes the record as soon as the gate
admits the person, before it builds, provisions or activates anything. Every change to an account
is then covered by a record: a first login whose activation fails after its account was
provisioned still holds the name to its key, and a returning walk-up's serial moves forward even if
a later step fails. The bind helper serializes logins per name, so two strangers racing for a new
name cannot both pass a check meant for only one of them.

*Revised 2026-12-09:* the record first lived in the greeter, with checks of its own in
`contract-greeter-auth`. That gave the serial two owners, the route's and the greeter's, which
could disagree. Moving the greeter onto the route moved the checks into the route; the rules are
unchanged. An account that no longer exists runs no home, so a deleted walk-up's next accepted
login activates one again even though the record survived.

The route keeps its state wherever its caller says. A follow keeps it in
`/var/lib/contract-follow/<user>/`, where 0.2.0 put it. A greeter keeps its walk-up records in
`/var/lib/contract-greeter/walk-ups/<user>/`. Two directories, not one, because a seat may follow
a declared account and greet walk-ups at once. In one shared directory, a walk-up tree claiming a
followed account's name would write into that account's state. In two, the walk-up gets nothing
for that name, and the follow's state is untouched. Nothing is migrated. The follow's directory is
where 0.2.0 left it, so a follow keeps its serial and edge key across the upgrade. No release wrote
walk-up records, so there is nothing of theirs to carry over. A walk-up provisioned by 0.2.0 has
no record, and its next login is a first login (above).

## Consequences

- **The greeter never goes back either.** A walk-up gets the same rule a followed home has: an older
  signed tree does not verify its way back in.
- **A wildcard key publishes a name once per seat.** It still may publish any name the seat has not
  seen. Once a name is recorded, only the key that published it first may publish it again on that
  seat, until an operator says otherwise.
- **A walk-up who rotates their key is locked out of every seat that knows them,** until each
  operator removes the record. That is the cost of having no in-band rotation (below).
- **Records accumulate.** They are small and outlive their accounts on purpose. Pruning them is an
  operator decision, because pruning is what frees a name.
- **The record is per seat.** Two seats share no state. A tree one seat refuses as a replay may
  still be a first login on a seat that has never seen the name.

## Considered alternatives

- **Accept the takeover and document it.** Anyone holding a wildcard key is trusted for every name,
  so the argument goes that they could take over any account anyway. Rejected: trusted to *publish a
  new person* is not trusted to *become an existing one*. And replay needs no key at all, only an
  old tree. The cost of the fix is one small file per name.
- **In-band rotation now**, where the old key signs a handover to a new one. Deferred, not rejected.
  It needs a handover format, a rule for chains of handovers, and a story for a lost key, which is
  exactly the case it cannot cover. Operator recovery covers both cases today. Rotation can be added
  later without changing what a record is.
- **Pin the URL instead of the key.** Rejected: a URL is where a tree is, not who signed it. A
  walk-up may move hosting, and an attacker can serve any tree from the same URL a walk-up uses.
- **Keep the record inside the home, or delete it with the account.** Rejected: the walk-up
  controls their home, and deleting the record with the account would hand the name to the next
  stranger who types it.
