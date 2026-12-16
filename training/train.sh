#!/bin/zsh
# LoRA fine-tune Qwen3-VL on your Combray pages. Runs entirely on this Mac (MLX).
#   ./training/train.sh                 # 2B (default)
#   MODEL=mlx-community/Qwen3-VL-8B-Instruct-bf16 ./training/train.sh
set -euo pipefail
MODEL=${MODEL:-mlx-community/Qwen3-VL-2B-Instruct-bf16}
DATA=${DATA:-$HOME/combray-train}
OUT=${OUT:-$HOME/combray-adapters/$(basename $MODEL)}
mkdir -p "$OUT"
python3 -m mlx_vlm.lora \
  --model-path "$MODEL" \
  --dataset "$DATA/data" \
  --epochs ${EPOCHS:-3} \
  --batch-size 1 --gradient-accumulation-steps 4 \
  --learning-rate ${LR:-1e-4} \
  --lora-rank 16 --lora-alpha 32 --lora-dropout 0.05 \
  --max-seq-length 4096 --grad-checkpoint \
  --train-on-completions \
  --steps-per-save 50 \
  --output-path "$OUT/adapters.safetensors"
echo "adapter: $OUT"
