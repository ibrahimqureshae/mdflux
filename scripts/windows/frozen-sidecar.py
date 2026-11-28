"""Entry point for the Windows Full PyInstaller bundle."""

import importlib
import sys
from pathlib import Path


def main() -> None:
    for stream in (sys.stdin, sys.stdout, sys.stderr):
        if stream is not None:
            stream.reconfigure(encoding="utf-8")

    if len(sys.argv) != 2:
        raise SystemExit("Expected an MDFlux sidecar command")
    argument = sys.argv[1]
    if argument == "--version":
        importlib.import_module("markitdown")
        print(sys.version.split()[0])
        return
    if argument == "--check-imports":
        for module in (
            "markitdown", "openai", "httpx", "rapidocr", "onnxruntime",
            "pypdfium2", "faster_whisper", "ctranslate2",
        ):
            importlib.import_module(module)
        return

    script = Path(argument).name
    if script == "main.py":
        from main import main as run
    elif script == "worker.py":
        from worker import main as run
    elif script == "ocr_worker.py":
        from ocr_worker import main as run
    elif script == "audio_worker.py":
        from audio_worker import main as run
    else:
        raise SystemExit(f"Unsupported MDFlux sidecar command: {script}")
    run()


if __name__ == "__main__":
    main()
