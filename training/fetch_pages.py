#!/usr/bin/env python3
"""Download openly licensed handwritten pages, each with a human transcription.

  <out>/<id>.jpg, <out>/<id>.txt, <out>/manifest.jsonl, <out>/ATTRIBUTION.txt

Sources (both allow commercial use):
  gnhk    GNHK (Goodnotes, ICDAR 2021), CC BY 4.0. Phone photos of modern notes and letters, many
          writers (at most 5 pages each, ids not published). The official download link is dead, so
          this uses a Hugging Face mirror pinned to one revision. Line breaks are kept.
  greene  Belle Greene letters, 1909-1948 (I Tatti / Morgan Library), CC0. One writer, fast cursive.
          Transcriptions are running text WITHOUT the page's line breaks, and struck-out words
          appear as ordinary text.
Takes every clean gnhk page first, then fills up to --n with greene. Re-running resumes.
Usage:  python3 training/fetch_pages.py [--n 500] [--out ~/combray-train/public]
"""
import argparse, html, io, json, random, re, struct, time, zipfile, zlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import requests
from PIL import Image, ImageOps

GNHK_REPO = "aryaman27/goodnotes-handwritten-dataset"
GNHK_REV = "904297760a9fec813fdc1ecb5f8055cb1ca03550"
GNHK_RAW = f"https://huggingface.co/datasets/{GNHK_REPO}/resolve/{GNHK_REV}/"
GNHK_API = f"https://huggingface.co/api/datasets/{GNHK_REPO}/revision/{GNHK_REV}"
GREENE_ZIP = "https://zenodo.org/records/14780448/files/output.zip?download=1"
LONG_EDGE = 2048
ATTRIBUTION = """GNHK: Lee, Chung and Lee, "GNHK: A Dataset for English Handwriting in the Wild", ICDAR 2021.
CC BY 4.0, https://creativecommons.org/licenses/by/4.0/ . Source: https://github.com/GoodNotes/GNHK-dataset
Changes: pages filtered and resized; word labels joined into lines.

Belle Greene HTR dataset: Spinaci and Crosilla, https://doi.org/10.5281/zenodo.14780448 . CC0 1.0.
"""

def get(url, rng=None):
    headers = {"Range": f"bytes={rng[0]}-{rng[1]}"} if rng else {}
    for attempt in range(6):
        try:
            r = requests.get(url, headers=headers, timeout=120)
            if r.status_code == (206 if rng else 200):
                return r.content
            error = f"HTTP {r.status_code}"
            if r.status_code not in (429, 500, 502, 503, 504):
                break
        except requests.RequestException as e:
            error = e
        time.sleep(2 ** attempt)
    raise RuntimeError(f"{url}: {error}")

def save(out, row, image, text):
    image.thumbnail((LONG_EDGE, LONG_EDGE))
    image.convert("RGB").save(out / f"{row['id']}.jpg", quality=92)
    (out / f"{row['id']}.txt").write_text(text + "\n", encoding="utf-8")
    # Written last: its presence marks the page as complete.
    (out / "rows" / f"{row['id']}.json").write_text(json.dumps(row))
    return row

# ---- GNHK

def gnhk_text(words):
    """Join word boxes into lines. None if the page is mostly print, tiny, or has unlabelled marks."""
    if len(words) < 20 or sum(w["type"] == "P" for w in words) > 0.2 * len(words):
        return None
    if any(re.search(r"%(SC|NA|math)%", w["text"]) for w in words):
        return None
    lines = {}
    for w in words:
        lines.setdefault(w["line_idx"], []).append(w)
    left = lambda w: min(w["polygon"]["x0"], w["polygon"]["x3"])
    return "\n".join(" ".join(w["text"] for w in sorted(lines[i], key=left)) for i in sorted(lines))

def gnhk_rows(pool):
    names = [s["rfilename"] for s in json.loads(get(GNHK_API))["siblings"]]
    names = sorted((n for n in names if n.endswith(".json")), key=lambda n: Path(n).name)
    texts = pool.map(lambda n: gnhk_text(json.loads(get(GNHK_RAW + n))), names)
    pages = [(n, t) for n, t in zip(names, texts) if t]
    # Neighbouring files may share a writer, so hold out one unbroken block per region.
    regions = {}
    for n, t in pages:
        regions.setdefault(Path(n).stem.rsplit("_", 1)[0], []).append((n, t))
    for group in regions.values():
        cut = len(group) - max(1, round(0.15 * len(group)))
        for i, (n, t) in enumerate(group):
            yield {"id": f"gnhk_{Path(n).stem}", "source": "GNHK", "license": "CC-BY-4.0",
                   "commercial_use": True, "writer": None, "line_breaks": True,
                   "split": "train" if i < cut else "heldout"}, n, t

def gnhk_page(out, row, name, text):
    raw = get(GNHK_RAW + name[:-len(".json")] + ".jpg")
    return save(out, row, ImageOps.exif_transpose(Image.open(io.BytesIO(raw))), text)

# ---- Belle Greene: read single files out of the 13.7 GB zip with range requests

class Remote(io.RawIOBase):
    """Read-only seekable view of a remote file, holding its last `tail` bytes in memory."""
    def __init__(self, url, tail=2_000_000):
        r = requests.get(url, headers={"Range": "bytes=0-0"}, timeout=120)
        r.raise_for_status()
        self.url, self.pos = url, 0
        self.size = int(r.headers["Content-Range"].split("/")[1])
        self.start = max(0, self.size - tail)
        self.tail = get(url, (self.start, self.size - 1))
    def readable(self): return True
    def seekable(self): return True
    def tell(self): return self.pos
    def seek(self, off, whence=0):
        self.pos = off + (0, self.pos, self.size)[whence]
        return self.pos
    def read(self, n=-1):
        end = self.size if n < 0 else min(self.size, self.pos + n)
        if end <= self.pos:
            return b""
        if self.pos >= self.start:
            data = self.tail[self.pos - self.start:end - self.start]
        else:
            data = get(self.url, (self.pos, end - 1))
        self.pos = end
        return data

def member(blob, info, base):
    """Unpack one zip member from `blob`, which begins at byte `base` of the archive."""
    at = info.header_offset - base
    name_len, extra_len = struct.unpack("<HH", blob[at + 26:at + 30])
    start = at + 30 + name_len + extra_len
    data = blob[start:start + info.compress_size]
    if info.compress_type == zipfile.ZIP_DEFLATED:
        data = zlib.decompress(data, -15)
    if zlib.crc32(data) != info.CRC:
        raise RuntimeError(f"corrupt download: {info.filename}")
    return data

def greene_text(xml):
    """The page text. None if it is short or carries editors' [notes], which are not on the page."""
    text = "\n".join(html.unescape(t).strip() for t in re.findall(r'<line text="([^"]*)"', xml))
    return None if "[" in text or len(text.split()) < 40 else text

def greene_pages():
    infos = {i.filename: i for i in zipfile.ZipFile(Remote(GREENE_ZIP)).infolist()}
    xmls = [i for n, i in infos.items() if n.endswith(".xml")]
    base = min(i.header_offset for i in xmls)
    end = max(i.header_offset + i.compress_size for i in xmls) + 1000
    blob = get(GREENE_ZIP, (base, end))
    pages = []
    for i in sorted(xmls, key=lambda i: i.filename):
        text = greene_text(member(blob, i, base).decode("utf-8"))
        image = infos.get(i.filename.replace("/pages/", "/images/").replace(".xml", ".jpg"))
        if text and image:
            pages.append((image, text))
    random.Random(0).shuffle(pages)
    return pages

def greene_page(out, info, text):
    base = info.header_offset
    raw = member(get(GREENE_ZIP, (base, base + info.compress_size + 1000)), info, base)
    image = ImageOps.exif_transpose(Image.open(io.BytesIO(raw)))
    if image.width > image.height:
        return None   # two-page spread, transcribed right half first
    row = {"id": f"greene_{Path(info.filename).stem}", "source": "Belle Greene HTR dataset",
           "license": "CC0-1.0", "commercial_use": True, "writer": "belle-greene",
           "line_breaks": False, "split": "train"}
    return save(out, row, image, text)

# ----

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=500)
    ap.add_argument("--out", type=Path, default=Path.home() / "combray-train/public")
    a = ap.parse_args()
    out = a.out.expanduser()
    (out / "rows").mkdir(parents=True, exist_ok=True)
    have = lambda id_: (json.loads(p.read_text()) if (p := out / "rows" / f"{id_}.json").exists() else None)
    rows = []
    with ThreadPoolExecutor(6) as pool:
        print("GNHK: reading transcriptions...", flush=True)
        todo = list(gnhk_rows(pool))
        if a.n < len(todo):
            random.Random(0).shuffle(todo)
        for row in pool.map(lambda t: have(t[0]["id"]) or gnhk_page(out, *t), todo[:a.n]):
            rows.append(row)
            print(f"\r{len(rows)}/{a.n} pages", end="", flush=True)
        if len(rows) < a.n:
            print("\nBelle Greene: reading transcriptions...", flush=True)
            pages = greene_pages()
            while len(rows) < a.n and pages:
                k = min(12, a.n - len(rows))
                batch, pages = pages[:k], pages[k:]
                fetch = lambda t: have(f"greene_{Path(t[0].filename).stem}") or greene_page(out, *t)
                rows += [r for r in pool.map(fetch, batch) if r]
                print(f"\r{len(rows)}/{a.n} pages", end="", flush=True)
    with open(out / "manifest.jsonl", "w") as f:
        for r in rows:
            f.write(json.dumps(r) + "\n")
    (out / "ATTRIBUTION.txt").write_text(ATTRIBUTION)
    held = sum(r["split"] == "heldout" for r in rows)
    print(f"\n{len(rows)} pages in {out} ({len(rows) - held} train, {held} held out)")

if __name__ == "__main__":
    main()
