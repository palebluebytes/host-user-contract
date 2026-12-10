# Conformance domain: A PUBLISH POINTS AT A REVISION (ADR-0011, ADR-0019). `contract-sign` signs a
# user's published revision — a commit, the head by default — and writes what names it beside
# the user's index; `contract-verify` checks that against the keys a host trusts and,
# handed the tree a follower fetched at that revision, that the tree is the one that was signed.
#
# The seam is the two programs, run as a producer and a follower run them, in a build with no
# store to fetch from: the producer's repo is a real git repository, and the follower's tree is
# that revision exported from it, as a fetch of the revision hands it over.
{
  pkgs,
  mkSourceTools,
  published,
}:
let
  tools = mkSourceTools pkgs;
  # An index on this contract's line that publishes no home, so the IFD check has nothing to do.
  emptyIndex = pkgs.writeText "published.json" (builtins.toJSON (published.renderPublished { }));
in
{
  assertions = [ ];
  drvs.published-revision =
    pkgs.runCommand "contract-published-revision"
      {
        nativeBuildInputs = [
          pkgs.git
          pkgs.openssh
          pkgs.gnutar
          tools.sign
          tools.verify
        ];
      }
      ''
        export HOME=$PWD GIT_AUTHOR_NAME=p GIT_AUTHOR_EMAIL=p@example.invalid \
          GIT_COMMITTER_NAME=p GIT_COMMITTER_EMAIL=p@example.invalid
        fail() { echo "FAIL: $*" >&2; exit 1; }
        ssh-keygen -q -t ed25519 -N "" -C ada -f ada-key
        ssh-keygen -q -t ed25519 -N "" -C bo -f bo-key
        printf '* %s\n' "$(cat ada-key.pub)" > any-signers
        { printf 'ada %s\n' "$(cat ada-key.pub)"; printf 'bo %s\n' "$(cat bo-key.pub)"; } > signers
        fp() { ssh-keygen -lf "$1.pub" | cut -d' ' -f2; }

        # A users repo with two members, committed.
        git init -q -b main repo
        for u in ada bo; do
          mkdir -p repo/users/$u
          cp ${emptyIndex} repo/users/$u/published.json
          echo "{\"username\":\"$u\"}" > repo/users/$u/identity.json
        done
        echo '{ outputs = _: { }; }' > repo/flake.nix
        echo '{}' > repo/flake.lock
        printf '#!/bin/sh\n' > repo/tool && chmod +x repo/tool
        ln -s users/ada/identity.json repo/link
        echo result > repo/.gitignore
        git -C repo add -A && git -C repo commit -q -m tree
        first=$(git -C repo rev-parse HEAD)

        # The tree a follower fetches at a revision: that commit's files, and nothing else.
        fetched() { # <rev> <dir>
          rm -rf "$2" && mkdir "$2" && git -C repo archive "$1" | tar -x -C "$2"
        }

        echo "# signing from a git WORKTREE, with untracked and ignored files about, signs the head"
        git -C repo worktree add -q ../wt
        echo stray > wt/untracked
        echo built > wt/result
        (cd wt && contract-sign --unchecked ada ../ada-key) || fail "contract-sign refused a worktree"
        fetched "$first" first
        answer=$(contract-verify wt ada signers first) || fail "the head ada signed does not verify"
        read -r serial rev content key governed <<<"$answer"
        [ "$rev" = "$first" ] || fail "signed $rev, not the head $first"
        [ "$serial" = "$(cat wt/users/ada/contract.serial)" ] || fail "answered serial $serial"
        [ "$key $governed" = "$(fp ada-key) principal" ] || fail "answered '$answer'"
        [ -n "$content" ] || fail "answered no content hash"

        echo "# the published revision is named beside the index, and lands on main as a commit of its own"
        git -C wt add -A users/ada && git -C wt commit -q -m "publish ada"
        git -C repo merge -q --ff-only wt
        contract-verify repo ada signers first >/dev/null || fail "the published revision does not verify on main"

        echo "# a commit on main nobody signed leaves the published revision where it was"
        echo later > repo/later && git -C repo add later && git -C repo commit -q -m unsigned
        contract-verify repo ada signers first >/dev/null || fail "an unsigned commit broke ada's publish"

        echo "# one member publishing leaves the other's publish alone"
        (cd repo && contract-sign --unchecked bo ../bo-key) || fail "bo could not publish"
        git -C repo add -A && git -C repo commit -q -m "publish bo"
        contract-verify repo ada signers first >/dev/null || fail "bo's publish broke ada's"
        read -r _ borev _ _ _ <<<"$(contract-verify repo bo signers)" || fail "bo's publish does not verify"
        [ "$borev" != "$first" ] || fail "bo signed ada's revision rather than the head"

        echo "# an explicit revision is signed as given"
        (cd repo && contract-sign --unchecked ada ../ada-key "$first")
        read -r _ rev _ _ _ <<<"$(contract-verify repo ada signers)"
        [ "$rev" = "$first" ] || fail "signed $rev, not the revision given"

        echo "# no signature for a user is its own answer"
        status=0; contract-verify repo cleo signers first 2>err || status=$?
        [ "$status" = 1 ] || fail "an unpublished user answered $status"
        status=0; contract-verify repo bo any-signers 2>err || status=$?
        [ "$status" = 1 ] || fail "a key nobody trusts for bo answered $status"

        echo "# a published revision renamed by hand is no signature: the revision is in what was signed"
        cp repo/users/ada/contract.revision saved
        sed -i "s/^$first/$borev/" repo/users/ada/contract.revision
        status=0; contract-verify repo ada signers first 2>err || status=$?
        [ "$status" = 1 ] || fail "a published revision renamed by hand answered $status"
        cp saved repo/users/ada/contract.revision

        echo "# signed, but the fetched tree differs from what was signed: its own answer"
        fetched "$first" tampered
        echo tampered >> tampered/users/ada/identity.json
        status=0; contract-verify repo ada signers tampered 2>err || status=$?
        [ "$status" = 3 ] || fail "a tree that differs from what was signed answered $status"
        grep -q "not the tree ada signed" err || fail "the refusal says: $(cat err)"

        echo "# one member's signature does not carry over to another"
        cp repo/users/ada/contract.{serial,revision,sig} repo/users/bo/
        printf 'bo %s\n' "$(cat ada-key.pub)" > ada-as-bo
        status=0; contract-verify repo bo ada-as-bo first 2>err || status=$?
        [ "$status" = 1 ] || fail "ada's publish, copied under bo, answered $status"

        echo "published revision OK"; touch $out
      '';
}
