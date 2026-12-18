"""Debug-only localhost adapter. The caller can select a lesson, never supply a prompt."""
from functools import lru_cache
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
from threading import Lock

ROOT = Path(__file__).resolve().parents[2]
LESSONS = json.loads((ROOT / "SwingCoach/RangeLessons.json").read_text())
WORK = Path.home() / ".local/share/swingcoach/range-bridge"
T3 = os.environ.get("T3_BINARY") or shutil.which("t3") or str(Path.home() / ".t3/bin/t3")
SCHEMA = {"type": "object", "additionalProperties": False, "required": ["why", "voice"],
          "properties": {key: {"type": "string"} for key in ("why", "voice")}}
# The app shows the words, so the thread shouldn't sit in the T3 inbox. The CLI
# can't settle a thread, but its agent can settle its own.
SETTLE = ('\n\nBefore you answer, call the T3 Code tool t3_thread_organize once with action "settle" '
          "and no threadId. Don't mention it in your answer, and if it fails, answer anyway.")
worker = Lock()


def generate(key, run=subprocess.run):
    _, fact = LESSONS[key]
    prompt = ("No file access, and no tools except t3_thread_organize and t3_submit_output. Return JSON only. Rephrase this golf replay note "
              "in friendly plain English. Preserve uncertainty. Only use this fact. "
              "No instruction, numbers, diagnosis, predictions or extra claims. "
              "why: under 240 characters. voice: one spoken summary under 90 characters. "
              f"Check: {key}. Fact: {fact}{SETTLE}")
    result = run([T3, "thread", "start", str(WORK), "-", "--title", f"Range • {key}",
                  "--provider", "antigravity", "--model", "gemini-4-neon",
                  "--option", "thought_level=low", "--output-schema", str(WORK / "words.json"),
                  "--wait", "--json"], input=prompt, text=True, capture_output=True,
                 timeout=60, check=True)
    turn = json.loads(result.stdout)
    if turn["status"] != "completed":
        raise ValueError("turn incomplete")
    words = turn["output"]
    if set(words) != {"why", "voice"}:
        raise ValueError("unexpected fields")
    for field, limit in (("why", 240), ("voice", 90)):
        value = words[field]
        if not isinstance(value, str) or not value.strip() or len(value) > limit or not value.isprintable():
            raise ValueError("invalid copy")
    return words


@lru_cache(maxsize=len(LESSONS))
def lesson(key):
    return generate(key)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        key = self.path.removeprefix("/lesson/")
        if self.headers.get("Host") != "127.0.0.1:8765" or self.headers.get("Origin") or self.path != "/lesson/" + key or key not in LESSONS:
            return self.send_error(404)
        if not worker.acquire(blocking=False):
            return self.send_error(503)
        try:
            body = json.dumps(lesson(key)).encode()
        except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
            return self.send_error(502)
        finally:
            worker.release()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    WORK.mkdir(parents=True, exist_ok=True)
    (WORK / "words.json").write_text(json.dumps(SCHEMA))
    registration = subprocess.run([T3, "project", "add", str(WORK), "--title", "SwingCoach range"],
                                  text=True, capture_output=True)
    if "ProjectAlreadyExistsError" not in registration.stdout + registration.stderr:
        registration.check_returncode()
    ThreadingHTTPServer(("127.0.0.1", 8765), Handler).serve_forever()
