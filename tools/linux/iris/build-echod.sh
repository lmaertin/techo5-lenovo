#!/bin/bash
# build-echod.sh — build echod, TECHO5's program, for the Iris, into inputs/iris/echod, and fetch the wake
# word models it listens with into inputs/iris/models (fetch-models.py).
#
# It is built from the techo5 release TECHO5_VERSION names, or from the checkout in TECHO5_TREE. That has to have
# the Iris's board support: without it, the tag iris gives the Echo Dot's program, without a word.
#
# build-inputs.sh and build-inputs-mac.sh run this. Requirements: git; python3; go, or else Docker.
#
#   build-echod.sh [-i <inputs>]
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
INPUTS=$REPO/inputs
GO_IMAGE=golang:1.27-alpine

while [ $# -gt 0 ]; do
    case "$1" in
    -i) INPUTS=$2; shift 2;;
    *) echo "build-echod: unknown argument $1" >&2; exit 1;;
    esac
done
say() { echo "build-echod: $*"; }
die() { echo "build-echod: $*" >&2; exit 1; }

command -v python3 >/dev/null || die "needs python3"
command -v go >/dev/null || docker info >/dev/null 2>&1 || die "needs go, or Docker running"

mkdir -p "$INPUTS/iris"
INPUTS=$(cd "$INPUTS" && pwd)
TREE=$(bash "$REPO/tools/techo5-tree.sh")
# Between two releases, v1.6.92_33-gc779dab7: Home Assistant can rank it, unlike git's own v1.6.92-33-gc779dab7.
VERSION=$(git -C "$TREE" describe --tags --always --match 'v*' 2>/dev/null | sed 's/-/_/')
VERSION=${VERSION:-dev}
COMMIT=$(git -C "$TREE" rev-parse --short HEAD 2>/dev/null || echo unknown)
[ -e "$TREE/echod/internal/layout/board_iris.go" ] ||
    die "techo5 $VERSION does not have the Iris yet. Name a checkout that has it in TECHO5_TREE: docs/install-iris.md"

python3 "$HERE/fetch-models.py" --tree "$TREE" --out "$INPUTS/iris/models"

B=$REPO/build/iris-echod
rm -rf "$B/src"
mkdir -p "$B/src" "$B/cache" "$B/mod"
cp -R "$TREE/echod" "$B/src/echod"

PKG=github.com/HuskerMinion/techo5/echod/internal/layout
ARGS=(build -trimpath -buildvcs=false -tags dot,iris
    -ldflags "-s -w -X $PKG.Version=$VERSION -X $PKG.GitCommit=$COMMIT" -o ../echod.out ./cmd/echod)
if command -v go >/dev/null; then
    say "building with $(go version | cut -d' ' -f3)..."
    (cd "$B/src/echod" && CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go "${ARGS[@]}")
else
    say "building with Docker ($GO_IMAGE)..."
    docker run --rm -u "$(id -u):$(id -g)" -v "$B:/b" -w /b/src/echod \
        -e HOME=/tmp -e GOCACHE=/b/cache -e GOMODCACHE=/b/mod -e GOFLAGS=-modcacherw \
        -e CGO_ENABLED=0 -e GOOS=linux -e GOARCH=arm -e GOARM=7 "$GO_IMAGE" go "${ARGS[@]}"
fi

# The Dot's program would start on the clock too, and drive none of it.
grep -a -q 'Lenovo Smart Clock Essential (iris)' "$B/src/echod.out" || die "what was built is not the Iris's"
install -m 755 "$B/src/echod.out" "$INPUTS/iris/echod"
# For the installer, which checks every file against it.
sums() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
(cd "$INPUTS/iris" && sums echod models/* > SHA256SUMS.echod)
say "done — $INPUTS/iris/echod"
