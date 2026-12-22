#!/bin/zsh
# Train on many letters from public handwriting sets, then compare with the real Combray app.
# Started by the trainer page's "Train on many letters" button; MODEL = 2B or 8B.
set -euo pipefail
cd "$(dirname "$0")"
MODEL=${MODEL:-mlx-community/Qwen3-VL-2B-Instruct-bf16}
ADAPTER=$HOME/combray-adapters/public-$(basename $MODEL)
echo "== 1/5 download public handwriting pages (GNHK CC BY 4.0 + Belle Greene letters CC0)"
python3 fetch_pages.py --out ~/combray-train/public
echo "== 2/5 build the training set"
python3 public_set.py
echo "== 3/5 the Combray app reads the test pages (its own transcription, your Claude sign-in)"
(cd .. && swift build -c release --product Combray 2>&1 | tail -3)
../.build/release/Combray --transcribe-batch ~/combray-train/public-heldout
echo "== 4/5 train $MODEL"
MODEL=$MODEL DATA=$HOME/combray-train/public-set OUT=$ADAPTER ./train.sh
echo "== 5/5 compare on held-out pages: Combray app vs trained vs base, against the human transcription"
python3 eval_public.py $MODEL $ADAPTER/adapters.safetensors
echo "== finished — results are on the page"
