#!/usr/bin/env python3
"""A/B on held-out letters: base model vs. your fine-tuned adapter vs. Opus's stored reading,
all scored against your corrected text. Writes a full side-by-side file per letter.
Usage:  python3 training/evaluate.py --adapter ~/combray-adapters/Qwen3-VL-2B-Instruct-bf16
"""
import argparse, json, tempfile
from pathlib import Path
from PIL import Image
from compare import cer
from prepare import ASK, LONG_EDGE

def read(model, processor, imgs):
    from mlx_vlm import generate
    from mlx_vlm.prompt_utils import apply_chat_template
    prompt = apply_chat_template(processor, model.config, ASK, num_images=1)
    tmp, texts = Path(tempfile.mkdtemp()), []
    for i, p in enumerate(imgs):
        im = Image.open(p).convert("RGB"); im.thumbnail((LONG_EDGE, LONG_EDGE))
        q = tmp / f"{i}.jpg"; im.save(q, quality=92)
        out = generate(model, processor, prompt, [str(q)], max_tokens=2000, verbose=False)
        texts.append(getattr(out, "text", out).strip())
    return "\n\n".join(texts)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--adapter", type=Path, required=True)
    ap.add_argument("--model", default="mlx-community/Qwen3-VL-2B-Instruct-bf16")
    ap.add_argument("--data", type=Path, default=Path.home() / "combray-train")
    a = ap.parse_args()
    from mlx_vlm import load
    held = [json.loads(l) for l in open(a.data / "heldout.jsonl")]
    base = load(a.model)
    tuned = load(a.model, adapter_path=str(a.adapter))
    print("letter | Opus | base | fine-tuned")
    for r in held:
        ref = r["corrected"] or r["opus"]
        b, t = read(*base, r["images"]), read(*tuned, r["images"])
        print(f"#{r['number']} | {cer(r['opus'], ref):.1%} | {cer(b, ref):.1%} | {cer(t, ref):.1%}")
        side = a.data / f"ab_letter_{r['number']}.md"
        side.write_text("\n".join(f"## {k}\n```\n{v}\n```\n" for k, v in
                                  [("Opus", r["opus"]), ("Fine-tuned (local)", t), ("Base (local)", b), ("Your corrected text", ref)]))
    print(f"side-by-sides in {a.data}")

if __name__ == "__main__":
    main()
