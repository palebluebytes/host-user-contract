# A `flake.lock` for a source whose inputs are all store paths (`flake = false`), each locked by its
# NAR hash — computed when the lock is built, because the paths it locks are themselves built from
# the live contract version and so move with every release. Shared by the VMs whose source flake
# locks the home it publishes as an input: the default builder's real `nix build` then has nothing
# to build — a nested test VM cannot run a fresh sandboxed build — yet still evaluates the source's
# own flake under the pinned posture, with the lock's own scheme allowed.
#
# `inputs`: `{ <input name> = <store path>; }`.
{ pkgs }:
inputs:
pkgs.runCommand "flake.lock"
  {
    nativeBuildInputs = [
      pkgs.nix
      pkgs.jq
    ];
  }
  ''
    export HOME=$TMPDIR
    nodes='{}'
    ${pkgs.lib.concatStrings (
      pkgs.lib.mapAttrsToList (name: path: ''
        nodes=$(jq --arg n ${name} --arg p ${path} --arg h "$(nix-hash --type sha256 --sri ${path})" \
          '.[$n] = {flake: false, locked: {type: "path", path: $p, narHash: $h}, original: {type: "path", path: $p}}' <<<"$nodes")
      '') inputs
    )}
    jq '{nodes: (. + {root: {inputs: (keys | map({key: ., value: .}) | from_entries)}}), root: "root", version: 7}' \
      <<<"$nodes" > $out
  ''
