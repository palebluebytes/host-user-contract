# Conformance domain: a FOLLOW'S DECISION, as the pure plan its script carries out (./follow-plan.nix,
# ADR-0011 "What a follow promises"). Whether a follow activates, which reason it gives for keeping
# the home, and which programs land in the program-scope profile are functions of plain facts — so
# they are proven here, with no machine, and the follow VM keeps only what needs one.
#
# Two seams: the plan itself (eval-time claims over literal facts), and the shipped planner the
# follow's script calls (`contract-follow-plan`, run in a build) — so the program a follow asks is
# proven, not only the function behind it.
{
  pkgs,
  followPlan,
  published,
  contractVersion,
}:
let
  inherit (followPlan) decide programScope;

  # A literal index on this contract's line that runs cli but publishes no home for it.
  noCliHome = {
    version = contractVersion;
    systems."x86_64-linux" = {
      modes = [ "cli" ];
      modeParams = { };
      excludedModes = [ ];
      homes = [ ];
    };
  };

  # The facts of a follow that has never run: a verified tree, the bound mode, this host's terms,
  # nothing recorded, and an index that publishes the mode.
  fresh = {
    user = "testuser";
    mode = "cli";
    signed = "d1";
    serial = 20;
    hostTerms = "h1";
    # The key that signed it, and what governs the name: a key the host pins for this principal,
    # as a follow's always is.
    signer = "SHA256:a";
    governed = "principal";
    recorded = {
      serial = 0;
      activated = null;
      key = null;
    };
    noHome = null;
  };
  # A greeter's walk-up: a name no host pin governs, published by a key the seat trusts for any name.
  walkUp = fresh // {
    user = "dana";
    governed = "any";
  };
  # What the route records after it carries out the plan's answer for `facts`.
  after = facts: {
    inherit (facts) serial;
    activated = (decide facts).key;
    key = (decide facts).pin;
  };
  # The same follow again, once `ran` has activated: only what a test names has changed since.
  again = ran: changes: ran // { recorded = after ran; } // changes;

  planner = "${followPlan.mkPlanner pkgs}/bin/contract-follow-plan";
  json = name: value: pkgs.writeText name (builtins.toJSON value);
  manifestOn =
    version:
    json "contract-manifest.json" {
      inherit version;
      username = "testuser";
      mode = "cli";
      packages = [
        "vim"
        "htop"
      ];
    };
  hostPolicy = json "policy.json" { vim = "/nix/store/host-vim"; };
  plannerProof =
    pkgs.runCommand "contract-follow-planner"
      {
        nativeBuildInputs = [
          pkgs.nix
          pkgs.jq
        ];
      }
      ''
        export HOME=$PWD NIX_STATE_DIR=$PWD/nix/var NIX_STORE_DIR=/nix/store

        echo "# a follow that has never run: activate, under the key it will record"
        got=$(${planner} decide < ${json "fresh.json" fresh})
        [ "$(jq -r '.action + "|" + .key' <<<"$got")" = "activate|d1 cli h1" ] || { echo "$got" >&2; exit 1; }

        echo "# an older publish: keep, saying why"
        got=$(${planner} decide < ${
          json "older.json" (
            again fresh {
              signed = "d0";
              serial = 15;
            }
          )
        })
        [ "$(jq -r '.action + "|" + .reason' <<<"$got")" = "keep|is publish 15, older than publish 20 that testuser runs" ] ||
          { echo "$got" >&2; exit 1; }

        echo "# a login's follow: stage, under the key it will record"
        got=$(${planner} decide < ${json "stage.json" (fresh // { stage = true; })})
        [ "$(jq -r .action <<<"$got")" = stage ] || { echo "$got" >&2; exit 1; }

        echo "# program scope over a built home's manifest: the host's packages for both"
        got=$(${planner} scope ${hostPolicy} ${manifestOn contractVersion})
        [ "$got" = '["/nix/store/host-vim"]' ] || { echo "$got" >&2; exit 1; }

        echo "# a manifest on another compatibility line: refused, not read"
        if ${planner} scope ${hostPolicy} ${manifestOn "999.0.0"} 2>err; then
          echo "FAIL: a manifest of an incompatible version was read" >&2; exit 1
        fi
        grep -qF '"999.0.0"' err || { cat err >&2; exit 1; }

        echo "follow planner OK"; touch $out
      '';
in
{
  assertions = [
    {
      name = "follow plan: a follow that has never run activates";
      ok = (decide fresh).action == "activate";
    }
    {
      name = "follow plan: the same signed content and mode again is already following";
      ok = (decide (again fresh { })).action == "following";
    }
    {
      # REPLAY: a source rolled back to an older publish. Its signature is as good as ever,
      # and it differs from what runs — but its serial gives it away.
      name = "follow plan: an older publish serial is kept, never gone back to, saying both serials";
      ok =
        decide (
          again fresh {
            signed = "d0";
            serial = 15;
          }
        ) == {
          action = "keep";
          reason = "is publish 15, older than publish 20 that testuser runs";
          key = "d0 cli h1";
          pin = null;
        };
    }
    {
      # Nothing new signed, but this host now builds differently — another builder, posture or
      # program-scope policy: the home is rebuilt under the new terms.
      name = "follow plan: changed host terms activate the same signed content again";
      ok = (decide (again fresh { hostTerms = "h2"; })).action == "activate";
    }
    {
      name = "follow plan: a changed bound mode activates the same signed content again";
      ok = (decide (again fresh { mode = "gui"; })).action == "activate";
    }
    {
      # The reader's answer (./published.nix `whyNoHome`) is the fact; the plan keeps the home and
      # says it, after the tree with the bound mode removed from its homes was signed.
      name = "follow plan: a newer publish that no longer publishes the mode is kept, saying why";
      ok =
        decide (
          again fresh {
            signed = "d2";
            serial = 30;
            noHome = published.whyNoHome noCliHome "x86_64-linux" "cli";
          }
        ) == {
          action = "keep";
          reason = "publishes no cli home for x86_64-linux";
          key = "d2 cli h1";
          pin = null;
        };
    }
    {
      # The fact is checked only for a follow that would activate: the tree already running was
      # checked when it activated, and the same signed content is the same index.
      name = "follow plan: unchanged signed content is already following before the index is asked";
      ok =
        (decide (again fresh { noHome = "publishes no cli home for x86_64-linux"; })).action == "following";
    }
    # ── A login stages the home (ADR-0011): built and rooted, activated when no session uses it ─────
    {
      name = "follow plan: a login's follow stages a new publish rather than activating it";
      ok =
        decide (fresh // { stage = true; }) == {
          action = "stage";
          reason = null;
          inherit (decide fresh) key;
          pin = null;
        };
    }
    {
      name = "follow plan: a login's follow of the home already staged is already staged";
      ok =
        (decide (
          fresh
          // {
            stage = true;
            recorded = fresh.recorded // {
              staged = (decide fresh).key;
            };
          }
        )).action == "staged";
    }
    {
      # contract-follow, run by the user: the staged home is the one asked for, so it activates now.
      name = "follow plan: a follow that activates now activates the home already staged";
      ok =
        (decide (
          fresh
          // {
            recorded = fresh.recorded // {
              staged = (decide fresh).key;
            };
          }
        )).action == "activate";
    }
    {
      # The account runs this publish: whatever was staged before it is stale, and is not activated.
      name = "follow plan: the home the account runs is already following, whatever is staged";
      ok =
        (decide (
          again fresh {
            stage = true;
          }
          // {
            recorded = (after fresh) // {
              staged = (decide (fresh // { signed = "d0"; })).key;
            };
          }
        )).action == "following";
    }
    {
      name = "follow plan: an older publish is kept at login too, never staged";
      ok =
        (decide (
          again fresh {
            stage = true;
            signed = "d0";
            serial = 15;
          }
        )).action == "keep";
    }
    # ── A seat remembers its walk-ups (ADR-0031): the same plan, with the first-use key pin ─────────
    {
      # A host pin governs the name: the route records no key of its own for it.
      name = "follow plan: a name a host pin governs records no key";
      ok = (decide fresh).pin == null;
    }
    {
      name = "follow plan: a walk-up's first login pins the key that signed it";
      ok =
        decide walkUp == {
          action = "activate";
          reason = null;
          key = "d1 cli h1";
          pin = "SHA256:a";
        };
    }
    {
      name = "follow plan: a returning walk-up signed by the pinned key keeps its pin";
      ok =
        decide (
          again walkUp {
            signed = "d2";
            serial = 30;
          }
        ) == {
          action = "activate";
          reason = null;
          key = "d2 cli h1";
          pin = "SHA256:a";
        };
    }
    {
      # TAKEOVER: another key trusted for any name signs for a name already pinned — refused even
      # for the very content the name runs, since a digest does not say who signed it.
      name = "follow plan: another key for a pinned walk-up name is kept out, saying why";
      ok =
        map (changes: decide (again walkUp ({ signer = "SHA256:b"; } // changes))) [
          { }
          {
            signed = "d2";
            serial = 30;
          }
        ] == map
          (signed: {
            action = "keep";
            reason = "is signed by a different key than dana was first published with here — ask this machine's operator";
            key = "${signed} cli h1";
            pin = "SHA256:a";
          })
          [
            "d1"
            "d2"
          ];
    }
    {
      # REPLAY comes first, whoever signed it.
      name = "follow plan: an older walk-up publish is refused as a replay before the key is asked";
      ok =
        (decide (
          again walkUp {
            signer = "SHA256:b";
            signed = "d0";
            serial = 15;
          }
        )).reason == "is publish 15, older than publish 20 that dana runs";
    }
    {
      # The host pins the name now: its pin governs, and the seat's record stays as it was.
      name = "follow plan: a host pin governs a name the seat had pinned, and keeps the record";
      ok =
        decide (
          again walkUp {
            governed = "principal";
            signer = "SHA256:b";
            signed = "d2";
            serial = 30;
          }
        ) == {
          action = "activate";
          reason = null;
          key = "d2 cli h1";
          pin = "SHA256:a";
        };
    }
    {
      # A name only a host pin governed until now pins the key trusted for any name that publishes
      # it next.
      name = "follow plan: a name a host pin no longer governs pins the next key that publishes it";
      ok =
        (decide (
          again fresh {
            governed = "any";
            signer = "SHA256:b";
          }
        )).pin == "SHA256:b";
    }
    {
      # ADR-0016: the profile holds the HOST's own package for each program the home declares and
      # the host allows — nothing the home declares alone, nothing the host allows alone.
      name = "follow plan: program scope is the host's packages for what the policy and the manifest both name";
      ok =
        programScope {
          policy = {
            git = "/nix/store/host-git";
            vim = "/nix/store/host-vim";
          };
          manifest.packages = [
            "vim"
            "htop"
          ];
        } == [ "/nix/store/host-vim" ];
    }
    {
      # A host that allows no set leaves the user's profile alone, rather than emptying it.
      name = "follow plan: a host with no program-scope policy applies no profile";
      ok =
        programScope {
          policy = { };
          manifest.packages = [ "vim" ];
        } == null;
    }
  ];

  drvs = {
    followPlanner = plannerProof;
  };
}
