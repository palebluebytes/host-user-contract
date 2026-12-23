# Conformance domain: a follow's STATUS (../follow-status.nix, ADR-0011) — the one record a follow
# keeps of itself while the machine is up, and what everybody is told from it: `contract-follow
# --status`, the desktop notification and a greeter. Two seams, both shipped programs run in a build:
# the recorder, driven with the events a follow has, and the reader, asked what it says after them.
# What the record is written FROM — a real follow, killed ones included — is ./follow-vm.nix's.
{
  lib,
  pkgs,
  followStatus,
}:
let
  status = followStatus.mkStatus pkgs {
    runDir = "run";
    stateDir = "state";
    unitPrefix = "contract-follow";
    # systemd's stand-in: what it says of the unit is what the test wrote.
    systemctl = "${pkgs.writeShellScript "systemctl" "cat active"}";
  };
  proof =
    pkgs.runCommand "contract-follow-status-test"
      {
        nativeBuildInputs = [
          status.recorder
          status.reader
          pkgs.jq
        ];
      }
      ''
        # The account is the build's own user: the recorder hands the record to it.
        me=$(id -un)
        # What systemd says of the unit that is tried again: in between tries unless said otherwise.
        unit_is() { echo "$1" > active; }
        unit_is activating
        fresh() { rm -rf run state; mkdir -p "run/$me" "state/$me"; }
        rec() { INVOCATION_ID=''${RUN_ID:-run-1} contract-follow-record "$me" "$@"; }
        says() { # <every line --status prints>
          got=$(contract-follow-status "$me")
          want=$(printf '%s\n' "$@")
          [ "$got" = "$want" ] || { printf 'FAIL: says\n%s\nnot\n%s\n' "$got" "$want" >&2; exit 1; }
        }
        tells() { # <key> <summary> <body>, as a notification is given them
          got=$(contract-follow-status --notify "$me")
          want=$(printf '%s\n' "$@")
          [ "$got" = "$want" ] || { printf 'FAIL: tells\n%s\nnot\n%s\n' "$got" "$want" >&2; exit 1; }
        }
        refuses() { if "$@" 2>err; then echo "FAIL: $* succeeded" >&2; exit 1; fi; }
        stage_a_home() { mkdir -p "state/$me/staged" && touch "state/$me/staged/key"; }
        ready='a new home is ready: it applies when you log out, or run `contract-follow` to apply it now'

        echo "# nothing followed yet"
        fresh
        says "no follow has run since this machine started"
        tells "" "" ""

        echo "# a follow with nothing new says so, and notifies nobody"
        rec begin; says "checking your source for a newer home"; tells "" "" ""
        rec end done; says "your home is up to date"; tells settled "Your home is up to date" ""

        echo "# building, then staged: when it applies, and how to apply it now"
        rec begin; rec stage building
        says "building your home"; tells building "Your new home is being built" "You can go on working."
        stage_a_home; rec end done
        says "$ready"
        tells staged "Your new home is ready" 'It applies when you log out, or run `contract-follow` to apply it now.'

        echo "# activated"
        rec begin; rec stage activating; says "activating your home"
        rm -r "state/$me/staged"; rec end done; says "your home is up to date"

        echo "# a first home that arrived in a session, until the next follow"
        rec begin; rec stage activating; rec in-session; rec end done
        says "your home is active: log out and back in to see all of it"
        tells arrived "Your home has arrived" "Log out and back in to see all of it."
        rec begin; rec end done; says "your home is up to date"

        echo "# failed and retrying, each saying why; the first cause stands"
        rec begin; rec cause fetch; rec cause activate; rec end retrying
        says "the last follow failed, and is tried again on its own: can't reach your source"
        tells retrying:fetch "Your home could not be updated" "Can't reach your source. It is tried again on its own."
        rec begin; rec stage building; rec cause build; stage_a_home; rec end failed
        says "the last follow failed: your home could not be built" "$ready"
        tells failed:build "Your home could not be updated" "Your home could not be built."

        echo "# a home staged before, applied though a newer one could not be had"
        rec begin; rec cause fetch; rec applied; rm -r "state/$me/staged"; rec end failed
        says "the last follow failed: can't reach your source" "the home that was ready is active now"
        tells applied:failed:fetch "Your new home is active" "Looking for a newer one failed: can't reach your source."
        [ "$(contract-follow-status --failure run-1 "$me")" = \
          "the home that was ready is active now, but looking for a newer one failed: can't reach your source" ]
        rec end retrying
        tells applied:retrying:fetch "Your new home is active" \
          "Looking for a newer one failed: can't reach your source. It is tried again on its own."
        rec begin; rec applied; rec end done; says "your home is up to date"

        echo "# stopped between tries: it is not tried again, whatever the record says"
        retrying() { contract-follow-status --retrying "$me"; }
        rec begin; rec cause fetch; rec end retrying; stage_a_home; retrying
        for state in inactive failed; do
          unit_is "$state"
          says "the last follow failed: can't reach your source" "$ready"
          refuses retrying
        done
        unit_is ""; retrying # nobody to ask: the record stands
        unit_is activating
        rec end failed; refuses retrying
        fresh; refuses retrying
        rec begin; stage_a_home; rec end done

        echo "# only a cause with words of ours is taken, and one from elsewhere is not repeated"
        rec begin
        refuses rec cause 'a line of a build log'
        refuses rec end somehow
        rec end failed
        jq '.cause = "a line of a build log"' "run/$me/status" > t && mv t "run/$me/status"
        says "the last follow failed: something went wrong on this host" "$ready"

        echo "# a follow that was killed settles its own record, and only its own"
        fresh; rec begin; rec stage building
        SERVICE_RESULT=timeout RUN_ID=run-2 rec settle; says "building your home"
        SERVICE_RESULT=timeout rec settle; says "the last follow failed: it took too long and was stopped"
        rec begin; SERVICE_RESULT=signal rec settle
        says "the last follow failed: it was stopped before it finished"
        rec begin; rec cause build; SERVICE_RESULT=exit-code rec settle
        says "the last follow failed: your home could not be built"
        rec begin; rec end done; SERVICE_RESULT=signal rec settle; says "your home is up to date"

        echo "# a run that never began a record leaves the last one alone, whatever it says"
        rec begin; rec cause build; rec end failed
        for event in "stage activating" "cause activate" in-session "end done"; do
          # shellcheck disable=SC2086
          RUN_ID=run-2 rec $event
        done
        says "the last follow failed: your home could not be built"

        echo "# why a given run failed, for whoever asked for that run"
        why() { contract-follow-status --failure "$1" "$me"; }
        rec begin; rec cause fetch; [ -z "$(why run-1)" ]
        rec end failed
        [ "$(why run-1)" = "can't reach your source" ]
        [ -z "$(why run-2)" ]
        rec end retrying
        [ "$(why run-1)" = "can't reach your source; a follow in the background tries again" ]
        rec end done; [ -z "$(why run-1)" ]

        echo "# the record is not the world's to read, and nothing half-written is left beside it"
        case "$(stat -c %a "run/$me/status")" in *0) ;; *) stat "run/$me/status" >&2; exit 1 ;; esac
        [ "$(ls -A "run/$me")" = status ]

        echo "# a name nobody follows here is said as such"
        refuses contract-follow-status nobody-here
        grep -q "is not followed on this host" err
        touch $out
      '';
in
{
  drvs = {
    followStatus = proof;
  };
  assertions = [
    {
      # Shown on a login screen after "couldn't get your home, starting without it: ".
      name = "follow status: a cause is one short line of plain words";
      ok = lib.all (c: lib.stringLength c <= 60 && builtins.match "[a-z' ]+" c != null) (
        lib.attrValues followStatus.causes
      );
    }
  ];
}
