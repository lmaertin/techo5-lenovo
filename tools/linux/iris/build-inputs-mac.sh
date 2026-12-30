#!/bin/bash
# build-inputs-mac.sh — build echod and the AirPlay + SSH binaries for the Iris on macOS, into inputs/iris/.
#
# The same as build-inputs.sh on Linux, with Docker in place of a chroot: both run build-echod.sh, and
# build-inputs-alpine.sh in Alpine armv7. Docker Desktop brings the ARM emulation (Apple Silicon has no
# 32-bit ARM either).
#
# Requirements: Docker (Docker Desktop or colima), running; git
#
#   build-inputs-mac.sh [-i <inputs>]
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
INPUTS=$REPO/inputs
IMAGE=iris-build-inputs
PLATFORM=linux/arm/v7

while [ $# -gt 0 ]; do
    case "$1" in
    -i) INPUTS=$2; shift 2;;
    *) echo "build-inputs-mac: unknown argument $1" >&2; exit 1;;
    esac
done

say() { echo "build-inputs-mac: $*"; }

command -v docker >/dev/null || { echo "build-inputs-mac: needs Docker (Docker Desktop or colima)" >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "build-inputs-mac: Docker is not running" >&2; exit 1; }

mkdir -p "$INPUTS/iris"
INPUTS=$(cd "$INPUTS" && pwd)
TREE=$(bash "$REPO/tools/techo5-tree.sh")

bash "$HERE/build-echod.sh" -i "$INPUTS"

say "building Docker image (alpine armv7, cached after first run)..."
docker build --platform "$PLATFORM" -t "$IMAGE" \
    --build-arg PACKAGES="$(sh "$HERE/build-inputs-alpine.sh" packages)" - << 'DOCKERFILE'
FROM alpine:3.20
ARG PACKAGES
RUN apk add --no-cache $PACKAGES
DOCKERFILE

say "building the AirPlay + SSH binaries (several minutes)..."
# --init, so Ctrl-C reaches the build.
docker run --rm --init --platform "$PLATFORM" \
    -v "$HERE/build-inputs-alpine.sh:/recipe.sh:ro" \
    -v "$TREE/tools/linux:/patches:ro" \
    -v "$INPUTS/iris:/out" \
    "$IMAGE" /bin/sh /recipe.sh build /patches /out

say "done — outputs in $INPUTS/iris/, run install-iris.sh to deploy"
