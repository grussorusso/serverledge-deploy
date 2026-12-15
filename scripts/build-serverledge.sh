#!/usr/bin/env bash
# Build Serverledge at a pinned ref on the controller and print a JSON description of the build.
#
#   scripts/build-serverledge.sh REPO REF [CACHE_DIR]
#
# REPO is a local path or a git URL; REF a commit, tag or branch (resolved to a commit, which is what gets
# recorded). Binaries are static (CGO_ENABLED=0, so they run on any Linux distribution) and cached in
# CACHE_DIR/<commit>/ (default ~/.cache/serverledge-deploy/serverledge). The build is checked: the binary's
# embedded vcs.revision must be the commit and vcs.modified false.
set -euo pipefail

repo=${1:?usage: build-serverledge.sh REPO REF [CACHE_DIR]}
ref=${2:?usage: build-serverledge.sh REPO REF [CACHE_DIR]}
cache=${3:-${XDG_CACHE_HOME:-$HOME/.cache}/serverledge-deploy/serverledge}
repo=${repo/#\~/$HOME}

command -v go >/dev/null || { echo "go not found on the controller" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
src=$tmp/src
if [ -d "$repo" ]; then
    git clone -q --shared --no-checkout "$repo" "$src"
else
    git clone -q --filter=blob:none --no-checkout "$repo" "$src"
fi
commit=$(git -C "$src" rev-parse --verify "$ref^{commit}" 2>/dev/null) ||
    commit=$(git -C "$src" rev-parse --verify "origin/$ref^{commit}") ||
    { echo "cannot resolve $ref in $repo" >&2; exit 1; }

dest=$cache/$commit
built=false
if [ ! -f "$dest/build.json" ]; then
    git -C "$src" checkout -q --detach "$commit"
    mkdir -p "$dest"
    for cmd in serverledge:cmd/serverledge serverledge-cli:cmd/cli serverledge-lb:cmd/lb; do
        (cd "$src" && CGO_ENABLED=0 go build -trimpath -o "$dest/${cmd%%:*}.tmp" "./${cmd#*:}")
    done
    for b in serverledge serverledge-cli serverledge-lb; do
        info=$(go version -m "$dest/$b.tmp")
        grep -q "vcs.revision=$commit" <<<"$info" || { echo "$b: wrong vcs.revision" >&2; exit 1; }
        grep -q "vcs.modified=false" <<<"$info" || { echo "$b: built from a modified tree" >&2; exit 1; }
        mv "$dest/$b.tmp" "$dest/$b"
    done
    info=$(go version -m "$dest/serverledge")
    go_version=$(sed -n '1s/^[^ ]* //p' <<<"$info")
    vcs_time=$(sed -n 's/.*vcs.time=//p' <<<"$info")
    sums=$(cd "$dest" && sha256sum serverledge serverledge-cli serverledge-lb)
    sha() { awk -v b="$1" '$2 == b {print $1}' <<<"$sums"; }
    cat >"$dest/build.json.tmp" <<EOF
{
 "commit": "$commit",
 "commit_time": "$vcs_time",
 "go": "$go_version",
 "cgo": false,
 "sha256": {
  "serverledge": "$(sha serverledge)",
  "serverledge-cli": "$(sha serverledge-cli)",
  "serverledge-lb": "$(sha serverledge-lb)"
 }
}
EOF
    mv "$dest/build.json.tmp" "$dest/build.json"
    built=true
fi

# One line of JSON for Ansible: the build description plus where it is and whether it was just built.
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d.update(ref=sys.argv[2], dir=sys.argv[3], built=sys.argv[4]=="true"); print(json.dumps(d))' \
    "$dest/build.json" "$ref" "$dest" "$built"
