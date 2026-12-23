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
  # The home-arrival route (../follow.nix), for the half of a host's terms it fixes when it is built.
  mkHomeArrival,
}:
let
  inherit (followPlan)
    decide
    programScope
    retryLimit
    retrySchedule
    ;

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
    content = "d1";
    serial = 20;
    # This host's terms, as SETTINGS: its builder, the programs its program-scope policy allows,
    # and the posture of the tier — never the store paths of the tools that carry them out.
    terms = {
      builder = "default";
      programs = [ "vim" ];
      posture = "allow-import-from-derivation = false";
    };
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
  # The same follow again, under this host's terms changed as `changes` says.
  againUnder = changes: again fresh { terms = fresh.terms // changes; };
  # The key a follow that has never run records for `content`, under the bound mode and these terms.
  keyOf = content: (decide (fresh // { inherit content; })).key;

  # The half of a host's terms the route fixes when it is BUILT from a host's config: its builder
  # and its program-scope policy. `bump` is the same host on another nixpkgs — every tool the route
  # runs and every package the policy names is another store path.
  arrivalOn =
    pkgs: config:
    mkHomeArrival pkgs (
      {
        homeBuilder = null;
        allowedPrograms = [ "hello" ];
        logName = "contract-follow";
        stateDir = "/var/lib/contract-follow";
      }
      // config
    );
  rebuilt =
    drv:
    drv.overrideAttrs (o: {
      postInstall = (o.postInstall or "") + "\n# another nixpkgs\n";
    });
  bump = pkgs.extend (
    _: prev: {
      nix = rebuilt prev.nix;
      jq = rebuilt prev.jq;
      coreutils = rebuilt prev.coreutils;
      hello = rebuilt prev.hello;
    }
  );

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
        [ "$(jq -r '.action + "|" + .key' <<<"$got")" = "activate|${keyOf "d1"}" ] || { echo "$got" >&2; exit 1; }

        echo "# an older publish: keep, saying why"
        got=$(${planner} decide < ${
          json "older.json" (
            again fresh {
              content = "d0";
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
            content = "d0";
            serial = 15;
          }
        ) == {
          action = "keep";
          reason = "is publish 15, older than publish 20 that testuser runs";
          cause = "older";
          key = keyOf "d0";
          pin = null;
        };
    }
    {
      # Nothing new signed, but this host now builds differently — another builder, posture or
      # program-scope policy: the home is rebuilt under the new terms.
      name = "follow plan: another builder, policy or posture activates the same signed content again";
      ok =
        map (changes: (decide (againUnder changes)).action) [
          { builder = "/nix/store/host-builder"; }
          {
            programs = [
              "vim"
              "git"
            ];
          }
          { posture = "allow-import-from-derivation = true"; }
        ] == [
          "activate"
          "activate"
          "activate"
        ];
    }
    {
      # The same terms, spelled out afresh rather than carried over, are the same edge.
      name = "follow plan: the same builder, policy and posture again is already following";
      ok =
        (decide (againUnder {
          builder = "default";
          programs = [ "vim" ];
          posture = "allow-import-from-derivation = false";
        })).action == "following";
    }
    {
      # 0.2.0 keyed the edge on a hash of the store paths of the host's tools. A key spelled that
      # way is not this one, so a home followed under 0.2.0 is built once more after the upgrade —
      # and activated only if what is built is not the home the account already runs.
      name = "follow plan: a home last activated under the 0.2.0 key spelling is built once more";
      ok =
        (decide (
          fresh
          // {
            recorded = after fresh // {
              activated = "d1 cli 6f3c9e0d5b7a41c2e8f0a9b3d4c5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f7";
            };
          }
        )).action == "activate";
    }
    # ── A host's terms are its settings, not its store paths ─────────────────────────────────────
    {
      # The route's own tools and the policy's packages all move with a nixpkgs bump; the terms a
      # followed home is keyed on do not, so the bump re-activates no home.
      name = "follow terms: the same host on another nixpkgs has the same terms";
      ok =
        (arrivalOn bump { }).terms == (arrivalOn pkgs { }).terms
        # …and the bump did move the route and the policy's package, so the claim is not vacuous.
        && (arrivalOn bump { }).outPath != (arrivalOn pkgs { }).outPath
        && bump.hello.outPath != pkgs.hello.outPath;
    }
    {
      name = "follow terms: another builder or another program-scope policy is other terms";
      ok =
        let
          base = (arrivalOn pkgs { }).terms;
        in
        (arrivalOn pkgs { homeBuilder = pkgs.writeShellScript "host-builder" "exit 1"; }).terms != base
        &&
          (arrivalOn pkgs {
            allowedPrograms = [
              "hello"
              "jq"
            ];
          }).terms != base;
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
            content = "d2";
            serial = 30;
            noHome = published.whyNoHome noCliHome "x86_64-linux" "cli";
          }
        ) == {
          action = "keep";
          reason = "publishes no cli home for x86_64-linux";
          cause = "mode";
          key = keyOf "d2";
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
          cause = null;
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
              staged = (decide (fresh // { content = "d0"; })).key;
            };
          }
        )).action == "following";
    }
    # ── A FIRST HOME waits for nobody (ADR-0011): the account has no home a session could be using ───
    {
      name = "follow plan: a login's follow activates a first home at once";
      ok =
        decide (
          fresh
          // {
            stage = true;
            firstHome = true;
          }
        ) == {
          action = "activate";
          reason = null;
          cause = null;
          inherit (decide fresh) key;
          pin = null;
        };
    }
    {
      # Staged by a follow that ran before the account lost, or never got, its home.
      name = "follow plan: a first home that is staged already is activated, not left staged";
      ok =
        (decide (
          fresh
          // {
            stage = true;
            firstHome = true;
            recorded = fresh.recorded // {
              staged = (decide fresh).key;
            };
          }
        )).action == "activate";
    }
    {
      name = "follow plan: a login's follow never activates a later home";
      ok =
        (decide (
          again fresh {
            content = "d2";
            serial = 30;
            stage = true;
            firstHome = false;
          }
        )).action == "stage";
    }
    {
      name = "follow plan: a first home is refused for the reasons any home is";
      ok =
        (decide (
          fresh
          // {
            stage = true;
            firstHome = true;
            noHome = "publishes no cli home for x86_64-linux";
          }
        )).action == "keep";
    }
    {
      name = "follow plan: an older publish is kept at login too, never staged";
      ok =
        (decide (
          again fresh {
            stage = true;
            content = "d0";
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
          cause = null;
          key = keyOf "d1";
          pin = "SHA256:a";
        };
    }
    {
      name = "follow plan: a returning walk-up signed by the pinned key keeps its pin";
      ok =
        decide (
          again walkUp {
            content = "d2";
            serial = 30;
          }
        ) == {
          action = "activate";
          reason = null;
          cause = null;
          key = keyOf "d2";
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
            content = "d2";
            serial = 30;
          }
        ] == map
          (content: {
            action = "keep";
            reason = "is signed by a different key than dana was first published with here — ask this machine's operator";
            cause = "key";
            key = keyOf content;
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
            content = "d0";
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
            content = "d2";
            serial = 30;
          }
        ) == {
          action = "activate";
          reason = null;
          cause = null;
          key = keyOf "d2";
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
    # ── A failed fetch is tried again (ADR-0011), on a schedule that is bounded once ────────────────
    {
      # The three rising waits, then every fifteen minutes: 96 of those are a day.
      name = "follow retry: the shipped schedule gives up after about a day awake";
      ok = retryLimit retrySchedule == 99;
    }
    {
      name = "follow retry: the bound follows the schedule it is derived from";
      ok =
        retryLimit {
          firstSec = 1;
          steps = 2;
          maxSec = 600;
          awakeSec = 3600;
        } == 8;
    }
  ];

  drvs = {
    followPlanner = plannerProof;
  };
}
