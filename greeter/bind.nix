# The PRIVILEGED half of a walk-up login: ties the eval-free ordering together (ADR-0018) and stops
# short of the session. It runs as root, one instance per connection on the greeter's bind socket
# (greeter.nix, behind the framing server ./bind_serve.py), and reads what the broker collected —
# flake URL, username, password, one per line — from its stdin. The broker runs unprivileged and
# never touches the store or the account database; greetd opens the session afterwards, through PAM,
# as for any login (ADR-0017, ADR-0032).
#
# It is a follow at a login prompt (ADR-0011): the home arrives through the HOME-ARRIVAL ROUTE, the
# very program a follow runs (`contract-home-arrival`, ../follow.nix), which fetches, verifies,
# holds the name to the seat's walk-up record (ADR-0031), builds, roots, activates, applies program
# scope and records provenance. What this helper keeps is what a walk-up seat lacks a pin for:
# selecting the mode here, and — through the route's gate (./gate.nix) — authenticating the person
# and provisioning the account at runtime. The session it prepares is always secret-free (ADR-0003).
#
# stdout is the answer channel: a `progress <stage>` line as each stage begins (`stages` below: its
# own fetch, then the route's, through CONTRACT_REPORT_FD), then `ok <desktop>` once the account is
# realized and its home activated (the desktop is the selected mode's parameter, possibly empty) —
# or, when it declines, `refused <reason>`, the reason the framing server hands the broker, from this
# helper or from the route. Either way it exits non-zero without an `ok`. `retrying`, once at most,
# says a fetch failed and is tried again: it takes back a `refused` before it, and the stages it goes
# through again are reported again. stderr is the journal's: the whole story, Nix's own errors
# included.
#
# CONTRACT_PROGRESS_LOG, when the caller sets it, is where the walk-up's Nix writes its log, for the
# caller to read progress from; unset, nothing about its Nix changes.
{
  pkgs,
  lib,
  # Where a member's index sits in a source, single-sourced from ./published.nix.
  publishedIndexOf,
  # The home-arrival route, bound to this host's builder and program-scope policy. Its own resolve
  # step rides along (`homeArrival.resolve`, ../follow.nix).
  homeArrival,
  # The route's gate for a walk-up: authentication, then provisioning (./gate.nix).
  gateScript,
  tier,
  # The allowed-signers FILE the route verifies against, rendered by greeter.nix.
  signersFile,
  # The mode-selection evaluator: the contract's OWN `selectModeOver`, executed at login. The seat's
  # run set and the floor are read from the contract inside it, so nothing about what this machine
  # can run is stated here — see ./mode-select-eval.nix.
  modeSelectScript,
  # The exit status that says a fetch failed and nothing else did (../follow.nix), passed on by the
  # route and by its resolve step: the one failure that is tried again.
  fetchFailed,
  # The published index's runtime reader (./published.nix `mkIndexReader`): the mode's parameters
  # come off the index through its owner, defaults and version gate included, never a jq path.
  indexReader,
  # The seat's own system, so the user's published index is read under the right key.
  system,
}:
let
  # What git and Mercurial run in place of ssh for a walk-up's fetches: a refusal, whoever wrote the
  # URL. Every scheme Nix fetches over ssh goes through one of the two (`git+ssh:`, `hg+ssh:`).
  noSsh = pkgs.writeShellApplication {
    name = "contract-greeter-no-ssh";
    text = ''
      echo "greeter: a walk-up's source and the inputs its lock names are never fetched over ssh — the host's ssh identity is not theirs to use" >&2
      exit 1
    '';
  };
  # Mercurial's whole configuration for a walk-up's fetches: none of the host's, and no ssh.
  hgrc = pkgs.writeText "contract-greeter-hgrc" ''
    [ui]
    ssh = ${lib.getExe noSsh}
  '';
  # The STAGES this helper reports, each with what the person waiting reads while it runs: its own
  # fetch, then the route's (../follow.nix). The broker reads them from the seat file.
  stages = {
    fetching = "fetching your source";
  }
  // homeArrival.stages;
  # The seconds before a failed fetch is tried again: what a fetch leaves between its own attempts.
  retryDelay = 5;
  stage =
    name:
    assert lib.assertMsg (stages ? ${name}) "greeter: no bind stage '${name}'";
    name;
in
pkgs.writeShellApplication {
  name = "contract-greeter-bind";
  passthru = { inherit stages; };
  runtimeInputs = [
    pkgs.jq
    pkgs.coreutils
    pkgs.util-linux
    homeArrival.resolve
    homeArrival
    modeSelectScript
    indexReader
  ];
  text = ''
    tier=${lib.escapeShellArg tier}
    signers=${signersFile}
    system=${lib.escapeShellArg system}

    # A REFUSAL: why, once on the answer channel — what the broker shows the person — and to the
    # journal.
    refuse() {
      echo "greeter: $*" >&2
      echo "refused $*"
      exit 1
    }

    # 1. what the broker collected, one per line.
    read -r flake
    read -r username
    read -r password

    # The name a stranger typed names a walk-up record, a lock and an account: a plain name or none.
    case "$username" in
      "" | .* | -* | *[!A-Za-z0-9._-]*)
        refuse "'$username' is not a name this seat can give an account"
        ;;
    esac
    # One login per walk-up name at a time, from the record check to the record write — two
    # strangers racing for a new name with different keys must not both pass a check that only one
    # of them should (ADR-0031).
    install -d -m 700 /run/contract-greeter/locks
    exec 9>"/run/contract-greeter/locks/$username"
    flock 9

    # 2. RESOLVE the walk-up's PUBLISHED REVISION exactly as the route will — the route's own step
    # (`contract-resolve-published`, ../follow.nix): fetch main's head as data, verify the name's
    # published revision against this seat's signers, fetch the revision it names, and check that
    # tree is the one signed. No flake output is evaluated, so no user Nix has run yet. Fetched as a
    # follow fetches: no registry, the repo's nixConfig ignored, and a fresh fetcher cache, so an
    # unreachable source fails rather than logging a returning user in on the tree they had last
    # time. One attempt at a time, not a follow's six, and one retry for the whole login, which the
    # person waiting is told of (`again`).
    #
    # A STRANGER typed this URL, before any authentication, and this helper is root. So the fetch
    # may reach only what anyone could: a REMOTE git source, or a repository already in the
    # (world-readable) store — never a local file, which would copy whatever root can read into the
    # store for all to see. A source with no commits — a tarball, a `path:` — is refused too: a
    # publish points at a revision. And it carries none of the host's credentials: no git config or
    # credential helper, no access token, no netrc, and no ssh at all, so a private repository the
    # host can reach is not one a walk-up can fetch. The route runs under the same environment, so
    # this holds for every input the source's lock names too, not only for the source: `ssh` finds
    # root's identity and known hosts through the password database, never through $HOME, so a
    # `git+ssh:` lock entry — or a submodule — would otherwise reach whatever root's key reads (a
    # confused deputy). Git takes its ssh command from GIT_SSH_COMMAND before any other setting, and
    # Mercurial its own from the one configuration HGRCPATH names, so pointing both at a refusal
    # closes every fetch over ssh — `git+ssh:` and `hg+ssh:` alike — whoever wrote its URL. The build
    # adds its posture to this NIX_CONFIG rather than replacing it (`contract-build-home`), so the
    # home's own evaluation, too, runs with no netrc and no access token.
    not_fetchable() {
      refuse "'$flake' is not a source a walk-up login may fetch — give a git+https:// (or github:/gitlab:/sourcehut:) URL"
    }
    case "$flake" in
      # A `..` could climb out of the store from a `git+file:` URL, so no URL carries one.
      *..*) not_fetchable ;;
      git+https://* | github:* | gitlab:* | sourcehut:* | git+file:///nix/store/*) ;;
      *) not_fetchable ;;
    esac
    echo "progress ${stage "fetching"}"
    fetchHome=$(mktemp -d)
    trap 'rm -rf "$fetchHome"' EXIT
    uncredentialed() {
      # The log setting is one more line beside those that withhold: it says where Nix writes, not
      # what it may reach.
      local config="access-tokens =
    netrc-file = /dev/null"
      if [ -n "''${CONTRACT_PROGRESS_LOG:-}" ]; then
        config+=$'\n'"json-log-path = $CONTRACT_PROGRESS_LOG"
      fi
      env -u SSH_AUTH_SOCK HOME="$fetchHome" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
        GIT_SSH_VARIANT=simple GIT_SSH_COMMAND=${lib.getExe noSsh} HGRCPATH=${hgrc} \
        NIX_CONFIG="$config" "$@"
    }
    # ONE RETRY, for a fetch that failed and nothing else, which its status says: a refused publish
    # or a wrong password would be answered the same. One for the whole login, whichever of its
    # fetches — the source here, the source again or an input in the route — fails first.
    retried=
    again() { # <status>
      if [ "$1" != ${toString fetchFailed} ] || [ -n "$retried" ]; then return 1; fi
      retried=1
      echo "greeter: a fetch for '$username' failed — trying once more" >&2
      echo retrying
      sleep ${toString retryDelay}
    }
    until resolved=$(uncredentialed contract-resolve-published "$flake" "$username" "$signers" 1); do
      again "$?" || refuse "$resolved"
    done
    src=$(jq -r .path <<<"$resolved")

    # 3. SELECT THE MODE — the same selection a declarative bind makes, because it is literally the
    # same code: `contract-select-mode` evaluates the contract's own bind checks and `selectModeOver`
    # over the member's PUBLISHED INDEX (ADR-0011), the very file a declarative bind reads, read out
    # of the published revision. It is data, and the revision was verified above against the
    # seat's signers, so an index nobody this seat trusts published is never parsed as root, and
    # selecting a mode runs none of the user's Nix; a member with no index has not published, and
    # is refused by name. The route verifies again, and holds the name to its walk-up record,
    # before anybody is admitted.
    index="$src/${publishedIndexOf "$username"}"
    [ -f "$index" ] ||
      refuse "$flake publishes no index for '$username' (${publishedIndexOf "<username>"}) — publish it first"
    # A refusal here is the contract's own named diagnostic, thrown by the kernel itself.
    mode=$(contract-select-mode "$username" "$index") || refuse "$mode"
    echo "greeter: binding '$username' in mode '$mode'" >&2

    # 3b. the selected mode's own PARAMETERS, off the same index and through its owner — the
    # projection a declarative bind makes, so a parameter the index does not carry takes the mode
    # registry's default here exactly as it does there. `desktop` is the one parameter a seat
    # consumes today (ADR-0021); a mode that declares no such parameter yields none, and the
    # launcher falls back to the seat's default.
    params=$(contract-index-mode-params "$index" "$system" "$mode")
    desktop=$(jq -r '.desktop // empty' <<<"$params")

    # 4. the HOME-ARRIVAL ROUTE, handed the same source, the selected mode, this seat's
    # signers and tier, one fetch attempt, and the gate. It resolves the published revision afresh
    # — main may have moved since step 2, and the route checks the revision it builds still
    # publishes the mode selected here — verifies it and holds the name to
    # its walk-up record before the gate asks the password (on the route's stdin), builds before
    # the gate provisions the account, then activates, scopes and records — or refuses, saying why.
    # stdout is the answer channel, so the route's own chatter goes with the diagnostics, and the
    # stages it reports, and its refusal, come back on stdout through fd 5.
    # A fetch that fails here runs the whole route again: until its last fetch it has changed
    # nothing but the walk-up record, which the same publish passes again.
    exec 5>&1
    until printf '%s\n' "$password" |
      uncredentialed env CONTRACT_REPORT_FD=5 contract-home-arrival "$flake" "$username" "$mode" "$signers" "$tier" 1 \
        ${lib.getExe gateScript} >&2; do
      again "$?" || exit 1
    done

    # 5. hand back the desktop selected at 3b; greetd opens the session, the launcher renders it.
    echo "ok $desktop"
  '';
}
