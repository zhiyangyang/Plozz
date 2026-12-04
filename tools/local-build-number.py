#!/usr/bin/env python3
"""Return a monotonically increasing local CFBundleVersion.

Local identities are ``<git commit count>.<build sequence>``. The sequence is
shared by every local build entrypoint and restarts at 1 when HEAD advances, so
successive builds of the same commit remain distinguishable without claiming a
new public release. Distribution lanes pass PLOZZ_BUILD_NUMBER explicitly and
do not call this helper.
"""
from __future__ import annotations

import argparse
import fcntl
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
COUNTER = ".plozz-dev-build"
LOCK = Path(".build") / "local-build-number.lock"


def git_commit_count(root: Path) -> str:
    result = subprocess.run(
        ["git", "rev-list", "--count", "HEAD"],
        cwd=root,
        capture_output=True,
        check=True,
        text=True,
    )
    value = result.stdout.strip()
    if not value.isdigit() or int(value) < 1:
        raise ValueError("git commit count is not a positive integer")
    return value


def next_local_build_number(root: Path, base: str | None = None) -> str:
    """Reserve and return the next local build identity for ``root``."""
    base = base or git_commit_count(root)
    if not base.isdigit() or int(base) < 1:
        raise ValueError("build base is not a positive integer")

    lock_path = root / LOCK
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    counter = root / COUNTER
    with lock_path.open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        sequence = 1
        try:
            stored_base, stored_sequence = counter.read_text().split()
            if stored_base == base and stored_sequence.isdigit():
                sequence = int(stored_sequence) + 1
        except (FileNotFoundError, ValueError):
            pass
        temporary = lock_path.parent / f"{COUNTER}.tmp.{os.getpid()}"
        temporary.write_text(f"{base} {sequence}\n")
        os.replace(temporary, counter)
    return f"{base}.{sequence}"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    args = parser.parse_args()
    try:
        print(next_local_build_number(args.root.resolve()))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"local-build-number: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
