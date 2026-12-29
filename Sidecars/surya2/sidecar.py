"""
Surya 2.5 sidecar for Humanist: reads whole pages.

Separate from Sidecars/layout, which drives Surya 1. Surya 2.5 runs in
llama.cpp's `llama-server`, which this process starts and must stop.

Frames on stdin/stdout: 4-byte big-endian length, then UTF-8 JSON.
Requests may overlap; replies carry the request's id, in any order.

  {"id": 1, "op": "start"}                      -> {"id": 1, "op": "ready"}
  {"id": 2, "op": "page", "image_path": "..."}  -> {"id": 2, "op": "page",
      "image_size": [w, h],
      "blocks": [{"label": "Text", "bbox": [x0, y0, x1, y1],
                  "html": "<p>...</p>", "failed": false}, ...]}
  on failure                                    -> {"id": n, "op": "error",
                                                    "message": "..."}

bbox is in pixels from the top left. Blocks are in reading order.

The process ends when stdin closes, on SIGTERM, or after IDLE_SECONDS
without work, because the model holds several GB of memory.
"""

from __future__ import annotations

import json
import os
import shutil
import signal
import struct
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

IDLE_SECONDS = 180

# Libraries that print must not write into the reply stream.
_replies = os.fdopen(os.dup(1), "wb")
os.dup2(2, 1)

_reply_lock = threading.Lock()
_start_lock = threading.Lock()
_work_lock = threading.Lock()
_in_flight = 0
_images: set[str] = set()
_last_work = time.monotonic()
_manager = None

_state_root = Path(
    os.environ.get("HUMANIST_SURYA2_STATE")
    or Path.home() / "Library/Caches/Humanist/surya-2.5"
)
_state = _state_root / str(os.getpid())


def reply(message: dict) -> None:
    body = json.dumps(message).encode("utf-8")
    with _reply_lock:
        _replies.write(struct.pack(">I", len(body)) + body)
        _replies.flush()


def read_request() -> dict | None:
    header = sys.stdin.buffer.read(4)
    if len(header) < 4:
        return None
    (length,) = struct.unpack(">I", header)
    body = sys.stdin.buffer.read(length)
    return json.loads(body) if len(body) == length else None


# --- The llama.cpp server ----------------------------------------------------


def is_running(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def stop_server(state: Path) -> None:
    """Stop the server recorded in `state`, then forget it."""
    try:
        pid = int(json.loads((state / "llamacpp_server.json").read_text())["pid"])
        # The number may belong to another program by now.
        command = subprocess.run(
            ["ps", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True
        ).stdout
        if "llama-server" in command:
            os.kill(pid, signal.SIGTERM)
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                try:
                    if os.waitpid(pid, os.WNOHANG)[0] == pid:
                        break
                except ChildProcessError:
                    if not is_running(pid):
                        break
                time.sleep(0.05)
            else:
                os.kill(pid, signal.SIGKILL)
    except (OSError, ValueError, KeyError, TypeError):
        pass
    shutil.rmtree(state, ignore_errors=True)


def stop_abandoned_servers() -> None:
    """Servers outlive a sidecar that was force-quit."""
    if not _state_root.is_dir():
        return
    for state in _state_root.iterdir():
        if state.name.isdigit() and not is_running(int(state.name)):
            stop_server(state)


def shut_down(*_: object) -> None:
    stop_server(_state)
    os._exit(0)


def manager():
    """Start the server and load the model on first use."""
    global _manager
    with _start_lock:
        if _manager is None:
            stop_abandoned_servers()
            _state.mkdir(parents=True, exist_ok=True)

            import surya.inference.backends.llamacpp as llamacpp
            import surya.inference.backends.spawn as spawn
            from surya.inference import SuryaInferenceManager

            # Keep the server's record apart from other uses of Surya, so
            # that neither side attaches to or stops the other's server.
            spawn._cache_dir = lambda: _state
            llamacpp._cache_dir = lambda: _state

            started = SuryaInferenceManager(method="llamacpp")
            started.start()
            _manager = started
        return _manager


# --- Reading a page ----------------------------------------------------------


def read_page(path: str) -> dict:
    from bs4 import BeautifulSoup
    from PIL import Image
    from surya.recognition import RecognitionPredictor

    with Image.open(path) as source:
        image = source.convert("RGB")
    page = RecognitionPredictor(manager())([image])[0]
    blocks = []
    for block in sorted(page.blocks, key=lambda b: b.reading_order):
        xs = [point[0] for point in block.polygon]
        ys = [point[1] for point in block.polygon]
        blocks.append({
            "label": block.label,
            "bbox": [min(xs), min(ys), max(xs), max(ys)],
            # Balanced tags, so that the app can read it as XML.
            "html": str(BeautifulSoup(block.html or "", "html.parser")),
            "failed": bool(block.error),
        })
    return {"op": "page", "image_size": list(image.size), "blocks": blocks}


def handle(request: dict) -> None:
    global _in_flight, _last_work
    image = request.get("image_path")
    try:
        if request["op"] == "start":
            manager()
            answer = {"op": "ready"}
        elif request["op"] == "page":
            answer = read_page(request["image_path"])
        else:
            raise ValueError(f"unknown op {request['op']!r}")
    except Exception as error:  # reported to the app, which decides
        answer = {"op": "error", "message": f"{type(error).__name__}: {error}"}
    reply({"id": request["id"], **answer})
    with _work_lock:
        _in_flight -= 1
        _images.discard(image)
        _last_work = time.monotonic()


def stop_when_idle() -> None:
    while True:
        time.sleep(5)
        with _work_lock:
            if _in_flight == 0 and time.monotonic() - _last_work > IDLE_SECONDS:
                shut_down()


def main() -> None:
    global _in_flight
    signal.signal(signal.SIGTERM, shut_down)
    signal.signal(signal.SIGINT, shut_down)
    threading.Thread(target=stop_when_idle, daemon=True).start()
    workers = ThreadPoolExecutor(
        max_workers=int(os.environ.get("SURYA_INFERENCE_PARALLEL") or 1)
    )
    while (request := read_request()) is not None:
        with _work_lock:
            _in_flight += 1
            if "image_path" in request:
                _images.add(request["image_path"])
        workers.submit(handle, request)
    # Humanist deletes its page images itself, unless it was stopped
    # while they were being read.
    with _work_lock:
        for image in _images:
            if Path(image).name.startswith("surya2-"):
                Path(image).unlink(missing_ok=True)
    shut_down()


if __name__ == "__main__":
    main()
