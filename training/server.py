#!/usr/bin/env python3
"""Combray Trainer — a local page (http://127.0.0.1:8765) with buttons for the A/B test and the
full training run, live log, and side-by-side results. Started by 'Combray Trainer.command'."""
import json, os, sqlite3, subprocess, sys, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).parent
ROOT = Path.home() / "Library/Application Support/Combray"
RESULTS = Path.home() / "combray-train/results"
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

def letters():
    db = sqlite3.connect(f"file:{ROOT / 'combray.sqlite'}?mode=ro", uri=True)
    return [{"number": n, "title": t or f"Letter {n}"} for n, t in
            db.execute("SELECT number, title FROM letter WHERE aiTranscription IS NOT NULL AND aiTranscription != '' ORDER BY number")]

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, body, ctype="application/json"):
        b = body.encode() if isinstance(body, str) else body
        self.send_response(200); self.send_header("content-type", ctype); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if u.path == "/": return self.send((HERE / "trainer.html").read_text(), "text/html; charset=utf-8")
        if u.path == "/letters": return self.send(json.dumps(letters()))
        if u.path == "/status":
            p = job["proc"]
            return self.send(json.dumps({"name": job["name"], "running": bool(p and p.poll() is None), "log": job["log"][-400:]}))
        if u.path == "/results":
            RESULTS.mkdir(parents=True, exist_ok=True)
            files = sorted(RESULTS.glob("ab_*.json"), key=lambda f: f.stat().st_mtime, reverse=True)
            return self.send(json.dumps([json.loads(f.read_text()) for f in files]))
        self.send_error(404)
    def do_POST(self):
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}
        size = q.get("size", "2b")
        if u.path == "/ab":
            ok = run(f"A/B letter {q['letter']} · {size.upper()}",
                     [sys.executable, "ab.py", "--letter", q["letter"], "--model", MODELS[size]])
        elif u.path == "/train":
            ok = run(f"Train {size.upper()} (export → prepare → train → A/B)", ["./pipeline.sh"],
                     {"MODEL": MODELS[size + "-train"]})
        elif u.path == "/stop" and job["proc"]:
            job["proc"].terminate(); ok = True
        else: ok = False
        self.send(json.dumps({"ok": ok}))

if __name__ == "__main__":
    print("Combray Trainer on http://127.0.0.1:8765 — close this window to stop.")
    ThreadingHTTPServer(("127.0.0.1", 8765), H).serve_forever()
