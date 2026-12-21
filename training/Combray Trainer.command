#!/bin/zsh
# Double-click to open the Combray Trainer. First launch sets everything up.
cd "$(dirname "$0")/.."
git diff --quiet || git stash -q   # set aside local edits so the update always applies
git pull -q origin claude/project-thread-6sovd1 || echo "(couldn't update — using the local copy)"
[ -d .venv ] || python3 -m venv .venv
source .venv/bin/activate
pip install -q --upgrade mlx-vlm ocrmac datasets pillow pillow-heif requests
cd training
(sleep 1.5; open http://127.0.0.1:8765) &
exec python3 server.py
