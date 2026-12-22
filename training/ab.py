#!/usr/bin/env python3
"""A/B one letter: Opus's stored reading vs. a local model (optionally with your trained adapter).
Writes results/ab_<letter>_<label>.json for the trainer page. Used by server.py."""
import argparse, json, sqlite3, tempfile, time
from pathlib import Path
from PIL import Image

ROOT = Path.home() / "Library/Application Support/Combray"
RESULTS = Path.home() / "combray-train/results"
ASK = ("Transcribe the handwriting in this image exactly, line by line. "
       "Output only the transcribed text — no JSON, no commentary.")
LONG_EDGE = 1344

def letter(number):
    db = sqlite3.connect(f"file:{ROOT / 'combray.sqlite'}?mode=ro", uri=True)
    db.row_factory = sqlite3.Row
    L = db.execute("SELECT * FROM letter WHERE number = ?", (number,)).fetchone()
    imgs = [ROOT / p["imagePath"] for p in
            db.execute("SELECT imagePath FROM page WHERE letterId = ? ORDER BY pageIndex", (L["id"],))]
    labels = Path.home() / "combray-train/labels.json"   # your confirmed text wins when there is one
    confirmed = json.loads(labels.read_text()).get(str(number), {}).get("text") if labels.exists() else None
    return imgs, L["aiTranscription"] or "", confirmed or L["transcription"] or ""

def read_pages(model, processor, imgs):
    from mlx_vlm import generate
    from mlx_vlm.prompt_utils import apply_chat_template
    prompt = apply_chat_template(processor, model.config, ASK, num_images=1)
    tmp, texts = Path(tempfile.mkdtemp()), []
    for i, p in enumerate(imgs):
        im = Image.open(p).convert("RGB"); im.thumbnail((LONG_EDGE, LONG_EDGE))
        q = tmp / f"{i}.jpg"; im.save(q, quality=92)
        try:   # damp the "so good, my, so good, my…" loops
            out = generate(model, processor, prompt, [str(q)], max_tokens=2000, verbose=False, repetition_penalty=1.1)
        except TypeError:
            out = generate(model, processor, prompt, [str(q)], max_tokens=2000, verbose=False)
        texts.append(getattr(out, "text", out).strip())
        print(f"  page {i + 1}/{len(imgs)} read", flush=True)
    return "\n\n".join(texts)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--letter", type=int, required=True)
    ap.add_argument("--model", required=True)
    ap.add_argument("--adapter")
    a = ap.parse_args()
    from mlx_vlm import load
    imgs, opus, corrected = letter(a.letter)
    print(f"loading {a.model}{' + your adapter' if a.adapter else ''}…", flush=True)
    model, processor = load(a.model, adapter_path=a.adapter) if a.adapter else load(a.model)
    t = time.time(); local = read_pages(model, processor, imgs); secs = time.time() - t
    label = a.model.split("/")[-1] + ("-trained" if a.adapter else "")
    RESULTS.mkdir(parents=True, exist_ok=True)
    out = RESULTS / f"ab_{a.letter}_{label}.json"
    out.write_text(json.dumps({"letter": a.letter, "engine": label, "seconds": round(secs, 1),
                               "pages": len(imgs), "opus": opus, "local": local, "corrected": corrected}))
    print(f"done in {secs:.1f}s → {out.name}", flush=True)

if __name__ == "__main__":
    main()
