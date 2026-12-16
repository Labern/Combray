#!/usr/bin/env python3
"""Side-by-side: one letter read by Opus vs. a local model on this Mac.

  Opus         — the reading already stored in Combray (free), or --opus-live to call the API again
  Qwen3-VL-2B  — base model, not yet fine-tuned, via MLX (downloads ~1.5 GB on first run)
  Apple Vision — the 'On this Mac' engine from PR 1 (via ocrmac)

Each is scored by character error rate (CER) against your corrected transcription, when there is one.
Setup (Apple Silicon):  pip install mlx-vlm ocrmac anthropic
Usage:                  python3 training/compare.py --letter 12
                        python3 training/compare.py --image page.jpg --opus-live
"""
import argparse, base64, json, sqlite3, time
from pathlib import Path

HERE = Path(__file__).parent
PROMPT = (HERE / "opus_prompt.txt").read_text()
SCHEMA = json.loads((HERE / "opus_schema.json").read_text())
LOCAL_MODEL = "mlx-community/Qwen3-VL-2B-Instruct-4bit"

def cer(hyp, ref):
    if not ref: return None
    hyp, ref = " ".join(hyp.split()), " ".join(ref.split())   # score the reading, not the line wrapping
    prev = list(range(len(ref) + 1))
    for i, h in enumerate(hyp, 1):
        cur = [i]
        for j, r in enumerate(ref, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (h != r)))
        prev = cur
    return prev[-1] / len(ref)

def from_library(number, root):
    db = sqlite3.connect(f"file:{root / 'combray.sqlite'}?mode=ro", uri=True)
    db.row_factory = sqlite3.Row
    L = db.execute("SELECT * FROM letter WHERE number = ?", (number,)).fetchone()
    if not L: raise SystemExit(f"No letter #{number}")
    imgs = [root / p["imagePath"] for p in
            db.execute("SELECT imagePath FROM page WHERE letterId = ? ORDER BY pageIndex", (L["id"],))]
    return imgs, L["aiTranscription"] or "", L["transcription"] or ""

def opus_live(imgs):
    import anthropic
    content = [{"type": "image", "source": {"type": "base64", "media_type": "image/jpeg",
                "data": base64.b64encode(p.read_bytes()).decode()}} for p in imgs]
    content.append({"type": "text", "text": "Transcribe this letter and return the JSON described in your instructions."})
    msg = anthropic.Anthropic().messages.create(
        model="claude-opus-4-8", max_tokens=16000, system=PROMPT,
        output_config={"format": {"type": "json_schema", "schema": SCHEMA}},
        messages=[{"role": "user", "content": content}])
    if msg.stop_reason == "refusal": raise SystemExit("Opus declined this image.")
    print(f"  Opus usage: {msg.usage.input_tokens:,} in / {msg.usage.output_tokens:,} out")
    return json.loads(next(b.text for b in msg.content if b.type == "text"))["transcription"]

def qwen(imgs):
    from mlx_vlm import load, generate
    from mlx_vlm.prompt_utils import apply_chat_template
    model, processor = load(LOCAL_MODEL)
    ask = PROMPT + "\n\nReturn ONLY the transcription text, nothing else."
    prompt = apply_chat_template(processor, model.config, ask, num_images=len(imgs))
    out = generate(model, processor, prompt, [str(p) for p in imgs], max_tokens=4000, verbose=False)
    text = getattr(out, "text", out).strip()
    try:    # it often answers in the JSON schema anyway — keep just the reading
        return json.loads(text.removeprefix("```json").removesuffix("```"))["transcription"]
    except (ValueError, KeyError, TypeError):
        return text

def vision(imgs):
    from ocrmac import ocrmac
    pages = []
    for p in imgs:
        lines = ocrmac.OCR(str(p), recognition_level="accurate").recognize()
        lines.sort(key=lambda t: -t[2][1])           # top-to-bottom (Vision origin is bottom-left)
        pages.append("\n".join(t[0] for t in lines))
    return "\n\n".join(pages)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--letter", type=int, help="Combray letter number")
    ap.add_argument("--image", nargs="+", type=Path, help="page photo(s), instead of a library letter")
    ap.add_argument("--opus-live", action="store_true", help="call the Opus API instead of using the stored reading")
    ap.add_argument("--root", type=Path, default=Path.home() / "Library/Application Support/Combray")
    a = ap.parse_args()

    imgs, opus, ref = (from_library(a.letter, a.root) if a.letter else (a.image, "", ""))
    runs = {}
    for name, fn in [("Opus 4.8", (lambda i: opus_live(i)) if a.opus_live or not opus else (lambda i: opus)),
                     ("Qwen3-VL-2B (base, local)", qwen), ("Apple Vision (local)", vision)]:
        t = time.time()
        try: runs[name] = (fn(imgs), time.time() - t)
        except Exception as e: runs[name] = (f"[failed: {e}]", 0)

    ref = ref or runs["Opus 4.8"][0]   # no hand correction: score the local models against Opus
    report = [f"# Comparison: {'letter #%d' % a.letter if a.letter else ', '.join(map(str, imgs))}\n",
              f"Scored against: {'your corrected transcription' if a.letter and ref else 'Opus'}\n",
              "| Engine | CER | Seconds |", "|---|---|---|"]
    for name, (text, secs) in runs.items():
        c = cer(text, ref)
        report.append(f"| {name} | {'—' if c is None else f'{c:.1%}'} | {secs:.1f} |")
    for name, (text, _) in runs.items():
        report += [f"\n## {name}\n", "```", text, "```"]
    out = Path(f"compare_{a.letter or 'image'}.md")
    out.write_text("\n".join(report))
    print("\n".join(report[:4 + len(runs)]))
    print(f"\nFull side-by-side: {out.resolve()}")

if __name__ == "__main__":
    main()
