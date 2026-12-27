"""Queue Codex speech notifications across processes using a single worker."""

import fcntl
import json
import os
import sqlite3
import subprocess
import sys
from contextlib import closing
from pathlib import Path


def enqueue(directory: Path, command: list[str], message: str) -> None:
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    with closing(sqlite3.connect(directory / "pending.sqlite3")) as db:
        db.execute(
            "CREATE TABLE IF NOT EXISTS pending "
            "(id INTEGER PRIMARY KEY, command TEXT NOT NULL, message TEXT NOT NULL)"
        )
        with (directory / "worker.lock").open("a") as lock, db:
            db.execute(
                "INSERT INTO pending (command, message) VALUES (?, ?)",
                (json.dumps(command), message),
            )
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return

            # The detached worker inherits ownership before the hook exits.
            lock_fd = lock.fileno()
            subprocess.Popen(
                [sys.executable, __file__, "--worker", str(lock_fd)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
                pass_fds=(lock_fd,),
            )


def drain(directory: Path, lock_fd: int) -> None:
    with closing(sqlite3.connect(directory / "pending.sqlite3")) as db:
        db.execute("PRAGMA secure_delete = ON")
        while True:
            with db:
                db.execute("BEGIN IMMEDIATE")
                job = db.execute(
                    "SELECT id, command, message FROM pending ORDER BY id LIMIT 1"
                ).fetchone()
                if job is None:
                    # Release ownership before allowing an enqueue to proceed.
                    fcntl.flock(lock_fd, fcntl.LOCK_UN)
                    return
                job_id, command, message = job
                db.execute("DELETE FROM pending WHERE id = ?", (job_id,))

            try:
                subprocess.run(
                    json.loads(command), input=message.encode("utf-8"),
                    pass_fds=(lock_fd,), check=False,
                )
            except OSError:
                # A command that cannot start must not hold up later jobs.
                continue


if __name__ == "__main__":
    queue_dir = Path.home() / "Library" / "Caches" / "codex-tts"
    if sys.argv[1] == "--worker":
        drain(queue_dir, int(sys.argv[2]))
    elif "TTS_NOTIFY_COMMAND" in os.environ or os.path.lexists(Path.home() / ".config/tts/notify"):
        subprocess.Popen(
            sys.argv[1:], stdin=sys.stdin.buffer,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    elif model := os.environ.get("TTS_MODEL", "").strip():
        command = [sys.argv[1], f"--model={model}", *sys.argv[2:]]
        enqueue(queue_dir, command, sys.stdin.buffer.read().decode("utf-8"))
    else:
        enqueue(queue_dir, sys.argv[1:], sys.stdin.buffer.read().decode("utf-8"))
