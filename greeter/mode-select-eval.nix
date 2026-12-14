# contract-select-mode (ADR-0020): the runtime evaluator that makes `selectModeOver` the ONE owner
# of mode selection, on both paths — the greeter EXECUTES the kernel rather than re-spelling it in
# jq, which is the duplication that had already drifted.
#
# CONTRACT-OWNED code over ALREADY-AUTHENTICATED data, run AFTER the eval-free auth gate. What
# reaches it is the member's PUBLISHED INDEX (`users/<u>/published.json`, ADR-0011) — the same file
# a declarative bind reads, read by the same `readPublished`, so its version gate is the bind's.
# No user Nix runs to select a mode: the first user Nix a login evaluates is the home build.
#
# THE SHELL THAT CALLS THIS KNOWS NO MODE NAME. The seat's RUN SET cannot come from the contract —
# the contract does not know whether this box has a display — so it is a fact about this machine
# (`contract.modes`), frozen to a store file at build time and read from there, the same way
# `provision` reads the grant and the seat groups.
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
  # The evaluation, frozen to a store file. Only the kernels it names are forced, so the rest of the
  # kit stays a lazy thunk at login.
  #
  # The bind's own checks run FIRST, over the index's three mode lists for this system — what the
  # user runs in, what it excluded here, and what it publishes here — so the greeter refuses exactly
  # where `bindContractUser` refuses: a mode both sides want with no home here, whether the user
  # excluded it (ADR-0029) or the home matrix took it away. Selection alone would quietly fall back
  # to the floor and log a stranger into a terminal home on a graphical seat.
  exprFile = pkgs.writeText "contract-select-mode.nix" ''
    let
      lib = import ${nixpkgsPath}/lib;
      kit = import ${src}/kit.nix { inherit lib; };
      inherit (kit.internal) diag;
      subject = builtins.getEnv "CONTRACT_SUBJECT";
      runs = builtins.fromJSON (builtins.readFile ${runsFile});
      index = kit.internal.published.readPublished (builtins.getEnv "CONTRACT_PUBLISHED");
      entry =
        index.systems.''${"${system}"} or (diag.stop {
          who = "greeter";
          problem = "''${subject}'s published index says nothing about ${system}";
          fix = "Does the users repo's home matrix build for ${system}?";
        });
    in
    assert diag.mustAll
      (kit.internal.bindModeUnguarded {
        who = "greeter";
        username = subject;
        system = "${system}";
        affordances = { };
        inherit runs;
        userModes = entry.modes;
        published = entry.homes;
        excluded = entry.excludedModes or [ ];
      }).checks;
    kit.internal.selectModeOver {
      who = "greeter";
      inherit subject runs;
      published = entry.homes;
      floor = kit.floorMode;
    }
  '';
in
pkgs.writeShellApplication {
  name = "contract-select-mode";
  runtimeInputs = [
    pkgs.nix
    pkgs.coreutils
    pkgs.gnused
  ];
  text = ''
    subject=''${1:-}
    published=''${2:-}
    if [ -z "$subject" ] || [ -z "$published" ]; then
      echo "usage: contract-select-mode <username> <published.json>" >&2
      exit 1
    fi
    [ -r "$published" ] || {
      echo "contract-select-mode: cannot read the published index '$published'" >&2
      exit 1
    }

    # Evaluate the contract's own selection kernel and print the chosen mode. A refusal (no mode in
    # common, or two incomparable rich modes) throws the contract's own named diagnostic and exits
    # non-zero — the same message a declarative bind would print, because it is the same throw.
    # Nix's whole account of it goes to stderr; the diagnostic alone is printed on stdout instead
    # of a mode, for the caller to say in its own words (as `contract-resolve-published` does).
    export CONTRACT_SUBJECT="$subject"
    export CONTRACT_PUBLISHED="$published"
    err=$(mktemp)
    trap 'rm -f "$err"' EXIT
    if nix eval --impure --raw --extra-experimental-features nix-command -f ${exprFile} 2>"$err"; then
      cat "$err" >&2
      exit 0
    fi
    cat "$err" >&2
    diagnostic=$(sed -n 's/^[[:space:]]*error:[[:space:]]*\(..*\)$/\1/p' "$err" | tail -n 1)
    echo "''${diagnostic:-the mode selection failed}"
    exit 1
  '';
}
