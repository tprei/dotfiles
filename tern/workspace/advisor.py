#!/usr/bin/env python3

import os
import subprocess
import sys
import tempfile

OVERLAY = "advisor:\n  enabled: false\n"
SYSTEM_PROMPT = (
    "You are a detached reviewer giving a second opinion. Use only the text you are "
    "given; you have no tools and no project context. Be concise and concrete, and say "
    "plainly when the input is not enough to judge."
)
REVIEW_PROMPT = "Review the quoted text and answer the question above."


def fail(message: str) -> int:
    print(f"advisor: {message}", file=sys.stderr)
    return 1


def main() -> int:
    model, system_prompt, user_prompt = "@advisor", SYSTEM_PROMPT, REVIEW_PROMPT
    if len(sys.argv) == 4:
        model, system_prompt, user_prompt = sys.argv[1:]
    elif len(sys.argv) != 1:
        print("usage: advisor.py [MODEL SYSTEM_PROMPT USER_PROMPT]", file=sys.stderr)
        return 2
    with tempfile.TemporaryDirectory() as tmp:
        root = os.path.abspath(tmp)
        config = os.path.join(root, "overlay.yml")
        with open(config, "w", encoding="utf-8") as fh:
            fh.write(OVERLAY)
        argv = [
            "omp",
            "-p",
            "--model",
            model,
            "--no-session",
            "--no-tools",
            "--no-context-files",
            "--no-rules",
            "--no-skills",
            "--no-extensions",
            "--no-title",
            "--cwd",
            root,
            "--config",
            config,
            "--max-time",
            "2m",
            "--system-prompt",
            system_prompt,
            user_prompt,
        ]
        try:
            proc = subprocess.run(argv, cwd=root, timeout=130, check=False)
        except subprocess.TimeoutExpired:
            return fail("advisor timed out")
        except FileNotFoundError:
            return fail("omp is not on PATH; install the OMP CLI on this host")
        except OSError as e:
            return fail(f"cannot run omp: {e.strerror or e}")
    return proc.returncode


if __name__ == "__main__":
    sys.exit(main())
