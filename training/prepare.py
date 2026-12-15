#!/usr/bin/env python3
"""Turn the Combray export into an mlx-vlm training set: one example per PAGE.
Label = ONLY the text you confirmed on the trainer page's Correct tab (labels.json); unconfirmed
letters are skipped. Multi-page letters are
split per page only when the text has one blank-line-separated block per page; otherwise the letter
is kept as one multi-image example. Pages are pre-shrunk to 1344 px (the best size in the benchmark).
Holds out ~15% of letters (whole letters, never split) for evaluate.py.
Usage:  python3 training/prepare.py --export ~/combray-dataset --out ~/combray-train
"""
import argparse, json, random
from pathlib import Path
from datasets import Dataset, Features, Image as HFImage, Sequence, Value
from PIL import Image

ASK = ("Transcribe the handwriting in this image exactly, line by line. "
       "Output only the transcribed text — no JSON, no commentary.")
LONG_EDGE = 1344

def shrink(src, dst):
    im = Image.open(src).convert("RGB"); im.thumbnail((LONG_EDGE, LONG_EDGE)); im.save(dst, quality=92)
    return str(dst)

def example(images, text):
    user = [{"type": "image"} for _ in images] + [{"type": "text", "text": ASK}]
    return {"images": images, "messages": [
        {"role": "user", "content": user},
        {"role": "assistant", "content": [{"type": "text", "text": text}]}]}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--export", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--labels", type=Path, default=Path.home() / "combray-train/labels.json")
    ap.add_argument("--holdout", type=float, default=0.15)
    a = ap.parse_args()
    (a.out / "pages").mkdir(parents=True, exist_ok=True)
    rows = [json.loads(l) for l in open(a.export / "dataset.jsonl")]
    labels = json.loads(a.labels.read_text()) if a.labels.exists() else {}
    rows = [{**r, "corrected": labels[str(r["number"])]["text"]} for r in rows
            if r["images"] and str(r["number"]) in labels]
    if not rows:
        raise SystemExit("No confirmed letters yet: open the Correct tab, fix each reading, press Confirm.")
    random.Random(0).shuffle(rows)
    n_hold = max(1, round(len(rows) * a.holdout)) if len(rows) > 1 else 0
    held, train = rows[:n_hold], rows[n_hold:]

    examples = []
    for r in train:
        text = r["corrected"].strip()
        imgs = [shrink(a.export / p, a.out / "pages" / Path(p).with_suffix(".jpg").name) for p in r["images"]]
        blocks = [b for b in text.split("\n\n") if b.strip()]
        if len(imgs) > 1 and len(blocks) == len(imgs):
            examples += [example([i], b) for i, b in zip(imgs, blocks)]
        else:
            examples.append(example(imgs, text))

    feats = Features({"images": Sequence(HFImage()),
                      "messages": [{"role": Value("string"),
                                    "content": [{"type": Value("string"), "text": Value("string")}]}]})
    (a.out / "data").mkdir(exist_ok=True)
    Dataset.from_list(examples, features=feats).to_parquet(str(a.out / "data" / "train.parquet"))
    with open(a.out / "heldout.jsonl", "w") as f:
        for r in held: f.write(json.dumps({**r, "images": [str(a.export / p) for p in r["images"]]}) + "\n")
    print(f"train examples: {len(examples)} (from {len(train)} letters)   held out: {len(held)} letters")
    if len(examples) < 200:
        print("note: under ~200 pages the model will mostly memorise — import more letters, re-export, re-run.")

if __name__ == "__main__":
    main()
