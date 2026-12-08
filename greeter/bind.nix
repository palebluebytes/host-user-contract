# The PRIVILEGED half of a walk-up login: ties the eval-free ordering together (ADR-0018) and stops
# short of the session. It runs as root, one instance per connection on the greeter's bind socket
# (greeter.nix), and reads what the login UI collected — flake URL, username, password, one per line
# — from its stdin. The UI itself runs unprivileged and never touches the store or the account
# database; greetd opens the session afterwards, through PAM, as for any login (ADR-0017).
#
# It is a follow at a login prompt (ADR-0011): it fetches, builds and activates with the SAME tools a
# follow runs (`homeTools`, ./follow.nix), so the two cannot differ in how a home arrives. What it
# adds is what a walk-up seat lacks a pin for — authenticating, selecting the mode and provisioning
# the account at runtime. The session it prepares is always secret-free (ADR-0003).
#
# Its last line on stdout is the answer: `ok <desktop>` once the account is realized and its home
# activated (the desktop is the selected mode's parameter, possibly empty). Anything else — a
# refusal, a failed build — ends without that line, and the UI shows what came before it.
{
  pkgs,
  lib,
  # Where a member's index and identity sit in a source, single-sourced from ./published.nix.
  publishedIndexOf,
  identityOf,
  # fetch / build / activate, shared with following (./follow.nix `mkHomeTools`).
  homeTools,
  tier,
  # The allowed-signers FILE the auth step verifies against, rendered by greeter.nix.
  signersFile,
  tier1NixConfig,
  authScript,
  provisionScript,
  # The seat's walk-up records (ADR-0031): where they live, and the tool that keeps them.
  walkUpRecords,
  walkUp,
  # The mode-selection evaluator: the contract's OWN `selectModeOver`, executed at login. The seat's
  # run set and the floor are read from the contract inside it, so nothing about what this machine
  # can run is stated here — see ./mode-select-eval.nix.
  modeSelectScript,
  # The published index's runtime reader (./published.nix `mkIndexReader`): the mode's parameters
  # come off the index through its owner, defaults and version gate included, never a jq path.
  indexReader,
  # The seat's own system, so the user's published index is read under the right key.
  system,
}:
pkgs.writeShellApplication {
  name = "contract-greeter-bind";
  runtimeInputs = [
    pkgs.jq
    pkgs.coreutils
    pkgs.util-linux
    homeTools.fetch
    homeTools.build
    authScript
    provisionScript
    modeSelectScript
    indexReader
    walkUp
  ];
  text = ''
    tier=${lib.escapeShellArg tier}
    signers=${signersFile}
    records=${lib.escapeShellArg walkUpRecords}
    system=${lib.escapeShellArg system}

    # The restricted-eval posture the home is built under, DISPATCHED BY TIER (ADR-0019): a
    # host-signed repo is still built under an eval posture it cannot widen. Tier-scoped on purpose
    # — tier2 (untrusted, ephemeral) is DEFERRED and refused HERE, before any build, rather than
    # silently building under tier1's floor. accept-flake-config=false is applied to the fetch too
    # (below), so the repo's own nixConfig is ignored even while locking.
    case "$tier" in
      tier1) evalConfig=${lib.escapeShellArg tier1NixConfig} ;;
      *) echo "greeter: no eval posture defined for tier '$tier' (tier2 deferred)" >&2; exit 1 ;;
    esac

    # 1. what the UI collected, one per line.
    read -r flake
    read -r username
    read -r password

    # The name a stranger typed names a walk-up record, a lock and an account: a plain name or none.
    case "$username" in
      "" | .* | -* | *[!A-Za-z0-9._-]*)
        echo "greeter: '$username' is not a name this seat can give an account" >&2
        exit 1
        ;;
    esac
    # One login per walk-up name at a time, from the record check to the record write — two
    # strangers racing for a new name with different keys must not both pass a check that only one
    # of them should (ADR-0031).
    install -d -m 700 "$records" /run/contract-greeter/locks
    exec 9>"/run/contract-greeter/locks/$username"
    flock 9

    # 2. fetch the SOURCE as data — no flake output is evaluated, so no user Nix has run yet — exactly
    # as a follow fetches it: no registry, the repo's nixConfig ignored, and a fresh fetcher cache, so
    # an unreachable source fails rather than logging a returning user in on the tree they had last
    # time. One attempt, not a follow's six: a person is waiting at the prompt, and may try again.
    #
    # A STRANGER typed this URL, before any authentication, and this helper is root. So the fetch
    # may reach only what anyone could: a REMOTE source, or a path already in the (world-readable)
    # store — never a local file, which would copy whatever root can read into the store for all to
    # see. And it carries none of the host's credentials: no git config or credential helper, no
    # access token, no netrc, no ssh key (no ssh scheme at all), so a private repository the host
    # can reach is not one a walk-up can fetch.
    case "$flake" in
      https://* | git+https://* | tarball+https://* | file+https://* | github:* | gitlab:* | sourcehut:* | path:/nix/store/*) ;;
      *)
        echo "greeter: '$flake' is not a source a walk-up login may fetch — give an https:// (or github:/gitlab:/sourcehut:) URL" >&2
        exit 1
        ;;
    esac
    fetchHome=$(mktemp -d)
    trap 'rm -rf "$fetchHome"' EXIT
    src=$(env HOME="$fetchHome" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
      NIX_CONFIG="access-tokens =
    netrc-file = /dev/null" \
      contract-fetch-source "$flake" 1 | jq -r .path)

    # 3. authenticate EVAL-FREE (jq + crypt + Tier-1 signature) before any user Nix — held to the
    # seat's walk-up record, so a returning walk-up's older tree, or one signed by a key other than
    # the one that first published the name here, is refused before its password is compared. What
    # comes back is what to record once the login has provisioned: `<serial> <key>`.
    accepted=$(printf '%s\n' "$password" | contract-greeter-auth "$src" "$username" "$tier" "$signers" "$records")

    # 4b. SELECT THE MODE — the same selection a declarative bind makes, because it is literally the
    # same code: `contract-select-mode` evaluates the contract's own bind checks and `selectModeOver`
    # over the member's PUBLISHED INDEX (ADR-0011), the very file a declarative bind reads. It is
    # data, signed with the rest of the member's directory, so selecting a mode runs none of the
    # user's Nix; a member with no index has not published, and is refused by name.
    index="$src/${publishedIndexOf "$username"}"
    [ -f "$index" ] || {
      echo "greeter: $flake publishes no index for '$username' (${publishedIndexOf "<username>"}) — publish it first" >&2
      exit 1
    }
    # A refusal here is the contract's own named diagnostic, thrown by the kernel itself.
    mode=$(contract-select-mode "$username" "$index")
    echo "greeter: binding '$username' in mode '$mode'" >&2

    # 4c. the selected mode's own PARAMETERS, off the same index and through its owner — the
    # projection a declarative bind makes, so a parameter the index does not carry takes the mode
    # registry's default here exactly as it does there. `desktop` is the one parameter a seat
    # consumes today (ADR-0021); a mode that declares no such parameter yields none, and the
    # launcher falls back to the seat's default.
    params=$(contract-index-mode-params "$index" "$system" "$mode")
    desktop=$(jq -r '.desktop // empty' <<<"$params")

    # 5/6. build the home exactly as a follow builds it — the host's `contract.homeBuilder` under
    # the restricted-eval posture, the input closure fetched first, the lock's own schemes allowed,
    # and a home frozen to another mode refused — except that the posture is dispatched by tier.
    activation=$(contract-build-home "$src" "$username" "$mode" "$evalConfig")

    # 7. FULLY realize the account (shell-side realization.nix) and activate the (secret-free) home.
    # The MODE goes with it: a graphical session's input groups ride the mode, so the account plan
    # needs to know which session shape this login was bound in.
    # stdout is the answer channel, so the activation's own chatter goes with the diagnostics.
    contract-greeter-provision "$username" "$src/${identityOf "$username"}" "$activation" "$tier" "$mode" >&2

    # 7b. REMEMBER the walk-up (ADR-0031): the serial it is now provisioned from, and — for a name
    # no host pin governs — the key that first published it. Only now, so a login that failed
    # anywhere above leaves the record as it was.
    read -r serial key <<<"$accepted"
    contract-greeter-walk-up record "$records" "$username" "$serial" "$key"

    # 8. hand back the desktop selected at 4c; greetd opens the session, the launcher renders it.
    echo "ok $desktop"
  '';
}
