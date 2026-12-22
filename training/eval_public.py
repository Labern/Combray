#!/usr/bin/env python3
"""Test pages (held out from training): Combray app vs. trained local model vs. base model,
each scored against the human ground truth (or Combray's reading when a page has none).
Writes one result per page into ~/combray-train/results for the trainer page, plus a summary."""
import json, sys
from pathlib import Path
from ab import read_pages
from compare import cer

OUT = Path.home() / "combray-train/public-set"
HELD = Path.home() / "combray-train/public-heldout"   # Combray's readings: <id>.combray.json
RESULTS = Path.home() / "combray-train/results"

def main(model, adapter):
    from mlx_vlm import load
    held = [json.loads(l) for l in open(OUT / "heldout.jsonl")]
    base, tuned = load(model), load(model, adapter_path=adapter)
    RESULTS.mkdir(parents=True, exist_ok=True)
    tot = {"Combray app": [], "Trained local": [], "Base local": []}
    for i, r in enumerate(held, 1):
        cb = HELD / f"{r['id']}.combray.json"
        r["combray"] = json.loads(cb.read_text())["transcription"] if cb.exists() else "[Combray couldn't read this page]"
        ref = r["truth"]
        cols = {"Combray app": r["combray"], "Trained local": read_pages(*tuned, [r["image"]]),
                "Base local": read_pages(*base, [r["image"]])}
        scores = {k: cer(v, ref) for k, v in cols.items()}
        for k, v in scores.items(): tot[k].append(v)
        (RESULTS / f"public_{r['id']}.json").write_text(json.dumps({
            "title": f"Test page {r['id']} ({r.get('source', '')})", "image": r["image"],
            "refName": "Ground truth (human)", "ref": ref,
            "columns": [{"name": k, "text": v, "cer": scores[k]} for k, v in cols.items()]}, ensure_ascii=False))
        print(f"[{i}/{len(held)}] " + "  ".join(f"{k}: {v:.1%}" for k, v in scores.items()), flush=True)
    summary = {k: sum(v) / len(v) for k, v in tot.items() if v}
    (RESULTS / "public_summary.json").write_text(json.dumps({"pages": len(held), "avg_error": summary}))
    print("AVERAGE ERROR  " + "  ".join(f"{k}: {v:.1%}" for k, v in summary.items()))

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
