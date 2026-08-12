#!/bin/sh
# The studio card has ONE master. This copies it in; never edit the copy.
set -e
MASTER="$HOME/Desktop/★★★★★/brand/studio-card.html"
HERE="$(dirname "$0")/../Sources/Combray/Resources/studio-card.html"
if [ ! -f "$MASTER" ]; then echo "no master at $MASTER" >&2; exit 1; fi
cp "$MASTER" "$HERE"
echo "studio card synced from the master"
