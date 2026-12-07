"""Send completed WAVs to a single macOS playback process."""

from hashlib import sha256
import os
from pathlib import Path
import platform
import subprocess
import sys
from tempfile import TemporaryDirectory


class WavPlaybackQueue:
    def __init__(self, directory: Path):
        self._process = subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve())],
            cwd=directory,
            stdin=subprocess.PIPE,
            bufsize=0,
        )
        self._input = self._process.stdin

    def __enter__(self):
        return self

    def __exit__(self, *_exc):
        if self._process.poll() is None:
            self._process.terminate()
            self._process.wait()
        self._input.close()

    def enqueue(self, path: Path):
        self._input.write(f"{path.name}\n".encode("utf-8"))

    def finish(self):
        self._input.close()
        status = self._process.wait()
        if status:
            raise RuntimeError(f"TTS playback failed (exit {status})")


def run_player():
    source = Path(__file__).resolve().with_name("tts-audio-player.swift")
    version = sha256(source.read_bytes()).hexdigest()[:16]
    cache = Path.home() / "Library" / "Caches" / "tts-say"
    player = cache / f"audio-player-{platform.machine()}-{version}"
    if not player.is_file():
        cache.mkdir(mode=0o700, parents=True, exist_ok=True)
        with TemporaryDirectory(dir=cache) as directory:
            binary = Path(directory) / "audio-player"
            subprocess.run(
                ["/usr/bin/swiftc", "-suppress-warnings", str(source), "-o", str(binary)],
                stdin=subprocess.DEVNULL,
                check=True,
            )
            binary.replace(player)
    os.execv(player, [str(player)])


if __name__ == "__main__":
    try:
        run_player()
    except (OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"tts-audio-player: {error}")
