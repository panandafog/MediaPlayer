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

GitHub Releases contain source and release notes. The separate [TestFlight workflow](https://github.com/panandafog/MediaPlayer/actions/workflows/testflight.yml) handles Apple distribution. Build and Release have no Apple credentials.

## Deliver to TestFlight

Run **Actions → TestFlight → Run workflow** on `master`. Select `both`, `ios` or `macos`. Pushes, pull requests, tags and scheduled builds never start delivery.

| Mode | What happens |
| --- | --- |
| `status` (default) | Lists missing secret names in the summary. With all inputs present it checks signing profiles, certificates, Apple access and build inventory. A warning about missing secrets means setup is incomplete even if the status job succeeds. |
| `package` | Checks signing, runs the full Build workflow and verifies signed IPA or PKG exports on the runner. No API key is required. No package is sent to Apple or saved as a public artifact. |
| `upload` | Requires `confirm_version` to equal the marketing version from [Version.xcconfig](../Version.xcconfig). Runs all checks and signs every selected package before transport. Checks the head of master and Apple's build inventory again, then uploads and waits for each build to become `VALID`. |

For uploading, both platforms use the larger of the local baseline plus the TestFlight run number and one above the highest existing build or pending upload on the selected platforms. This workflow has its own counter, independent of GitHub Release. Read the actual build number from the run summary.

After a timeout or partial upload, check the exact build in App Store Connect before retrying. If only one platform is missing, start a new run for that platform. The workflow never deletes Apple records. Processing can take up to 45 minutes per platform before the job reports an unconfirmed result. Test group assignment, export compliance, review submission and public release remain manual. The macOS package targets the Mac App Store. Direct distribution via Developer ID and notarization is outside this workflow.

### One-time setup

Use the Apple team `3HG9ZBM8AV` and the explicit bundle ID `com.panandafog.MediaPlayer` for both platforms. Ensure the app and selected platforms exist in App Store Connect. Create separate App Store Connect distribution profiles for iOS and Mac, selecting the certificate whose private key is in the corresponding P12. A certificate with the same team and display name can still have a different fingerprint. If the check reports a mismatch, regenerate the profile with the chosen certificate or provide the matching P12. No certificate revocation is required.

Configure the [app-store environment](https://github.com/panandafog/MediaPlayer/settings/environments) to allow deployments only from the `master` branch. Put the credentials in **Environment secrets**. Keep signing material outside the checkout. The workflow uses a temporary keychain, removes its profiles and limits API key files to the transport step.

| Secret | Value |
| --- | --- |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | Team API key ID and issuer ID with access to Trackfold builds and uploads |
| `ASC_PRIVATE_KEY_P8_BASE64` | Base64 of the original App Store Connect P8 |
| `IOS_DISTRIBUTION_P12_BASE64`, `IOS_DISTRIBUTION_P12_PASSWORD` | iOS distribution certificate and private key as Base64 P12, plus the export password |
| `IOS_PROVISION_PROFILE_BASE64` | Base64 of the iOS distribution profile |
| `MAC_APP_DISTRIBUTION_P12_BASE64`, `MAC_APP_DISTRIBUTION_P12_PASSWORD` | Mac app distribution certificate and private key as Base64 P12, plus the export password |
| `MAC_INSTALLER_P12_BASE64`, `MAC_INSTALLER_P12_PASSWORD` | Mac Installer Distribution certificate and private key as Base64 P12, plus the export password |
| `MAC_PROVISION_PROFILE_BASE64` | Base64 of the Mac App Store profile |

A shared Apple Distribution P12 works for both application identities when both profiles include it. The Mac installer needs a separate identity. Use single-line Base64 for files and raw text for passwords and identifiers. To avoid exposing values in terminal history, pipe each encoded file to GitHub CLI and use the interactive prompt for text secrets. For example, on macOS, with a matching iOS profile stored outside the repository, run

```sh
base64 -i /path/to/Trackfold.mobileprovision | tr -d '\n' | gh secret set IOS_PROVISION_PROFILE_BASE64 --env app-store -R panandafog/MediaPlayer
gh secret set IOS_DISTRIBUTION_P12_PASSWORD --env app-store -R panandafog/MediaPlayer
```

Start with `status` and read the summary, then use `package` to verify signing. Choose `upload` only when ready to send the builds to Apple.

### Local package check

On a Mac with matching identities and profiles installed in Xcode, use a fresh output directory and a positive test build number. This command uses the local keychain and does not upload anything.

```sh
python3 -m Scripts.delivery.sign both --build 11 --out "$(mktemp -d)"
```
