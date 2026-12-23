# THE FOLLOW PLAN — a follow's decision as a pure function of plain facts (ADR-0011, "What a follow
# promises"). The follow's script (./follow.nix) gathers the facts, asks the plan, and carries out
# the answer; the plan is contract code, so the conformance suite proves it with no machine, and
# the script executes it at runtime the way the greeter executes mode selection
# (./greeter/mode-select-eval.nix).
{ lib }:
let
  # The edge key: what was signed — the content hash of the published revision's tree — the bound
  # mode, and this host's TERMS. A follow activates only when it changes, so a commit nobody
  # signed, or another user's publish, activates nothing.
  #
  # The terms are what decides how a verified tree is built here, as SETTINGS: `builder` (the
  # host's `contract.homeBuilder`, or "default"), `programs` (the programs its program-scope policy
  # allows) and `posture` (the rendered eval posture of the tier). Never the store paths of the
  # tools that carry them out — the route's nix, jq or coreutils, or the policy's packages — so a
  # host that only moves its nixpkgs re-activates no home, and undoes no home its user activated.
  #
  # 0.2.0 hashed those store paths, and signed a digest rather than a content hash; a key it
  # recorded is never this spelling. So each home is BUILT once more on the first follow after the
  # upgrade — and activated only if what is built is not already the account's active home.
  keyOf =
    facts:
    "${facts.content} ${facts.mode} ${builtins.hashString "sha256" (builtins.toJSON facts.terms)}";

  # decide facts → { action; reason; cause; key; pin; }
  #
  #   action   "activate", "stage" (build and root it, activate it later), "staged" (already
  #            staged), "following" (already following), or "keep" (a failed follow).
  #   reason   for "keep", why — phrased as a predicate of the fetched revision, so the script says
  #            "<rev> <reason> — keeping the current home". Null otherwise.
  #   cause    for "keep", the same as one of the CAUSES a status names (./follow-status.nix): "older",
  #            "key" or "mode". Null otherwise.
  #   key      the edge key the script records once the account runs the home.
  #   pin      the key fingerprint the name is pinned to once this arrival succeeds, or null.
  #
  # Two facts say who signed: `signer`, the fingerprint of the key that did, and `governed`, what
  # chose the keys allowed to — "principal", keys the host pins for this name (a follow's always
  # are), or "any", keys a greeter seat trusts for any name. A name governed by "any" is pinned to
  # the first key that publishes it here (ADR-0031): `recorded.key`, which outlives the account.
  #
  # Two facts say whether the home is activated now (ADR-0011): `stage`, true for a follow asked at
  # a LOGIN, where a session is about to use the home, and `recorded.staged`, the edge key of the
  # home already staged for the name. A STAGED HOME is built and rooted, and activated later, at a
  # moment no session is using it. A caller that never stages — a greeter — passes neither.
  #
  # `firstHome` is the one exception: no home was ever activated for the account here (./follow.nix
  # `hasHome`). No session can be using a home that is not there, so a FIRST HOME is activated as
  # soon as it is built, whoever is logged in; every later one is staged. Absent, it is false.
  decide =
    facts:
    let
      key = keyOf facts;
      # A name the host pins is governed by its pin, and the record stays as it was. Any other name
      # keeps the key it was first published with, or takes this one.
      pin =
        if facts.recorded.key != null then
          facts.recorded.key
        else if facts.governed == "any" then
          facts.signer
        else
          null;
      answer = action: {
        inherit action key pin;
        reason = null;
        cause = null;
      };
      keep = cause: reason: answer "keep" // { inherit cause reason; };
    in
    # REPLAY first: a signature never expires, so an older publish verifies as well as the
    # newest. A follow never goes back past the publish the account already runs.
    if facts.serial < facts.recorded.serial then
      keep "older" "is publish ${toString facts.serial}, older than publish ${toString facts.recorded.serial} that ${facts.user} runs"
    # TAKEOVER next, before the edge: a key trusted for any name may publish a name once per host,
    # and a digest does not say who signed it, so the very content the name runs is refused too.
    else if facts.governed == "any" && pin != facts.signer then
      keep "key" "is signed by a different key than ${facts.user} was first published with here — ask this machine's operator"
    # Edge-triggered on what was signed, the mode and this host's terms — not on the commit: a home
    # the user activated themselves stands until they publish again or the host changes its terms.
    else if facts.recorded.activated == key then
      answer "following"
    # The pin chose the mode; the tree must still publish a home for it. `noHome` is the published
    # index's own answer (./published.nix `whyNoHome`, through `contract-index-publishes`), so the
    # version gate a host puts on its pinned index holds for a followed one.
    else if facts.noHome != null then
      keep "mode" facts.noHome
    # A login stages, unless there is no home yet, and the home already staged for the same key needs
    # no second build.
    else if (facts.stage or false) && !(facts.firstHome or false) then
      if (facts.recorded.staged or null) == key then answer "staged" else answer "stage"
    else
      answer "activate";

  # programScope { policy; manifest; } → a list of store paths, or null (ADR-0016).
  #
  #   policy     the host's own package for every program it allows: `{ <program> = <path>; }`.
  #   manifest   the built home's manifest, as `readManifest` parses it.
  #
  # Null when the host allows no set: no profile is applied, and the user's own stands. Otherwise
  # the host's packages for the programs the home declares AND the host allows, in the manifest's
  # order — the profile the script links.
  programScope =
    { policy, manifest }:
    if policy == { } then
      null
    else
      map (p: policy.${p}) (lib.filter (p: policy ? ${p}) manifest.packages);

  # How long a failed fetch is left alone before it is tried again at once, in seconds: between a
  # fetch's own attempts (./follow.nix), before a follow's first retry, and before a login at the
  # greeter tries once more (./greeter/bind.nix, ./greeter/first_home.py).
  fetchPause = 5;

  # WHEN A FAILED FETCH IS TRIED AGAIN (ADR-0011): the schedule of the boot and login follow, in
  # seconds, and the one place its bound comes from. systemd carries it out (`RestartSec`,
  # `RestartSteps`, `RestartMaxDelaySec`): the first wait is `firstSec`, which is at once, and
  # `steps` waits rise from it, each by the same factor, until every later one is `maxSec`: 5 s, 28 s,
  # 2 min 40 s, then 15 min. `awakeSec` is how long to go on; systemd's waits stand still while the
  # machine sleeps, so it counts time awake.
  retrySchedule = {
    firstSec = fetchPause;
    steps = 3;
    maxSec = 15 * 60;
    awakeSec = 24 * 60 * 60;
  };

  # retryLimit schedule → how many times a failed fetch is tried again before the follow gives up:
  # the rising waits, then as many of the longest one as fill `awakeSec`. The rising ones are a few
  # minutes between them, and the time each try takes is not counted.
  retryLimit = s: s.steps + s.awakeSec / s.maxSec;

  # mkPlanner pkgs: the plan, EXECUTED rather than re-spelled in shell — `contract-follow-plan`, an
  # evaluator in the style of the greeter's mode selection. Contract code over facts the follow
  # already gathered and a manifest the host built — no user Nix — so it runs unrestricted.
  #
  #   contract-follow-plan decide < facts.json        prints `decide`'s answer as JSON
  #   contract-follow-plan scope <policy> <manifest>  prints `programScope` as JSON, reading the
  #                                                   manifest through `readManifest`, so one on
  #                                                   another compatibility line is refused
  mkPlanner =
    pkgs:
    let
      exprFile = pkgs.writeText "contract-follow-plan.nix" ''
        let
          lib = import ${pkgs.path}/lib;
          kit = import ${import ./greeter/contract-source.nix { inherit pkgs; }}/kit.nix { inherit lib; };
          inherit (kit.internal) followPlan readManifest;
          env = builtins.getEnv;
        in
        if env "CONTRACT_PLAN" == "decide" then
          followPlan.decide (builtins.fromJSON (env "CONTRACT_FACTS"))
        else
          followPlan.programScope {
            # The policy names the host's own packages, so the file REFERS to them, and Nix will not
            # parse a string that carries store context. The paths are data to link, not to build.
            policy = builtins.fromJSON (
              builtins.unsafeDiscardStringContext (builtins.readFile (env "CONTRACT_POLICY"))
            );
            manifest = readManifest (env "CONTRACT_MANIFEST");
          }
      '';
      eval = "nix eval --impure --json --extra-experimental-features nix-command -f ${exprFile}";
    in
    pkgs.writeShellApplication {
      name = "contract-follow-plan";
      runtimeInputs = [
        pkgs.nix
        pkgs.coreutils
      ];
      text = ''
        usage() {
          echo "usage: contract-follow-plan decide < facts.json | contract-follow-plan scope <policy.json> <manifest>" >&2
          exit 2
        }
        case "''${1:-}" in
          decide)
            [ "$#" -eq 1 ] || usage
            CONTRACT_PLAN=decide CONTRACT_FACTS=$(cat) exec ${eval}
            ;;
          scope)
            [ "$#" -eq 3 ] || usage
            CONTRACT_PLAN=scope CONTRACT_POLICY=$(readlink -f "$2") CONTRACT_MANIFEST=$(readlink -f "$3") \
              exec ${eval}
            ;;
          *) usage ;;
        esac
      '';
    };
in
{
  inherit
    decide
    programScope
    fetchPause
    retrySchedule
    retryLimit
    mkPlanner
    ;
}
