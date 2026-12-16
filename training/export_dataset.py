#!/usr/bin/env python3
"""Export everything Opus has already produced inside Combray as a training dataset.

Reads Combray's own library (~/Library/Application Support/Combray: combray.sqlite + Letters/),
copies each letter's page photos, and writes one JSONL row per letter with:
  - opus:       Opus's original reading (letter.aiTranscription) — the distillation label
  - corrected:  the current transcription, including your hand corrections — the gold label
  - every stored metadata column (title, date, sender…, uncertain spans)
Read-only on the library. Usage:  python3 training/export_dataset.py --out ~/combray-dataset
"""
import argparse, json, shutil, sqlite3
from pathlib import Path

IMAGE_TOKENS_PER_PAGE = 4800   # Opus 4.8 high-res images: up to ~4.8k tokens each (photos hit the cap)
PROMPT_TOKENS = 1700           # opus_prompt.txt + schema + date anchor + owner note
OPUS_IN, OPUS_OUT = 5.00, 25.00  # $ per million tokens, claude-opus-4-8

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=str(Path.home() / "Library/Application Support/Combray"))
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    root, out = Path(a.root), Path(a.out)
    (out / "images").mkdir(parents=True, exist_ok=True)

    db = sqlite3.connect(f"file:{root / 'combray.sqlite'}?mode=ro", uri=True)
    db.row_factory = sqlite3.Row
    people = {}
    for r in db.execute("SELECT lp.letterId, lp.role, p.displayName FROM letterPerson lp JOIN person p ON p.id = lp.personId"):
        people.setdefault(r["letterId"], {}).setdefault(r["role"], []).append(r["displayName"])

    n_letters = n_pages = n_opus = n_corrected = out_chars = 0
    with open(out / "dataset.jsonl", "w") as f:
        for L in db.execute("SELECT * FROM letter ORDER BY number"):
            pages = db.execute("SELECT imagePath FROM page WHERE letterId = ? ORDER BY pageIndex", (L["id"],)).fetchall()
            imgs = []
            for i, p in enumerate(pages):
                src = root / p["imagePath"]
                if not src.exists():
                    continue
                dst = out / "images" / f"{L['number']:05d}_{i + 1}{src.suffix.lower()}"
                shutil.copy2(src, dst)
                imgs.append(str(dst.relative_to(out)))
            row = dict(L)
            opus = row.pop("aiTranscription") or ""
            corrected = row.pop("transcription") or ""
            row.update(images=imgs, opus=opus, corrected=corrected,
                       hand_corrected=bool(opus) and opus.strip() != corrected.strip(),
                       participants=people.get(L["id"], {}))
            f.write(json.dumps(row, ensure_ascii=False, default=str) + "\n")
            n_letters += 1; n_pages += len(imgs)
            n_opus += bool(opus); n_corrected += row["hand_corrected"]
            out_chars += len(opus)

    shutil.copy2(Path(__file__).with_name("opus_prompt.txt"), out)
    shutil.copy2(Path(__file__).with_name("opus_schema.json"), out)

    # Token estimate for what these letters cost Opus (and what re-labelling the same volume costs).
    in_tok = n_pages * IMAGE_TOKENS_PER_PAGE + n_letters * PROMPT_TOKENS
    out_tok = int(out_chars / 3.5) + n_opus * 600   # transcription + ~600 tokens of JSON metadata
    cost = in_tok / 1e6 * OPUS_IN + out_tok / 1e6 * OPUS_OUT
    print(f"letters:              {n_letters}")
    print(f"pages (photos):       {n_pages}")
    print(f"with an Opus reading: {n_opus}")
    print(f"hand-corrected:       {n_corrected}   <- gold labels")
    print(f"Opus tokens (est.):   {in_tok:,} in + {out_tok:,} out  ≈ ${cost:,.2f}"
          f"  (≈ ${cost / max(n_pages, 1):.3f}/page; Batch API halves it)")
    print(f"written to {out}")

if __name__ == "__main__":
    main()
