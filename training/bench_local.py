#!/usr/bin/env python3
"""Where does the local model's time go? Loads Qwen3-VL-2B once (timed apart from reading),
then reads the same letter at several image sizes, keeping the model warm, and reports
seconds per page, tokens/s and error rate against your corrected text.
Usage:  python3 training/bench_local.py --letter 1 [--model mlx-community/Qwen3-VL-2B-Instruct-4bit]
"""
import argparse, tempfile, time
from pathlib import Path
from PIL import Image
from compare import cer, from_library, LOCAL_MODEL

ASK = ("Transcribe the handwriting in this image exactly, line by line. "
       "Output only the transcribed text — no JSON, no commentary.")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--letter", type=int, required=True)
    ap.add_argument("--model", default=LOCAL_MODEL)
    ap.add_argument("--sizes", default="768,1024,1344,1792,0", help="long-edge pixels; 0 = original")
    ap.add_argument("--root", type=Path, default=Path.home() / "Library/Application Support/Combray")
    a = ap.parse_args()
    imgs, _, ref = from_library(a.letter, a.root)

    from mlx_vlm import load, generate
    from mlx_vlm.prompt_utils import apply_chat_template
    t = time.time(); model, processor = load(a.model); load_s = time.time() - t
    prompt = apply_chat_template(processor, model.config, ASK, num_images=1)
    print(f"model load (cold, once per app launch): {load_s:.1f}s\n")
    print("long edge | s/page | prompt tok/s | gen tok/s | gen tokens | error")

    tmp = Path(tempfile.mkdtemp())
    generate(model, processor, prompt, [str(imgs[0])], max_tokens=8, verbose=False)   # warm-up (Metal kernels)
    for size in map(int, a.sizes.split(",")):
        texts, secs, stats = [], 0.0, None
        for i, p in enumerate(imgs):
            im = Image.open(p).convert("RGB")
            if size: im.thumbnail((size, size))
            q = tmp / f"{size}_{i}.jpg"; im.save(q, quality=90)
            t = time.time()
            out = generate(model, processor, prompt, [str(q)], max_tokens=2000, verbose=False)
            secs += time.time() - t
            texts.append(getattr(out, "text", out).strip()); stats = out
        c = cer("\n\n".join(texts), ref)
        print(f"{size or 'original':>9} | {secs / len(imgs):6.1f} | {getattr(stats, 'prompt_tps', 0):12.0f} | "
              f"{getattr(stats, 'generation_tps', 0):9.1f} | {getattr(stats, 'generation_tokens', 0):10} | "
              f"{'—' if c is None else f'{c:.1%}'}")

if __name__ == "__main__":
    main()
