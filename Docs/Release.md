# Trackfold CI and releases

## Checks

[Build](https://github.com/panandafog/MediaPlayer/actions/workflows/build.yml) runs on pushes to `master`, `main`, `dev` and `feature/**`, on pull requests into the three integration branches and on manual dispatch. New pushes supersede previous checks on the same ref. The macOS 26 runners use Xcode 26.6. Update `DEVELOPER_DIR` in the workflow when changing toolchains.

- Each platform builds Debug and archives Release with signing disabled. Archive checks cover the app executable, identifier, platform, version, build, Music library purpose string and iOS background audio.
- Unit tests run on macOS and an iOS simulator. UI tests are excluded. The macOS job verifies edited audio with Mutagen and checks the incremental scan budget on 1,000 files.
- At 01:23 UTC every day, during release checks, or with the manual `large_library` option, macOS also checks 10k, 50k and 100k synthetic MusicKit tracks. All three reports must be present.
- Download logs, test result bundles and JSON benchmark reports from the Actions run for seven days. Unsigned archives stay on the runner.

Run individual jobs from the repository root with Xcode, Python 3 and ShellCheck installed.

```sh
python3 -B -m unittest discover -s Tests -v
shellcheck Scripts/ci.sh
bash Scripts/ci.sh build iOS
bash Scripts/ci.sh build macOS
bash Scripts/ci.sh test iOS
LARGE_LIBRARY=true bash Scripts/ci.sh test macOS
```

Local results go to `DerivedData/<task>-<platform>/results`. To choose an existing simulator set `TEST_DESTINATION` to `platform=iOS Simulator,id=<UDID>`. Only the CI preparation step installs a missing simulator runtime or creates a device.

## Prepare a GitHub release

1. Set `MARKETING_VERSION` in [Version.xcconfig](../Version.xcconfig) to a stable `X.Y.Z` greater than all existing stable `vX.Y.Z` tags. Merge the changes into `master`. Keep `CURRENT_PROJECT_VERSION` as a fixed local baseline.
2. Open [Release](https://github.com/panandafog/MediaPlayer/actions/workflows/release.yml), select `master` and run `preview`. Inspect the proposed tag, commit, changelog and all checks. The notes are also available as an artifact for 14 days. Preview has read-only repository access.
3. When ready to make the source public as a GitHub Release, run `publish` on the same revision and enter the exact tag in `confirm_tag`. It regenerates notes, repeats all checks and publishes only if the tested commit still heads `master` and the tag is available. Only the final job has write access. If the branch moved, review a fresh preview.

Both archives in a Release run use the baseline plus the Release workflow run number. Each new run, including preview, gets a new number. Retrying jobs in the same run keeps its number. This counter is local to GitHub Actions. Check App Store Connect build history before enabling Apple distribution.

To preview the notes offline in a checkout with full history and tags, run
`python3 Scripts/release.py plan --run-number 1 --notes /tmp/trackfold-notes.md`.
The first release lists all non-merge commits. Later releases start after the previous stable tag.

GitHub Releases contain source and release notes. Signing, TestFlight, App Store submission and macOS notarization require separate distribution setup. No Apple credentials are used by these workflows.
