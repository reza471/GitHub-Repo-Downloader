"""Local browser frontend; Python 3.9+, Windows PowerShell and curl.exe."""
import json
import os
import re
import secrets
import subprocess
import threading
import webbrowser
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent
TOKEN = secrets.token_urlsafe(32)
LOCK = threading.Lock()
STATE = dict(running=False, status="Ready", done=0, total=0, lines=deque(maxlen=400))
PROCESS = None

def run(data):
    global PROCESS
    args = ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-File", str(ROOT / "Download-GitHubRepo.ps1"), "-Repository", data["repository"],
            "-Retries", str(data["retries"])]
    for key in ("branch", "destination"):
        if data.get(key):
            args.extend(["-" + key.capitalize(), data[key]])
    if data.get("refresh"):
        args.append("-Refresh")
    try:
        with LOCK:
            PROCESS = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                       stdin=subprocess.DEVNULL, text=True, errors="replace")
            proc = PROCESS
        for line in proc.stdout:
            line = line.rstrip()
            with LOCK:
                STATE["lines"].append(line)
                match = re.search(r"Files: (\d+)", line)
                if match:
                    STATE["total"] = int(match[1])
                match = re.search(r"\[(\d+)/(\d+)\]", line)
                if match:
                    STATE["done"], STATE["total"] = map(int, match.groups())
        code = proc.wait()
        with LOCK:
            if code == 0:
                STATE["done"] = STATE["total"]
            STATE["status"] = "Completed" if code == 0 else f"Stopped or failed (exit {code}); check log and resume"
    except Exception as exc:
        with LOCK:
            STATE["status"] = str(exc)
    finally:
        with LOCK:
            PROCESS = None
            STATE["running"] = False

class Handler(BaseHTTPRequestHandler):
    def send_json(self, data, code=200):
        body = json.dumps(data).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def valid_host(self):
        return self.headers.get("Host") == f"127.0.0.1:{self.server.server_port}"

    def authorized(self):
        return self.valid_host() and secrets.compare_digest(self.headers.get("X-Local-Token", ""), TOKEN)

    def do_GET(self):
        if not self.valid_host():
            return self.send_json({"error": "Forbidden"}, 403)
        if self.path == "/":
            body = (ROOT / "gui" / "index.html").read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/status" and self.authorized():
            with LOCK:
                result = dict(STATE, lines=list(STATE["lines"]))
            self.send_json(result)
        else:
            self.send_json({"error": "Not found or forbidden"}, 404)

    def do_POST(self):
        if self.path != "/start" or not self.authorized():
            return self.send_json({"error": "Forbidden"}, 403)
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 16384:
                raise ValueError("Invalid request size")
            data = json.loads(self.rfile.read(length))
            for key in ("repository", "destination", "branch"):
                value = data.get(key, "")
                if not isinstance(value, str) or "\x00" in value:
                    raise ValueError("Invalid text field")
                data[key] = value.strip()
            if not re.fullmatch(r"(?:https?://github\.com/)?[\w.-]+/[\w.-]+(?:/tree/[^\s]+)?/?", data["repository"]):
                raise ValueError("Enter a GitHub URL or owner/repo")
            if type(data.get("retries")) is not int or not 1 <= data["retries"] <= 30:
                raise ValueError("Retries must be 1–30")
            if type(data.get("refresh")) is not bool:
                raise ValueError("Invalid refresh setting")
            # Reject switches as field values, even though no command shell is used.
            if any(data[k].startswith("-") for k in ("repository", "branch", "destination")):
                raise ValueError("Values must not begin with a hyphen")
        except (ValueError, TypeError, AttributeError) as exc:
            return self.send_json({"error": str(exc)}, 400)
        with LOCK:
            if STATE["running"]:
                return self.send_json({"error": "Download already running"}, 409)
            STATE.update(running=True, status="Downloading", done=0, total=0, lines=deque(maxlen=400))
        threading.Thread(target=run, args=(data,), daemon=True).start()
        self.send_json({"ok": True})

if __name__ == "__main__":
    if os.name != "nt":
        raise SystemExit("This frontend requires Windows.")
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        url = f"http://127.0.0.1:{server.server_port}/#{TOKEN}"
        print("Open this local URL if your browser does not launch:", url)
        print("Press Ctrl+C to stop. Run again to resume.")
        webbrowser.open(url)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            with LOCK:
                if PROCESS is not None:
                    subprocess.run(["taskkill", "/PID", str(PROCESS.pid), "/T", "/F"],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
