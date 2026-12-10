#!/usr/bin/env bash
# Open or update the release PR (branch `release` into `main`) on the forge. Run by knope.toml's
# prepare-release workflow, after it has force-pushed `release` (docs/adr/0024).
#
# knope's own CreatePullRequest step finds an existing PR by GitHub's `owner:branch` head filter,
# which Forgejo does not understand, so from the second push on it fails; this replaces it.
#
# Needs GITEA_TOKEN (the release-bot's token), sent as a header so it never appears in a URL or
# in argv: curl reads the header from stdin.
set -euo pipefail

: "${GITEA_TOKEN:?GITEA_TOKEN is not set}"
api="${GITHUB_SERVER_URL:-https://forge.palebluebytes.space}/api/v1/repos/${GITHUB_REPOSITORY:-inkpotmonkey/host-user-contract}"

title="chore: release $(nix eval --raw --file version.nix)"
body='Merging this cuts the release: the version, the fixtures, every committed published.json and the changelog move together, and the release job tags the merge (docs/adr/0024).

The changelog in the diff is what this release brings. Merge it with a merge commit.'

call() { # call METHOD PATH [JSON]
  local args=(-fsS -X "$1" -H @- -H 'accept: application/json')
  [ $# -ge 3 ] && args+=(-H 'content-type: application/json' --data "$3")
  printf 'authorization: token %s\n' "$GITEA_TOKEN" | curl "${args[@]}" "$api$2"
}

payload=$(jq -n --arg title "$title" --arg body "$body" '{title: $title, body: $body}')
existing=$(call GET '/pulls?state=open&limit=50' |
  jq -r '[.[] | select(.head.ref == "release" and .base.ref == "main")][0].number // empty')

if [ -n "$existing" ]; then
  call PATCH "/pulls/$existing" "$payload" >/dev/null
  echo "updated the release PR #$existing: $title"
else
  created=$(call POST /pulls "$(jq '. + {head: "release", base: "main"}' <<<"$payload")" | jq -r .number)
  echo "opened the release PR #$created: $title"
fi
