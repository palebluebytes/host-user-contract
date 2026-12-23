# A FOLLOW'S STATUS (ADR-0011): the one record a follow keeps of itself while the machine is up, and
# every word anybody is told from it.
#
# `<runDir>/<user>/status` is JSON, written whole and moved into place:
#
#   run         the systemd invocation that wrote it, so a reader can tell one follow from the next
#   state       a stage of the home-arrival route ("verifying", "building", "activating"), or how the
#               follow ended: "done", "failed" or "retrying"
#   cause       why it failed, one of `causes`, or null
#   inSession   it activated a first home while a session of the account's was open
#   applied     it activated a home that was staged before it
#
# It holds CODES, never text: the words are the readers', from the tables here, so nothing the home's
# Nix prints or the source says can reach a notification or a login screen through it. It says
# nothing of a STAGED home either: the follow's state does (`<stateDir>/<user>/staged/key`), and a
# reader looks there.
#
# WHO READS IT: root and the account itself, by an ACL entry — the file is root's, so the account
# cannot write it. Other users learn no more than systemd already tells them of the unit.
#
# IT CANNOT LIE FOR LONG. A record belongs to the run that began it, and no other run changes it: one
# with something to say begins its own. A follow that is killed leaves its record unfinished, and
# systemd's ExecStopPost — which runs however the follow died — SETTLES it. One that waits to be tried
# again has no run left to settle it if somebody stops the unit, so for that a reader asks systemd.
# A machine that goes down takes the record along: it is under /run.
{ lib }:
let
  # Why a follow failed: each as the person reads it, after a colon or as a sentence. "older", "key"
  # and "mode" are the plan's (./follow-plan.nix), the last three the follow's own, and the rest the
  # route's (./follow.nix).
  causes = {
    fetch = "can't reach your source";
    inputs = "can't fetch what your home is built from";
    unsigned = "your publish has no signature this host trusts";
    tampered = "your published files are not the ones that were signed";
    older = "your publish is older than one this host has seen";
    key = "your publish is signed by another key than before";
    mode = "your publish has no home for this host";
    build = "your home could not be built";
    activate = "your home could not be activated";
    error = "something went wrong on this host";
    timeout = "it took too long and was stopped";
    interrupted = "it was stopped before it finished";
  };

  # A cause's name, as a script spells it: one the table carries, or an eval error.
  cause =
    name:
    assert lib.assertMsg (causes ? ${name}) "follow: no cause '${name}'";
    name;

  unfinished = [
    "verifying"
    "building"
    "activating"
  ];
  # How a follow ends, as its record says it.
  ends = [
    "done"
    "failed"
    "retrying"
  ];

  mkStatus =
    pkgs:
    {
      # Where the records are, one directory per account; and the follow's state.
      runDir,
      stateDir,
      # The unit whose failed fetch is tried again: `<unitPrefix>-<user>`.
      unitPrefix,
      systemctl ? "${pkgs.systemd}/bin/systemctl",
    }:
    let
      causesFile = pkgs.writeText "contract-follow-causes.json" (builtins.toJSON causes);
    in
    rec {
      # contract-follow-record <user> <event>: what just happened to the follow running now
      # (`$INVOCATION_ID`), into the record.
      #
      #   begin               a follow started
      #   stage <stage>       the route began a stage
      #   cause <cause>       why it is about to fail; the first one stands
      #   in-session          it activated a first home under an open session
      #   applied             it activated a home staged before it
      #   end <state>         how the run ended, one of `ends`
      #   settle              ExecStopPost: the run is over (`$SERVICE_RESULT`), whatever it wrote
      recorder = pkgs.writeShellApplication {
        name = "contract-follow-record";
        runtimeInputs = [
          pkgs.jq
          pkgs.coreutils
          pkgs.util-linux
          pkgs.acl
        ];
        text = ''
          user=$1
          event=$2
          arg=''${3:-}
          dir=${lib.escapeShellArg runDir}/$user
          mkdir -p "$dir"
          # Whose record it is and what becomes of it are one step: a run is settled while the next one
          # may already be beginning its own. Root's file, so nobody else can hold it.
          umask 077
          exec 7>${lib.escapeShellArg runDir}/."$user".status-lock
          flock 7
          old=$(jq -c . "$dir/status" 2>/dev/null || true)
          tmp=$(mktemp "$dir/.status.XXXXXX")
          trap 'rm -f "$tmp"' EXIT
          jq -nc --arg event "$event" --arg arg "$arg" --arg run "''${INVOCATION_ID:-}" \
            --arg result "''${SERVICE_RESULT:-}" --argjson old "''${old:-null}" \
            --slurpfile causes ${causesFile} --argjson unfinished ${lib.escapeShellArg (builtins.toJSON unfinished)} \
            --argjson ends ${lib.escapeShellArg (builtins.toJSON ends)} '
            def why($c): if $causes[0][$c] then .cause //= $c else error("no cause \($c)") end;
            def is_open: .state as $s | $unfinished | index($s) != null;
            if $event == "begin" then { $run, state: "verifying", cause: null, inSession: false, applied: false }
            elif $old == null or $old.run != $run then empty
            elif $event == "settle" then
              $old | if is_open then
                why(if $result == "timeout" then "timeout"
                    elif $result == "exit-code" then "error" else "interrupted" end)
                | .state = "failed"
              else empty end
            elif $event == "stage" then $old | .state = $arg
            elif $event == "cause" then $old | why($arg)
            elif $event == "in-session" then $old | .inSession = true
            elif $event == "applied" then $old | .applied = true
            elif $event == "end" then
              if $ends | index($arg) then $old | .state = $arg else error("no end \($arg)") end
            else error("no event \($event)") end' > "$tmp"
          [ -s "$tmp" ] || exit 0
          setfacl -m "u:$user:r" "$tmp" || echo "contract-follow-record: only root can read $user's status" >&2
          mv -f "$tmp" "$dir/status"
        '';
      };

      # contract-follow-status [--notify] <user>: what the record and the staged home come to, in
      # words: a line for each. With --notify, what a notification says instead, as three lines — a
      # key, a summary and a body. The key changes when there is something else to say; none means
      # nothing new, and "settled" is worth saying only to somebody who was told something before.
      # With --failure <run>, why that very run failed, or nothing if it is not the one recorded.
      # With --retrying, nothing at all: it succeeds when a failed fetch is waiting to be tried again.
      reader = pkgs.writeShellApplication {
        name = "contract-follow-status";
        runtimeInputs = [ pkgs.jq ];
        text = ''
          form=status
          run=
          case "''${1:-}" in
            --notify) form=notify; shift ;;
            --failure) form=failure; run=$2; shift 2 ;;
            --retrying) form=retrying; shift ;;
          esac
          user=$1
          dir=${lib.escapeShellArg runDir}/$user
          [ -d "$dir" ] || { echo "$user is not followed on this host" >&2; exit 1; }
          record=null
          if [ -e "$dir/status" ]; then
            [ -r "$dir/status" ] || { echo "only $user and root can read $user's status" >&2; exit 1; }
            record=$(jq -c . "$dir/status")
          fi
          # A record says "retrying" for as long as systemd has the next try in hand.
          if [ "$(jq -r .state <<<"$record")" = retrying ]; then
            case "$(${systemctl} show -P ActiveState "${unitPrefix}-$user.service" 2>/dev/null || true)" in
              inactive | failed) record=$(jq -c '.state = "failed"' <<<"$record") ;;
            esac
          fi
          if [ "$form" = retrying ]; then
            [ "$(jq -r .state <<<"$record")" = retrying ]
            exit
          fi
          staged=false
          if [ -e ${lib.escapeShellArg stateDir}/"$user"/staged/key ]; then staged=true; fi
          jq -nr --arg form "$form" --arg run "$run" --argjson record "$record" --argjson staged "$staged" \
            --slurpfile causes ${causesFile} --from-file ${./follow-status.jq}
        '';
      };

      # contract-follow-notify: tell the calling user's desktop what is happening to their home, in
      # one notification that is replaced in place, for as long as it runs. It sleeps until the
      # record changes (the kernel says so, inotify), and says nothing when there is nothing new. A
      # desktop with nobody listening for notifications — yet, or at all — is tried for half a
      # minute, and again at the next change.
      notifier = pkgs.writeShellApplication {
        name = "contract-follow-notify";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.inotify-tools
          pkgs.libnotify
          reader
        ];
        text = ''
          user=$(id -un)
          id=
          shown=
          tell() {
            local told
            mapfile -t told < <(contract-follow-status --notify "$user")
            case "''${told[0]:-}:$shown" in
              :* | settled: | settled:arrived | "$shown:$shown") return 0 ;;
            esac
            id=$(timeout 10 notify-send --app-name=contract --print-id ''${id:+--replace-id="$id"} \
              -- "''${told[1]}" "''${told[2]:-}") || { id=; return 1; }
            shown=''${told[0]}
          }
          # Watching before the first look, so no change falls between the two.
          exec 3< <(exec inotifywait -m -e moved_to --format changed ${lib.escapeShellArg runDir}/"$user" 2>&1)
          until [ "''${line:-}" = "Watches established." ]; do read -r line <&3; done
          while
            for _ in 1 2 3 4 5 6 7 8 9 10; do
              if tell; then break; fi
              sleep 3
            done
            read -r line <&3
          do :; done
        '';
      };
    };
in
{
  inherit
    causes
    cause
    ends
    mkStatus
    ;
}
