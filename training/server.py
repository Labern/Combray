#!/usr/bin/env python3
"""Combray Trainer — a local page (http://127.0.0.1:8765) with buttons for the A/B test and the
full training run, live log, and side-by-side results. Started by 'Combray Trainer.command'."""
import io, json, os, sqlite3, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).parent
ROOT = Path.home() / "Library/Application Support/Combray"
RESULTS = Path.home() / "combray-train/results"
LABELS = Path.home() / "combray-train/labels.json"   # your confirmed corrections = the training labels
MODELS = {"2b": "mlx-community/Qwen3-VL-2B-Instruct-8bit", "8b": "mlx-community/Qwen3-VL-8B-Instruct-8bit",
          "2b-train": "mlx-community/Qwen3-VL-2B-Instruct-bf16", "8b-train": "mlx-community/Qwen3-VL-8B-Instruct-bf16"}
job = {"name": None, "log": [], "proc": None}

def run(name, cmd, env=None):
    if job["proc"] and job["proc"].poll() is None:
        return False
    job.update(name=name, log=[f"$ {name}"])
    p = subprocess.Popen(cmd, cwd=HERE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                         env={**os.environ, "PYTHONUNBUFFERED": "1", **(env or {})})
    job["proc"] = p
    def pump():
        for line in p.stdout: job["log"].append(line.rstrip()[-400:]); del job["log"][:-2000]
        job["log"].append(f"— {'finished' if p.wait() == 0 else 'FAILED (exit %d)' % p.returncode}")
    threading.Thread(target=pump, daemon=True).start()
    return True

def db():
    c = sqlite3.connect(f"file:{ROOT / 'combray.sqlite'}?mode=ro", uri=True); c.row_factory = sqlite3.Row
    return c

def labels():
    return json.loads(LABELS.read_text()) if LABELS.exists() else {}

def letters():
    lab, c = labels(), db()
    out = []
    for L in c.execute("SELECT * FROM letter WHERE aiTranscription IS NOT NULL AND aiTranscription != '' ORDER BY number"):
        opus, cur = L["aiTranscription"], L["transcription"] or ""
        pages = c.execute("SELECT COUNT(*) FROM page WHERE letterId = ?", (L["id"],)).fetchone()[0]
        out.append({"number": L["number"], "title": L["title"] or f"Letter {L['number']}", "pages": pages,
                    "opus": opus, "combray": cur, "correctedInCombray": cur.strip() != opus.strip(),
                    "confirmed": lab.get(str(L["number"]), {}).get("text")})
    return out

def page_jpeg(number, i):
    from PIL import Image
    try:
        import pillow_heif; pillow_heif.register_heif_opener()
    except ImportError: pass
    c = db()
    lid = c.execute("SELECT id FROM letter WHERE number = ?", (number,)).fetchone()["id"]
    path = c.execute("SELECT imagePath FROM page WHERE letterId = ? ORDER BY pageIndex LIMIT 1 OFFSET ?", (lid, i)).fetchone()["imagePath"]
    im = Image.open(ROOT / path); im.thumbnail((2400, 2400))
    from PIL import ImageOps; im = ImageOps.exif_transpose(im).convert("RGB")
    buf = io.BytesIO(); im.save(buf, "JPEG", quality=88); return buf.getvalue()

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, body, ctype="application/json"):
        b = body.encode() if isinstance(body, str) else body
        self.send_response(200); self.send_header("content-type", ctype); self.end_headers(); self.wfile.write(b)
    def local(self):   # only this page may drive the trainer: blocks DNS rebinding and other sites' requests
        hosts = {"127.0.0.1:8765", "localhost:8765"}
        origin = self.headers.get("origin")
        if self.headers.get("host") in hosts and (origin is None or origin.split("//")[-1] in hosts): return True
        self.send_error(403); return False
    def do_GET(self):
        if not self.local(): return
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if u.path == "/": return self.send((HERE / "trainer.html").read_text(), "text/html; charset=utf-8")
        if u.path == "/letters": return self.send(json.dumps(letters()))
        if u.path == "/page": return self.send(page_jpeg(int(q["letter"]), int(q["i"])), "image/jpeg")
        if u.path == "/status":
            p = job["proc"]
            return self.send(json.dumps({"name": job["name"], "running": bool(p and p.poll() is None), "log": job["log"][-400:]}))
        if u.path == "/results":
            RESULTS.mkdir(parents=True, exist_ok=True)
            files = sorted([*RESULTS.glob("ab_*.json"), *RESULTS.glob("public_[!s]*.json")],
                           key=lambda f: f.stat().st_mtime, reverse=True)
            summ = RESULTS / "public_summary.json"
            return self.send(json.dumps({"summary": json.loads(summ.read_text()) if summ.exists() else None,
                                         "items": [json.loads(f.read_text()) for f in files]}))
        if u.path == "/img":   # a downloaded public page, for the side-by-side
            p = Path(q["p"]).resolve()
            if not str(p).startswith(str(Path.home() / "combray-train")): return self.send_error(403)
            return self.send(p.read_bytes(), "image/jpeg")
        self.send_error(404)
    def do_POST(self):
        if not self.local(): return
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}
        size = q.get("size", "2b")
        if u.path == "/label":   # Confirm: save your corrected text for this letter
            text = self.rfile.read(int(self.headers["content-length"])).decode()
            lab = labels(); lab[q["letter"]] = {"text": text, "confirmed_at": time.strftime("%Y-%m-%d %H:%M")}
            LABELS.parent.mkdir(parents=True, exist_ok=True); LABELS.write_text(json.dumps(lab, ensure_ascii=False, indent=1))
            return self.send(json.dumps({"ok": True}))
        if u.path == "/unlabel":
            lab = labels(); lab.pop(q["letter"], None); LABELS.write_text(json.dumps(lab, ensure_ascii=False, indent=1))
            return self.send(json.dumps({"ok": True}))
        if u.path == "/ab":
            ok = run(f"A/B letter {q['letter']} · {size.upper()}",
                     [sys.executable, "ab.py", "--letter", q["letter"], "--model", MODELS[size]])
        elif u.path == "/train":
            ok = run(f"Train {size.upper()} (export → prepare → train → A/B)", ["./pipeline.sh"],
                     {"MODEL": MODELS[size + "-train"]})
        elif u.path == "/train-public":
            ok = run(f"Train {size.upper()} on many letters, then compare with the Combray app", ["./pipeline_public.sh"],
                     {"MODEL": MODELS[size + "-train"]})
        elif u.path == "/stop" and job["proc"]:
            job["proc"].terminate(); ok = True
        else: ok = False
        self.send(json.dumps({"ok": ok}))

if __name__ == "__main__":
    print("Combray Trainer on http://127.0.0.1:8765 — close this window to stop.")
    ThreadingHTTPServer(("127.0.0.1", 8765), H).serve_forever()
