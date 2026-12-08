# THE FOLLOW PLAN — a follow's decision as a pure function of plain facts (ADR-0011, "What a follow
# promises"). The follow's script (./follow.nix) gathers the facts, asks the plan, and carries out
# the answer; the plan is contract code, so the conformance suite proves it with no machine, and
# the script executes it at runtime the way the greeter executes mode selection
# (./greeter/mode-select-eval.nix).
{ lib }:
let
  # The edge key: what was signed, the bound mode, and this host's terms. A follow activates only
  # when it changes. Spelled as 0.2.0 wrote it to `activated`, so a machine already following keeps
  # following across the upgrade instead of activating every home once more.
  keyOf = facts: "${facts.signed} ${facts.mode} ${facts.hostTerms}";

  # decide facts → { action; reason; key; }
  #
  #   action   "activate", "following" (already following), or "keep" (a failed follow).
  #   reason   for "keep", why — phrased as a predicate of the fetched revision, so the script says
  #            "<rev> <reason> — keeping the current home". Null otherwise.
  #   key      the edge key the script records once it has activated.
  decide =
    facts:
    let
      key = keyOf facts;
      answer = action: reason: { inherit action reason key; };
    in
    # REPLAY first: a signature never expires, so an older signed tree verifies as well as the
    # newest. A follow never goes back past the publish the account already runs.
    if facts.serial < facts.recorded.serial then
      answer "keep" "is publish ${toString facts.serial}, older than publish ${toString facts.recorded.serial} that ${facts.user} runs"
    # Edge-triggered on what was signed, the mode and this host's terms — not on the commit: a home
    # the user activated themselves stands until they publish again or the host changes its terms.
    else if facts.recorded.activated == key then
      answer "following" null
    # The pin chose the mode; the tree must still publish a home for it. `noHome` is the published
    # index's own answer (./published.nix `whyNoHome`, through `contract-index-publishes`), so the
    # version gate a host puts on its pinned index holds for a followed one.
    else if facts.noHome != null then
      answer "keep" facts.noHome
    else
      answer "activate" null;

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
  inherit decide programScope mkPlanner;
}
