# contract-select-mode (ADR-0020): the runtime evaluator that makes `selectModeOver` the ONE owner
# of mode selection, on both paths — the greeter EXECUTES the kernel rather than re-spelling it in
# jq, which is the duplication that had already drifted.
#
# CONTRACT-OWNED code over ALREADY-AUTHENTICATED data, run AFTER the eval-free auth gate, so it
# evaluates no USER Nix. The user's flake IS evaluated at this step, but by the bind orchestrator,
# one call earlier and under the Tier-1 restricted-eval posture (ADR-0019); what reaches this tool
# is plain JSON: a list of mode names, or the binding index's three mode lists.
#
# THE SHELL THAT CALLS THIS KNOWS NO MODE NAME. The fallback is `kit.floorMode`, read from the
# contract source. The seat's RUN SET cannot come from there — the contract does not know whether
# this box has a display — so it is a fact about this machine (`contract.modes`), frozen to a store
# file at build time and read from there, the same way `provision` reads the grant and the seat
# groups.
{
  pkgs,
  # The seat's run set, frozen to store JSON by greeter.nix. A build-time fact, in the seat's own
  # closure — `cat` it and you know what this machine will offer a stranger.
  runsFile,
  # The seat's own system, for the bind checks' messages. A build-time fact like `runsFile`.
  system,
  # The contract source, pinned to the store; the filter lives in ./contract-source.nix.
  src ? import ./contract-source.nix { inherit pkgs; },
  # A nixpkgs `lib` source for the runtime eval — the nixpkgs the seat already builds with.
  nixpkgsPath ? pkgs.path,
}:
let
  # The evaluation, frozen to a store file. Only `kit.internal.selectModeOver` and `kit.floorMode`
  # are forced, so the rest of the kit stays a lazy thunk at login.
  #
  # TWO SHAPES of published data, and the richer one runs the BIND's own checks first. From the
  # binding index the orchestrator passes `{ modes; excluded; published; }` — what the user runs
  # in, what it excluded on this system, and what was actually built here. With all three the
  # greeter can refuse exactly where `bindContractUser` refuses: a mode both sides want with no home
  # here, whether the user excluded it (ADR-0029) or the home matrix took it away. Selection alone
  # would quietly fall back to the floor and log a stranger into a terminal home on a graphical
  # seat. From the homes-only fallback probe it gets a bare list, which says what was built and
  # nothing about why, so only selection runs.
  #
  # AN ABSENT PUBLISHED SET IS THE FLOOR, and that answer is given HERE rather than by the caller:
  # every host runs the floor by construction, so it is the one mode that is always a truthful
  # answer, and putting the fallback beside the selection keeps the shell free of mode names.
  exprFile = pkgs.writeText "contract-select-mode.nix" ''
    let
      lib = import ${nixpkgsPath}/lib;
      kit = import ${src}/kit.nix { inherit lib; };
      publishedFile = builtins.getEnv "CONTRACT_PUBLISHED";
      subject = builtins.getEnv "CONTRACT_SUBJECT";
      runs = builtins.fromJSON (builtins.readFile ${runsFile});
      data = builtins.fromJSON (builtins.readFile publishedFile);
      fromIndex = builtins.isAttrs data;
      published = if fromIndex then data.published else data;
      bindChecks =
        if fromIndex then
          (kit.internal.bindModeUnguarded {
            who = "greeter";
            username = subject;
            system = "${system}";
            affordances = { };
            inherit runs published;
            userModes = data.modes;
            excluded = data.excluded;
          }).checks
        else
          [ ];
    in
    if publishedFile == "" then
      kit.floorMode
    else
      assert kit.internal.diag.mustAll bindChecks;
      kit.internal.selectModeOver {
        who = "greeter";
        inherit subject runs published;
        floor = kit.floorMode;
      }
  '';
in
pkgs.writeShellApplication {
  name = "contract-select-mode";
  runtimeInputs = [ pkgs.nix ];
  text = ''
    subject=''${1:-}
    published=''${2:-}
    [ -n "$subject" ] || {
      echo "usage: contract-select-mode <username> [published-modes.json]" >&2
      exit 1
    }
    if [ -n "$published" ] && [ ! -r "$published" ]; then
      echo "contract-select-mode: cannot read published modes '$published'" >&2
      exit 1
    fi

    # Evaluate the contract's own selection kernel and print the chosen mode. A refusal (no mode in
    # common, or two incomparable rich modes) throws the contract's own named diagnostic and exits
    # non-zero — the same message a declarative bind would print, because it is the same throw.
    export CONTRACT_SUBJECT="$subject"
    export CONTRACT_PUBLISHED="$published"
    exec nix eval --impure --raw --extra-experimental-features nix-command -f ${exprFile}
  '';
}
