#!/usr/bin/env python3
"""Build the training set from the downloaded public pages (fetch_pages.py output).
Labels are the sources' human transcriptions. The manifest's `split` decides train vs. test;
test pages are copied to ~/combray-train/public-heldout/ for the Combray app to read.
Pages whose label has no line breaks (Belle Greene letters) get a prompt that doesn't ask for them,
so the model doesn't learn to drop line breaks."""
import json, random, shutil
from pathlib import Path
from datasets import Dataset, Features, Image as HFImage, Sequence, Value
from PIL import Image
from prepare import ASK, LONG_EDGE

ASK_FLOW = ("Transcribe the handwriting in this image exactly, as continuous text. "
            "Output only the transcribed text — no JSON, no commentary.")
PUB = Path.home() / "combray-train/public"
OUT = Path.home() / "combray-train/public-set"
HELD = Path.home() / "combray-train/public-heldout"

def main():
    for d in (OUT / "pages", OUT / "data", HELD): d.mkdir(parents=True, exist_ok=True)
    rows = []
    for m in map(json.loads, open(PUB / "manifest.jsonl")):
        img, txt = PUB / f"{m['id']}.jpg", PUB / f"{m['id']}.txt"
        if img.exists() and txt.exists() and txt.read_text().strip():
            rows.append({**m, "image": str(img), "truth": txt.read_text().strip()})
    # The source's split only holds out GNHK pages, so also hold out ~10% of the Belle Greene letters
    # (whole letters, never split) — otherwise the test never sees old cursive letters.
    letters = sorted({r["id"].rsplit("_", 1)[0] for r in rows if r["source"].lower().startswith("belle")})
    random.Random(0).shuffle(letters)
    test_letters = set(letters[: max(1, len(letters) // 10)]) if letters else set()
    for r in rows:
        if r["id"].rsplit("_", 1)[0] in test_letters: r["split"] = "heldout"
    train = [r for r in rows if r["split"] == "train"]
    held = [r for r in rows if r["split"] != "train"]
    ex = []
    for r in train:
        im = Image.open(r["image"]).convert("RGB"); im.thumbnail((LONG_EDGE, LONG_EDGE))
        p = OUT / "pages" / f"{r['id']}.jpg"; im.save(p, quality=92)
        ask = ASK if r.get("line_breaks", True) else ASK_FLOW
        ex.append({"images": [str(p)], "messages": [
            {"role": "user", "content": [{"type": "image", "text": None}, {"type": "text", "text": ask}]},
            {"role": "assistant", "content": [{"type": "text", "text": r["truth"]}]}]})
    feats = Features({"images": Sequence(HFImage()),
                      "messages": [{"role": Value("string"),
                                    "content": [{"type": Value("string"), "text": Value("string")}]}]})
    Dataset.from_list(ex, features=feats).to_parquet(str(OUT / "data" / "train.parquet"))
    with open(OUT / "heldout.jsonl", "w") as f:
        for r in held:
            shutil.copy2(r["image"], HELD / Path(r["image"]).name)
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    print(f"pages: {len(rows)}  train: {len(ex)}  test: {len(held)}")

if __name__ == "__main__":
    main()
