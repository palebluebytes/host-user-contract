# PUBLISHED REPOS, made in a build — for the greeter VMs, whose walk-ups type a source's URL. A
# publish points at a revision (ADR-0011), so a fixture source is a git repository published as a
# users repo publishes: the change committed, the producer's own `contract-sign` signing that
# revision, and what it writes to name that revision committed on top. A seat fetches it as a forge
# serves it, a bare repository, from the store: `git+file:///nix/store/…`, which a walk-up may type
# because anyone could read it.
#
# `nativeBuildInputs` and `functions` go into a `runCommand`:
#
#   repo_commit <dir> <message>          commit everything in the work tree `dir` (init it first)
#   repo_publish <dir> <user> <key>      publish `user`: commit, sign that revision, commit what
#                                        names it. `--unchecked`: a build has no store to evaluate
#                                        the published homes in, and the fixtures' homes are plain
#                                        store paths with nothing that could need IFD.
#   repo_sign_by_hand <dir> <user> <key> what a hand-rolled signer could produce: the head
#                                        published, signed, with none of `contract-sign`'s checks —
#                                        the signed payload and content hash from their owner
#                                        (../published.nix), so it is a good signature.
#   repo_serve <dir> <bare>              the repository as a forge serves it.
{
  pkgs,
  mkSourceTools,
  published,
}:
{
  nativeBuildInputs = [
    pkgs.git
    pkgs.openssh
    pkgs.coreutils
    pkgs.findutils
    (mkSourceTools pkgs).sign
  ];
  functions = ''
    export HOME=$TMPDIR GIT_AUTHOR_NAME=publisher GIT_AUTHOR_EMAIL=publisher@example.invalid \
      GIT_COMMITTER_NAME=publisher GIT_COMMITTER_EMAIL=publisher@example.invalid
    content_hash() { ${published.contentHashScript} }
    materialize() { ${published.materializeScript} }
    payload() { ${published.payloadScript} }
    repo_commit() {
      [ -d "$1/.git" ] || git init -q -b main "$1"
      git -C "$1" add -A && git -C "$1" commit -q --allow-empty -m "$2"
    }
    repo_publish() {
      repo_commit "$1" "change"
      (cd "$1" && contract-sign --unchecked "$2" "$3")
      repo_commit "$1" "publish $2"
    }
    repo_sign_by_hand() {
      repo_commit "$1" "change"
      rev=$(git -C "$1" rev-parse HEAD)
      tree=$(mktemp -d)
      (cd "$1" && materialize "$rev" "$tree")
      content=$(cd "$tree" && content_hash)
      serial=$(date +%s)
      payload "$2" "$serial" "$rev" "$content" | ssh-keygen -Y sign -q -f "$3" -n contract > "$1/${published.signatureOf "$2"}"
      echo "$serial" > "$1/${published.serialOf "$2"}"
      echo "$rev $content" > "$1/${published.revisionOf "$2"}"
      repo_commit "$1" "publish $2 by hand"
    }
    repo_serve() {
      git clone -q --bare "$1" "$2"
    }
  '';
}
