#!/usr/bin/env python3
"""Local build identity sequencing tests."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "local_build_number", ROOT / "tools/local-build-number.py"
)
build_number = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(build_number)


class LocalBuildNumberTests(unittest.TestCase):
    def setUp(self):
        (ROOT / ".build").mkdir(exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(prefix="local-build-number-", dir=ROOT / ".build")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_sequence_increments_for_the_same_commit_and_resets_for_a_new_one(self):
        self.assertEqual(build_number.next_local_build_number(self.root, base="100"), "100.1")
        self.assertEqual(build_number.next_local_build_number(self.root, base="100"), "100.2")
        self.assertEqual((self.root / ".plozz-dev-build").read_text(), "100 2\n")
        self.assertEqual(build_number.next_local_build_number(self.root, base="101"), "101.1")
        self.assertEqual((self.root / ".plozz-dev-build").read_text(), "101 1\n")

    def test_malformed_counter_starts_a_new_sequence(self):
        for counter in ["garbage", "100", "100 nope", "100 0", "999 4 extra"]:
            with self.subTest(counter=counter):
                (self.root / ".plozz-dev-build").write_text(counter)
                self.assertEqual(
                    build_number.next_local_build_number(self.root, base="100"), "100.1"
                )

    def test_counter_is_written_atomically_without_temporary_files(self):
        build_number.next_local_build_number(self.root, base="42")
        self.assertEqual(
            sorted(path.name for path in self.root.iterdir()),
            [".build", ".plozz-dev-build"],
        )
        self.assertEqual(build_number.next_local_build_number(self.root, base="42"), "42.2")

    def test_cli_prints_the_reserved_identity(self):
        repository = self.root / "repository"
        (repository / "tools").mkdir(parents=True)
        shutil.copyfile(
            ROOT / "tools/local-build-number.py",
            repository / "tools/local-build-number.py",
        )
        subprocess.run(["git", "init", "-q"], cwd=repository, check=True)
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com",
                        "commit", "--allow-empty", "-qm", "fixture"], cwd=repository, check=True)
        result = subprocess.run(
            [sys.executable, str(repository / "tools/local-build-number.py")],
            cwd=repository, capture_output=True, text=True, check=True,
        )
        self.assertEqual(result.stdout.strip(), "1.1")
        self.assertEqual((repository / ".plozz-dev-build").read_text(), "1 1\n")
        result = subprocess.run(
            [sys.executable, str(repository / "tools/local-build-number.py")],
            cwd=repository, capture_output=True, text=True, check=True,
        )
        self.assertEqual(result.stdout.strip(), "1.2")


if __name__ == "__main__":
    unittest.main()
