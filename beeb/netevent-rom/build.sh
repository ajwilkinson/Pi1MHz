#!/bin/sh
# Assemble netevent.rom next to this script.  Requires beebasm on PATH, or set
# BEEBASM.
set -eu

beebasm=${BEEBASM:-beebasm}
cd "$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
"$beebasm" -i netevent.asm
size=$(wc -c < netevent.rom)
if [ "$size" -ne 16384 ]; then
    echo "netevent.rom is $size bytes, expected 16384" >&2
    exit 1
fi
