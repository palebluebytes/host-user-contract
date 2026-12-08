# The PRIVILEGED half of a walk-up login: ties the eval-free ordering together (ADR-0018) and stops
# short of the session. It runs as root, one instance per connection on the greeter's bind socket
# (greeter.nix), and reads what the login UI collected — flake URL, username, password, one per line
# — from its stdin. The UI itself runs unprivileged and never touches the store or the account
# database; greetd opens the session afterwards, through PAM, as for any login (ADR-0017). The home
# BUILD (step 5/6) is the host's `contract.homeBuilder` — by default the source's own
# contractPackage, exactly what a follow builds (ADR-0011). The session it prepares is always
# secret-free (ADR-0003).
#
# Its last line on stdout is the answer: `ok <desktop>` once the account is realized and its home
# activated (the desktop is the selected mode's parameter, possibly empty). Anything else — a
# refusal, a failed build — ends without that line, and the UI shows what came before it.
{
  pkgs,
  lib,
  identityFile,
  # `users/<u>` and the published index's file name, single-sourced from ./published.nix.
  memberDirOf,
  publishedFileName,
  # The `allowed-uris` the build needs, from the source's own lock (./follow.nix).
  lockSchemesScript,
  tier,
  # The allowed-signers FILE the auth step verifies against, rendered by greeter.nix.
  signersFile,
  # The builder: the host's `contract.homeBuilder`, or the contract's default.
  builder,
  tier1NixConfig,
  authScript,
  provisionScript,
  # The mode-selection evaluator: the contract's OWN `selectModeOver`, executed at login. The seat's
  # run set and the floor are read from the contract inside it, so nothing about what this machine
  # can run is stated here — see ./mode-select-eval.nix.
  modeSelectScript,
  # The seat's own system, so the user's published index is read under the right key.
  system,
}:
pkgs.writeShellApplication {
  name = "contract-greeter-bind";
  runtimeInputs = [
    pkgs.nix
    pkgs.jq
    pkgs.coreutils
    authScript
    provisionScript
    modeSelectScript
  ];
  text = ''
    tier=${lib.escapeShellArg tier}
    signers=${signersFile}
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

    # 2. fetch the SOURCE + its whole INPUT CLOSURE — no flake OUTPUT is evaluated, so no user Nix
    # has run yet — and the closure is warmed so the step-5/6 restricted-eval build needs no
    # eval-time network (restrict-eval would otherwise block it). The repo's nixConfig is ignored
    # even here (accept-flake-config=false), so it cannot influence the fetch/lock, and no registry is
    # consulted: the URL typed is the source, never a name a registry could redirect.
    # A fresh fetcher cache, as a follow fetches: with a cached clone to fall back on, an unreachable
    # source would log a returning user in on the tree they had last time and call it current.
    cache=$(mktemp -d)
    trap 'rm -rf "$cache"' EXIT
    src=$(XDG_CACHE_HOME=$cache nix --option accept-flake-config false --option flake-registry "" \
      flake archive --json --refresh "$flake" | jq -r .path)

    # 3. authenticate EVAL-FREE (jq + crypt + Tier-1 signature) before any user Nix.
    printf '%s\n' "$password" | contract-greeter-auth "$src" "$username" "$tier" "$signers"

    # 4b. SELECT THE MODE — the same selection a declarative bind makes, because it is literally the
    # same code: `contract-select-mode` evaluates the contract's own bind checks and `selectModeOver`
    # over the member's PUBLISHED INDEX (ADR-0011), the very file a declarative bind reads. It is
    # data, signed with the rest of the member's directory, so selecting a mode runs none of the
    # user's Nix; a member with no index has not published, and is refused by name.
    index="$src/${memberDirOf "$username"}/${publishedFileName}"
    [ -f "$index" ] || {
      echo "greeter: $flake publishes no index for '$username' (${memberDirOf "<username>"}/${publishedFileName}) — publish it first" >&2
      exit 1
    }
    # A refusal here is the contract's own named diagnostic, thrown by the kernel itself.
    mode=$(contract-select-mode "$username" "$index")
    echo "greeter: binding '$username' in mode '$mode'" >&2

    # 4c. the selected mode's own PARAMETERS, off the same index. `desktop` is the one parameter a
    # seat consumes today (ADR-0021); a mode declaring none yields nothing and the launcher falls
    # back to the seat's default.
    desktop=$(jq -r --arg s "$system" --arg m "$mode" \
      '.systems[$s].modeParams[$m].desktop // ""' "$index")

    # 5/6. evaluate + build the home THROUGH the contract, under the contract-pinned restricted-eval
    # posture — handed to the builder as NIX_CONFIG so a naive `nix build` binding inherits the
    # floor; it augments the seat's nix.conf (experimental-features survive). The lock's own schemes
    # are allowed, exactly as a follow allows them, or no source with an input could build.
    uris=$(${lockSchemesScript})
    activation=$(env NIX_CONFIG="$evalConfig
    allowed-uris = $uris" ${builder} "$src" "$username" "$mode")

    # 7. FULLY realize the account (shell-side realization.nix) and activate the (secret-free) home.
    # The MODE goes with it: a graphical session's input groups ride the mode, so the account plan
    # needs to know which session shape this login was bound in.
    # stdout is the answer channel, so the activation's own chatter goes with the diagnostics.
    contract-greeter-provision "$username" "$src/${memberDirOf "$username"}/${identityFile}" "$activation" "$tier" "$mode" >&2

    # 8. hand back the desktop selected at 4c; greetd opens the session, the launcher renders it.
    echo "ok $desktop"
  '';
}
