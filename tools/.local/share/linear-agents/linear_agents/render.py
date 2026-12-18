from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path

WHISPER_CLI = Path("/opt/whisper.cpp/bin/whisper-cli")
FFMPEG = "ffmpeg"
TRANSCRIBE_TIMEOUT_S = 300
AUDIO_MAX_SECONDS = 600
AUDIO_SUFFIXES = frozenset({".m4a", ".mp3", ".wav", ".ogg", ".webm", ".caf"})


class TranscribeError(Exception):
    """Audio could not be transcribed."""


def transcribe(path: Path, model: Path, *, whisper: Path = WHISPER_CLI, ffmpeg: str = FFMPEG) -> str:
    with tempfile.TemporaryDirectory() as scratch:
        wav = Path(scratch) / "audio.wav"
        _run(
            [
                ffmpeg,
                "-nostdin",
                "-loglevel",
                "error",
                "-y",
                "-i",
                str(path),
                "-t",
                str(AUDIO_MAX_SECONDS),
                "-ar",
                "16000",
                "-ac",
                "1",
                "-c:a",
                "pcm_s16le",
                str(wav),
            ]
        )
        text = _run([str(whisper), "-m", str(model), "-f", str(wav), "-l", "auto", "-nt", "-np"])
    return text.strip()


def _run(argv: list[str]) -> str:
    try:
        done = subprocess.run(argv, capture_output=True, text=True, check=False, timeout=TRANSCRIBE_TIMEOUT_S)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise TranscribeError(f"{argv[0]}: {error}") from error
    if done.returncode != 0:
        raise TranscribeError(f"{argv[0]} exited {done.returncode}: {done.stderr.strip()[-300:]}")
    return done.stdout
