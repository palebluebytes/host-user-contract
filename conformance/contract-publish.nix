# Conformance domain: CONTRACT-PUBLISH PUBLISHES EXACTLY THE CHANGED USERS (ADR-0011). One run
# brings every user's published revision up to date with main: it publishes each **changed user**
# — one whose homes or rendered index differ from those at their published revision — leaves the
# rest where they were, and catches up after any gap, so a second run publishes nothing.
#
# The seam is the program, run as a publisher runs it: in its own clone of a users repo, against a
# remote that humans push to. What it did is read off the remote's main as a follower reads it —
# `contract-verify` — and off its exit status and its one line per user.
#
# The users repo is a real flake with three members whose homes are plain derivations, so the
# evaluation, the posture and the IFD check are all real, in a build: a home's derivation reads its
# member's own file and a shared one, and reads a derivation's output (IFD) when its member has an
# `ifd` file. The third, cy, names a file by a path into the whole source (`"${./.}/…"`, as a home
# using `self` does), so their home's derivation carries the whole tree: any file that changes
# changes it — and a publish, which changes only publish files, must not.
{
  pkgs,
  mkSourceTools,
  published,
}:
let
  inherit (pkgs) lib;
  tools = mkSourceTools pkgs;
  inherit (pkgs.stdenv.hostPlatform) system;
  # The index the producer renders for a member running in the floor mode, its modes left to the
  # member's own `modes.json` so an index can change while no home does.
  index = published.renderPublished {
    ${system} = {
      modes = [ "cli" ];
      contractPackages.cli = null;
    };
  };
  flake = pkgs.writeText "flake.nix" ''
    {
      outputs = _:
        let
          system = "${system}";
          members = [ "ada" "bo" "cy" ];
          index = builtins.fromJSON ${builtins.toJSON (builtins.toJSON index)};
          ifd = u: builtins.pathExists (./users + "/''${u}/ifd");
          home = u: derivation {
            name = "home-''${u}";
            inherit system;
            builder = "/bin/sh";
            own = builtins.readFile (./users + "/''${u}/home.txt");
            shared = builtins.readFile ./shared/module.txt;
            whole = if u == "cy" then "''${./.}/users/''${u}/home.txt" else "";
            needs = if ifd u then import (derivation { name = "ifd"; inherit system; builder = "/bin/sh"; }) else "";
          };
          each = f: builtins.listToAttrs (map (u: { name = u; value = f u; }) members);
        in
        {
          published = each (u: index // {
            systems.''${system} = index.systems.''${system} // {
              modes = builtins.fromJSON (builtins.readFile (./users + "/''${u}/modes.json"));
            };
          });
          contractUsers.''${system} = each (u: { contractPackages.cli = home u; });
        };
    }
  '';
  lock = pkgs.writeText "flake.lock" (
    builtins.toJSON {
      nodes.root = { };
      root = "root";
      version = 7;
    }
  );
in
{
  assertions = [ ];
  drvs.contract-publish =
    pkgs.runCommand "contract-publish"
      {
        nativeBuildInputs = [
          pkgs.git
          pkgs.openssh
          pkgs.jq
          tools.verify
        ];
      }
      ''
        export HOME=$PWD NIX_STATE_DIR=$PWD/nix/var NIX_STORE_DIR=/nix/store \
          GIT_AUTHOR_NAME=p GIT_AUTHOR_EMAIL=p@example.invalid \
          GIT_COMMITTER_NAME=p GIT_COMMITTER_EMAIL=p@example.invalid
        fail() { echo "FAIL: $*" >&2; exit 1; }
        ssh-keygen -q -t ed25519 -N "" -C publisher -f key
        for u in ada bo cy; do printf '%s %s\n' "$u" "$(cat key.pub)"; done > signers

        # The remote humans push to, a human's clone, and the publisher's own clone.
        git init -q --bare -b main remote.git
        git init -q -b main dev
        for u in ada bo cy; do
          mkdir -p dev/users/$u
          echo "{\"username\":\"$u\"}" > dev/users/$u/identity.json
          echo "$u's home" > dev/users/$u/home.txt
          echo '["cli"]' > dev/users/$u/modes.json
        done
        mkdir dev/shared && echo shared > dev/shared/module.txt
        echo "a users repo" > dev/README
        cp ${flake} dev/flake.nix && cp ${lock} dev/flake.lock
        push() { # <message>: what a human does
          git -C dev add -A && git -C dev commit -q -m "$1" && git -C dev push -q origin HEAD:main
        }
        git -C dev remote add origin "$PWD/remote.git"
        push "two members"
        git clone -q remote.git pub
        sync() { git -C dev pull -q --rebase origin main; }

        # One run of the publisher: its status, its one line per user and what it said. Run with a
        # PATH that holds nothing, as a publisher's service or CI may: every tool it calls must be
        # its own, not one this build happens to provide.
        run() {
          status=0
          (cd pub && PATH=/var/empty ${lib.getExe tools.publish} ../key) >out 2>err || status=$?
          cat err >&2
        }
        said() { # <user> <published|unchanged|failed>
          grep -qx "$1 $2" out || fail "expected '$1 $2'; contract-publish said: $(cat out)"
        }
        # The revision a user's published revision names on the remote's main, verified.
        published_rev() {
          rm -rf main && git clone -q remote.git main
          read -r _ rev _ _ _ <<<"$(contract-verify main "$1" signers)" || fail "$1 has no published revision"
          echo "$rev"
        }
        main_head() { git --git-dir=remote.git rev-parse main; }
        # A run straight after a publish publishes nothing: the publish commit changed only
        # publish files, and those never make a changed user — not even cy, whose home reads them.
        settled() {
          local head
          head=$(main_head)
          run
          [ "$status" = 0 ] || fail "a run straight after a publish exited $status"
          said ada unchanged && said bo unchanged && said cy unchanged
          [ "$(main_head)" = "$head" ] || fail "a run straight after a publish moved main"
        }

        echo "# the first run publishes every member"
        run
        [ "$status" = 0 ] || fail "the first run exited $status"
        said ada published && said bo published && said cy published
        ada=$(published_rev ada) && bo=$(published_rev bo)

        echo "# a second run with no new commits publishes nothing"
        head=$(main_head)
        run
        [ "$status" = 0 ] || fail "a run with nothing to do exited $status"
        said ada unchanged && said bo unchanged && said cy unchanged
        [ "$(main_head)" = "$head" ] || fail "a run with nothing to do moved main"

        echo "# a change to one member's own module publishes only that member"
        sync && echo "ada's new home" > dev/users/ada/home.txt && push "ada changes"
        run
        [ "$status" = 0 ] || fail "exited $status"
        said ada published && said bo unchanged && said cy published
        [ "$(published_rev ada)" != "$ada" ] || fail "ada's published revision did not move"
        [ "$(published_rev bo)" = "$bo" ] || fail "bo was published for ada's change"
        ada=$(published_rev ada)
        settled

        echo "# a shared-module change that alters both homes publishes both"
        sync && echo "shared, changed" > dev/shared/module.txt && push "shared changes"
        run
        [ "$status" = 0 ] || fail "exited $status"
        said ada published && said bo published && said cy published
        [ "$(published_rev ada)" != "$ada" ] && [ "$(published_rev bo)" != "$bo" ] ||
          fail "a shared change did not publish both"
        ada=$(published_rev ada) && bo=$(published_rev bo)
        settled

        echo "# a change touching neither home publishes nobody but the member whose home reads the whole tree"
        sync && echo "more words" >> dev/README && push "docs"
        run
        [ "$status" = 0 ] || fail "exited $status"
        said ada unchanged && said bo unchanged && said cy published
        [ "$(published_rev ada)" = "$ada" ] && [ "$(published_rev bo)" = "$bo" ] ||
          fail "a change touching no home of theirs published ada or bo"
        settled

        echo "# a change to one member's index alone publishes that member, and commits the index"
        sync && echo '["cli","gui"]' > dev/users/bo/modes.json && push "bo's modes"
        run
        [ "$status" = 0 ] || fail "exited $status"
        said ada unchanged && said bo published && said cy published
        [ "$(published_rev ada)" = "$ada" ] || fail "ada was published for bo's index"
        [ "$(jq -c '.systems[].modes' main/users/bo/published.json)" = '["cli","gui"]' ] ||
          fail "main's index for bo is not the one rendered: $(cat main/users/bo/published.json)"
        bo=$(published_rev bo)
        settled

        echo "# a member whose home needs IFD is refused by name, and the other member still publishes"
        sync && echo "shared, again" > dev/shared/module.txt && touch dev/users/bo/ifd && push "bo needs IFD"
        run
        [ "$status" = 1 ] || fail "a run with a failed member exited $status"
        said ada published && said bo failed && said cy published
        grep -q "bo FAILED" err || fail "the failure does not name bo"
        grep -q "'allow-import-from-derivation' is disabled" err || fail "the refusal is not Nix's IFD refusal"
        [ "$(published_rev ada)" != "$ada" ] || fail "ada was not published beside the failure"
        [ "$(published_rev bo)" = "$bo" ] || fail "bo left their published revision"
        ada=$(published_rev ada)

        echo "# a failed member stays failed until fixed, and fails nobody else"
        run
        [ "$status" = 1 ] || fail "exited $status"
        said ada unchanged && said bo failed && said cy unchanged
        sync && rm dev/users/bo/ifd && push "bo drops IFD"
        run
        [ "$status" = 0 ] || fail "exited $status"
        said ada unchanged && said bo published && said cy published
        settled

        echo "# a published revision that is not in main's history is a change, even when its tree is main's"
        # A commit with main's very tree and no parent, which the publisher's clone has seen, named
        # as ada's published revision on main.
        sync
        orphan=$(git -C dev commit-tree -m orphan "$(git -C dev rev-parse 'HEAD^{tree}')")
        git -C dev push -q origin "$orphan:refs/heads/orphan" && git -C pub fetch -q origin orphan
        read -r _ content < dev/users/ada/contract.revision
        echo "$orphan $content" > dev/users/ada/contract.revision && push "ada names an orphan"
        run
        [ "$status" = 0 ] || fail "exited $status"
        said ada published
        grep -q "ada changed since their published revision: their published revision $orphan is not in main's history" err ||
          fail "an orphan published revision was not judged a change"
        settled

        echo "# an unreachable remote publishes nothing, and says so by its status"
        sync && echo "offline" > dev/users/ada/home.txt && push "ada changes offline"
        mv remote.git remote.gone
        run
        [ "$status" = 3 ] || fail "an unreachable remote exited $status"
        mv remote.gone remote.git

        echo "# a push that loses a race publishes nothing; the next run, from the new head, does"
        # Somebody pushes to main while the publisher runs: the remote takes their commit just
        # before it would take the publisher's.
        racer=$(git -C dev commit-tree -p "$(main_head)" -m racer "$(git -C dev rev-parse 'HEAD^{tree}')")
        git -C dev push -q origin "$racer:refs/heads/racer"
        cat > remote.git/hooks/pre-receive <<EOF
        #!/bin/sh
        rm "\$0"
        unset GIT_QUARANTINE_PATH && git update-ref refs/heads/main $racer
        EOF
        chmod +x remote.git/hooks/pre-receive
        run
        [ "$status" = 4 ] || fail "a lost race exited $status"
        [ "$(main_head)" = "$racer" ] || fail "the racer's commit is not main"
        run
        [ "$status" = 0 ] || fail "the run after a lost race exited $status"
        said ada published && said bo unchanged && said cy published
        settled

        echo "contract-publish OK"; touch $out
      '';
}
