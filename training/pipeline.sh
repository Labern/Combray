#!/bin/zsh
# The whole training run in one go: export → prepare → train → A/B on held-out letters.
# Started by the trainer page; MODEL is set there (2B or 8B).
set -euo pipefail
cd "$(dirname "$0")"
MODEL=${MODEL:-mlx-community/Qwen3-VL-2B-Instruct-bf16}
ADAPTER=$HOME/combray-adapters/$(basename $MODEL)
echo "== 1/4 export your Combray letters"; python3 export_dataset.py --out ~/combray-dataset
echo "== 2/4 prepare training set";      python3 prepare.py --export ~/combray-dataset --out ~/combray-train
echo "== 3/4 train $MODEL";              MODEL=$MODEL OUT=$ADAPTER ./train.sh
echo "== 4/4 A/B on held-out letters"
for n in $(python3 -c "import json,pathlib;[print(json.loads(l)['number']) for l in open(pathlib.Path.home()/'combray-train/heldout.jsonl')]"); do
  python3 ab.py --letter $n --model $MODEL
  python3 ab.py --letter $n --model $MODEL --adapter $ADAPTER/adapters.safetensors
done
echo "== finished — results are on the page"
