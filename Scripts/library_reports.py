"""Extract the three library reports from a mixed xcresult attachment export."""
import json
from pathlib import Path
import sys


def collect(folder):
    reports = {}
    for test in json.loads((folder / "manifest.json").read_text()):
        for item in test["attachments"]:
            name = item["suggestedHumanReadableName"].split("_")[0].removesuffix(".json")
            if not name.startswith("library-"):
                continue
            report = json.loads((folder / item["exportedFileName"]).read_text())
            size = report["tracks"]
            if name != f"library-{size}" or size in reports:
                raise ValueError(f"Duplicate or mismatched report {name}")
            reports[size] = report
    if sorted(reports) != [10000, 50000, 100000]:
        raise ValueError(f"Expected 10k, 50k and 100k library reports, got {sorted(reports)}")
    return [reports[size] for size in sorted(reports)]


if __name__ == "__main__":
    print(json.dumps(collect(Path(sys.argv[1])), indent=2))
