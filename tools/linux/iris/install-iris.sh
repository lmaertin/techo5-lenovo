#!/bin/bash
# install-iris.sh — install TECHO5 on a Lenovo Smart Clock Essential with Alexa (iris), over USB.
#
#   ./install-iris.sh                                       asks for a name
#   ./install-iris.sh --name "Bedroom" --wifi "MyNetwork"   asks for the passphrase
#
# The same as tools/install-iris.py, which does the work and lists the other options with --help. Before this:
# the clock unlocked with iris-unlock, and ./build-inputs.sh (on macOS ./build-inputs-mac.sh).
#
#   --binary PATH      its --echod: an echod of your own
#   --wifi-pass PASS   the passphrase, instead of being asked. It stays in the shell's history
set -euo pipefail

PY="$(cd "$(dirname "$0")/../.." && pwd)/install-iris.py"
ARGS=()
PASS=
while [ $# -gt 0 ]; do
    case "$1" in
        --binary|--wifi-pass)
            [ $# -gt 1 ] || { echo "install-iris: $1 needs a value" >&2; exit 1; }
            if [ "$1" = --binary ]; then ARGS+=(--echod "$2"); else PASS=$2; fi
            shift 2
            ;;
        *) ARGS+=("$1"); shift ;;
    esac
done
if [ -n "$PASS" ]; then
    exec python3 "$PY" ${ARGS[@]+"${ARGS[@]}"} --wifi-passphrase-file /dev/fd/3 3<<<"$PASS"
fi
exec python3 "$PY" ${ARGS[@]+"${ARGS[@]}"}
