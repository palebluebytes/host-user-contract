#!/usr/bin/env bash
# Build every flake check for one system, in all three targets, one check at a time, and report
# each. The body of a CI lane (.forgejo/workflows/checks.yml); copied in shape from palimpsest's
# ci/run-checks.sh (its ADR-0054).
#
#   ci/run-checks.sh <system>          e.g. aarch64-linux, x86_64-linux
#
# The three targets are "all of it" (AGENTS.md → Verifying a change): the contract and the two
# reference fleets, which carry their own checks because they need home-manager and the contract
# does not input it. A target that has no checks for <system> is reported and skipped:
# examples/fleet's hosts are x86_64 only.
#
# Environment:
#   ONLY   if set, run only checks whose `<target>#<name>` contains it
#
# One check at a time, not `nix flake check`: most checks are NixOS VM tests, and a runner host
# running them all at once runs out of memory. Each check's own dependencies still build in
# parallel. A failed check does not stop the rest, so one run reports every failure; the job fails
# if any check failed or any target did not evaluate.
set -euo pipefail

system="${1:?usage: ci/run-checks.sh <system>}"
targets=(. ./examples/users ./examples/fleet)

selected=()
broken=()
for t in "${targets[@]}"; do
  # A missing checks.<system> is an empty list; an evaluation error is a failure, and its
  # message stays in the job log on stderr.
  if ! names=$(nix eval --json "$t#checks" --apply "c: builtins.attrNames (c.\"$system\" or {})" | jq -r '.[]'); then
    broken+=("$t (does not evaluate)")
    continue
  fi
  [ -n "$names" ] || echo "no checks for ${system} in ${t}"
  for c in $names; do
    if [ -n "${ONLY:-}" ] && [[ "$t#$c" != *"$ONLY"* ]]; then continue; fi
    selected+=("$t#checks.${system}.${c}")
  done
done

if [ "${#selected[@]}" -eq 0 ] && [ "${#broken[@]}" -eq 0 ]; then
  echo "no check selected${ONLY:+ (ONLY=\"$ONLY\")}" >&2
  exit 1
fi
echo "will run ${#selected[@]} checks for ${system}"

passed=()
failed=()
for attr in "${selected[@]}"; do
  start=$SECONDS
  echo "::group::${attr}"
  if nix build --no-link -L "$attr"; then
    passed+=("$attr")
    echo "::endgroup::"
    echo "PASS ${attr} ($((SECONDS - start))s)"
  else
    failed+=("$attr")
    echo "::endgroup::"
    echo "FAIL ${attr} ($((SECONDS - start))s)"
  fi
done

failed+=("${broken[@]}")
echo
echo "${system}: ${#passed[@]} passed, ${#failed[@]} failed"
for c in "${failed[@]}"; do echo "  failed: ${c}"; done
[ "${#failed[@]}" -eq 0 ]
