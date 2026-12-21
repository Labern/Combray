#!/usr/bin/env python3
"""Build the training set from the downloaded public pages.
Label per page: the human ground truth (<id>.txt) when the source has one, else Combray's own reading
(<id>.combray.json from `Combray --transcribe-batch`). Splits ~10% of WRITERS off as the test set.
Writes ~/combray-train/public-set/data/train.parquet and heldout.jsonl."""
import json, random
from pathlib import Path
from datasets import Dataset, Features, Image as HFImage, Sequence, Value
from PIL import Image
from prepare import ASK, LONG_EDGE, example

PUB = Path.home() / "combray-train/public"
OUT = Path.home() / "combray-train/public-set"

def main():
    (OUT / "pages").mkdir(parents=True, exist_ok=True); (OUT / "data").mkdir(exist_ok=True)
    manifest = [json.loads(l) for l in open(PUB / "manifest.jsonl")]
    rows = []
    for m in manifest:
        img = next((p for p in PUB.glob(f"{m['id']}.*") if p.suffix.lower() in (".jpg", ".jpeg", ".png")), None)
        gt, cb = PUB / f"{m['id']}.txt", PUB / f"{m['id']}.combray.json"
        combray = json.loads(cb.read_text())["transcription"] if cb.exists() else ""
        truth = gt.read_text().strip() if gt.exists() else ""
        if img and (truth or combray):
            rows.append({**m, "image": str(img), "truth": truth, "combray": combray, "label": truth or combray})
    writers = sorted({str(r.get("writer") or r["id"]) for r in rows})
    random.Random(0).shuffle(writers)
    test_writers = set(writers[: max(1, len(writers) // 10)])
    train = [r for r in rows if str(r.get("writer") or r["id"]) not in test_writers]
    held = [r for r in rows if str(r.get("writer") or r["id"]) in test_writers]
    ex = []
    for r in train:
        im = Image.open(r["image"]).convert("RGB"); im.thumbnail((LONG_EDGE, LONG_EDGE))
        p = OUT / "pages" / f"{r['id']}.jpg"; im.save(p, quality=92)
        ex.append(example([str(p)], r["label"]))
    feats = Features({"images": Sequence(HFImage()),
                      "messages": [{"role": Value("string"),
                                    "content": [{"type": Value("string"), "text": Value("string")}]}]})
    Dataset.from_list(ex, features=feats).to_parquet(str(OUT / "data" / "train.parquet"))
    with open(OUT / "heldout.jsonl", "w") as f:
        for r in held: f.write(json.dumps(r, ensure_ascii=False) + "\n")
    print(f"pages: {len(rows)}  train: {len(ex)}  test: {len(held)} (from {len(test_writers)} unseen writers)")
    print(f"labels: {sum(bool(r['truth']) for r in rows)} human ground truth, {sum(not r['truth'] for r in rows)} Combray readings")

if __name__ == "__main__":
    main()
