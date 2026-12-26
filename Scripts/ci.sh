#!/bin/bash
# Run from the project root. Keep output separate from DerivedData for upload.
set -euo pipefail

task=${1:?expected build or test}
platform=${2:?expected iOS or macOS}
work=${CI_WORK_DIR:-"$PWD/DerivedData/$task-$platform"}
mkdir -p "$work/results"
results=$(mktemp -d "$work/results/run.XXXXXX")
common=(-project MediaPlayer.xcodeproj -scheme MediaPlayer -onlyUsePackageVersionsFromResolvedFile
        -derivedDataPath "$work/DerivedData" CODE_SIGNING_ALLOWED=NO)

case "$platform" in
    macOS|iOS) ;;
    *) echo "Unsupported platform $platform" >&2; exit 1 ;;
esac

build() {
    local archive="$work/Trackfold.xcarchive"
    local settings=(-archivePath "$archive") check=(verify "$platform" "$archive")
    if [[ -n "${RELEASE_BUILD:-}" ]]; then
        [[ "$RELEASE_BUILD" =~ ^[1-9][0-9]*$ ]] || exit 1
        settings+=("CURRENT_PROJECT_VERSION=$RELEASE_BUILD")
        check+=(--build "$RELEASE_BUILD")
    fi
    xcodebuild "${common[@]}" -destination "generic/platform=$platform" -configuration Debug build
    xcodebuild "${common[@]}" -destination "generic/platform=$platform" -configuration Release \
        "${settings[@]}" archive
    python3 Scripts/release.py "${check[@]}"
}

unit_tests() {
    local destination=platform=macOS
    local bundle="$results/Trackfold.xcresult"
    if [[ "$platform" == iOS ]]; then
        destination=${TEST_DESTINATION:-$(python3 Scripts/test-simulator.py)}
    elif [[ "${LARGE_LIBRARY:-false}" == true ]]; then
        export TEST_RUNNER_TRACKFOLD_LIBRARY_BENCHMARK=1
    fi
    xcodebuild "${common[@]}" -configuration Debug -destination "$destination" \
        -resultBundlePath "$bundle" -parallel-testing-enabled NO -only-testing:MediaPlayerTests test
    if [[ "$platform" == iOS ]]; then return; fi

    if [[ "${LARGE_LIBRARY:-false}" == true ]]; then
        xcrun xcresulttool export attachments --path "$bundle" --output-path "$results/library" --filter 'library-*'
        python3 - "$results/library" <<'PY'
import json
from pathlib import Path
import sys

folder = Path(sys.argv[1])
reports = [json.loads((folder / item["exportedFileName"]).read_text())
           for test in json.loads((folder / "manifest.json").read_text())
           for item in test["attachments"]]
if sorted(report["tracks"] for report in reports) != [10000, 50000, 100000]:
    sys.exit("Missing library benchmark results")
print(json.dumps(reports, indent=2))
PY
    fi

    local edits="$work/${results##*/}-edits"
    python3 -m venv "$work/verifier"
    "$work/verifier/bin/python" -m pip install -r Scripts/tag-editor-fixtures-requirements.txt
    xcrun xcresulttool export attachments --path "$bundle" --output-path "$edits" --filter 'trackfold-*'
    "$work/verifier/bin/python" Scripts/verify-tag-editor.py "$edits"
    python3 Scripts/benchmark-tag-editor.py --sizes 1000 --check \
        --derived-data "$work/DerivedData" --report "$results/tag-editor.json"
    if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
        {
            echo '### Tag Editor benchmark'
            echo '~~~json'
            cat "$results/tag-editor.json"
            echo '~~~'
        } >> "$GITHUB_STEP_SUMMARY"
    fi
}

case "$task" in
    build) build ;;
    test) unit_tests ;;
    *) echo "Unsupported task $task" >&2; exit 1 ;;
esac 2>&1 | tee "$results/$task.log"
