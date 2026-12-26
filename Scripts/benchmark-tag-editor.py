#!/usr/bin/env python3
"""Time cold scan, incremental refresh and identical-file search on real MP3 files."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def benchmark(size, derived_data):
    with tempfile.TemporaryDirectory(prefix="trackfold-scale-") as directory:
        work = Path(directory)
        library = work / "library"
        result = work / "benchmark.xcresult"
        exported = work / "attachments"
        subprocess.run([sys.executable, str(ROOT / "Scripts/generate-tag-editor-library.py"),
                        "--tracks", str(size), "--output", str(library)], check=True)
        env = dict(os.environ, TEST_RUNNER_TRACKFOLD_BENCHMARK=str(library))
        subprocess.run(["xcodebuild", "-project", "MediaPlayer.xcodeproj", "-scheme", "MediaPlayer",
                        "-configuration", "Debug", "-destination", "platform=macOS", "-quiet",
                        "-derivedDataPath", str(derived_data), "CODE_SIGNING_ALLOWED=NO",
                        "-parallel-testing-enabled", "NO",
                        "-only-testing:MediaPlayerTests/TagEditorBenchmarkTests",
                        "-resultBundlePath", str(result), "test"], env=env, cwd=ROOT, check=True)
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
                        "--output-path", str(exported), "--filter", "scale-report*"], check=True)
        files = [exported / item["exportedFileName"] for test in json.loads((exported / "manifest.json").read_text())
                 for item in test["attachments"]]
        if len(files) != 1:
            raise RuntimeError("Expected one benchmark report. Check TEST_RUNNER_TRACKFOLD_BENCHMARK forwarding.")
        data = json.loads(files[0].read_text())
        if data["tracks"] != size:
            raise RuntimeError("Benchmark ran on the wrong library")
        return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sizes", nargs="+", type=int, default=[1000, 10000, 100000])
    parser.add_argument("--derived-data", type=Path, default=Path(tempfile.gettempdir()) / "TrackfoldBenchmarks")
    parser.add_argument("--report", type=Path, help="Write machine-readable results")
    parser.add_argument("--check", action="store_true", help="Enforce the CI budget for local high-resolution volumes")
    args = parser.parse_args()
    reports = []
    for size in args.sizes:
        data = benchmark(size, args.derived_data.resolve())
        reports.append(data)
        print(json.dumps(data, sort_keys=True), flush=True)
        if args.report:
            args.report.write_text(json.dumps(reports, indent=2) + "\n")
        if args.check:
            if data["reused"] < 0.99 * size:
                raise SystemExit("Fewer than 99% of unchanged files were reused")
            if data["refreshSeconds"] > max(0.5, data["coldSeconds"] * 0.6):
                raise SystemExit("Incremental refresh exceeded the CI time budget")
            if data["peakRSSMiB"] > 512 + size * 0.01:
                raise SystemExit("Peak test-host memory exceeded the CI budget")


if __name__ == "__main__":
    main()
