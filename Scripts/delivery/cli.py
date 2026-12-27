"""Trackfold delivery. Only the explicit upload command contacts Apple for transport."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from Scripts.release import version_settings
from .sign import PLATFORMS, credentials, decode, identities_for
from .store import Store

API_KEYS = ["ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_PRIVATE_KEY_P8_BASE64"]
SIGNING_KEYS = {
    "ios": ["IOS_DISTRIBUTION_P12_BASE64", "IOS_DISTRIBUTION_P12_PASSWORD", "IOS_PROVISION_PROFILE_BASE64"],
    "macos": ["MAC_APP_DISTRIBUTION_P12_BASE64", "MAC_APP_DISTRIBUTION_P12_PASSWORD",
              "MAC_INSTALLER_P12_BASE64", "MAC_INSTALLER_P12_PASSWORD", "MAC_PROVISION_PROFILE_BASE64"],
}


def summary(message):
    print(message, flush=True)
    if os.getenv("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as file:
            print(message + "\n", file=file)


def settings():
    target = os.environ["TARGET"]
    mode = os.environ["MODE"]
    if target not in ("both", *PLATFORMS) or mode not in ("status", "package", "upload"):
        raise ValueError("Invalid mode or platform")
    version, base = version_settings()
    if mode == "upload" and os.getenv("CONFIRM_VERSION") != version:
        raise ValueError(f"Enter {version} in confirm_version for TestFlight upload")
    return mode, list(PLATFORMS) if target == "both" else [target], version, base


def plan():
    mode, targets, version, base = settings()
    names = [name for target in targets for name in SIGNING_KEYS[target]]
    if mode != "package":
        names.extend(API_KEYS)
    missing = [key for key in names if not os.getenv(key)]
    summary(f"### Trackfold {version} · {mode} · {', '.join(targets)}")
    if missing:
        summary("Missing app-store environment secrets — " + ", ".join(f"`{k}`" for k in missing))
        if mode == "status":
            print("::warning::Delivery is not configured. See the run summary.")
            return
        raise ValueError("Configure all required environment secrets before delivery")
    for name in names:
        if name.endswith("_BASE64") and not decode(name):
            raise ValueError(f"Empty {name}")
    for target in targets:
        with credentials(target, ci=True) as (profile, chain):
            identities_for(profile, target, chain)
        summary(f"{target} signing identity and profile matched.")
    build = base + int(os.environ["GITHUB_RUN_NUMBER"])
    if mode != "package":
        highest = Store().highest(targets)
        build = max(build, highest + 1)
        summary(f"Highest existing Apple build or upload receipt — {highest}")
    summary(f"Planned build **{build}**.")
    with open(os.environ["GITHUB_OUTPUT"], "a") as file:
        print(f"build={build}", file=file)


def transport(target, artifact):
    key_id = os.environ["ASC_KEY_ID"]
    if not re.fullmatch(r"[A-Za-z0-9]+", key_id):
        raise ValueError("Invalid API key ID")
    with tempfile.TemporaryDirectory() as temp:
        keys = Path(temp) / "private_keys"
        keys.mkdir(mode=0o700)
        key = keys / f"AuthKey_{key_id}.p8"
        key.write_bytes(decode("ASC_PRIVATE_KEY_P8_BASE64"))
        key.chmod(0o600)
        env = {k: v for k, v in os.environ.items() if not k.startswith(("ASC_", "GH_"))}
        result = subprocess.run(["xcrun", "altool", "--upload-app", "-f", artifact.resolve(),
                                 "-t", target, "--apiKey", key_id, "--apiIssuer", os.environ["ASC_ISSUER_ID"]],
                                cwd=temp, env=env, capture_output=True)
        if result.returncode:
            codes = re.findall(rb"(?:ITMS|STATE_ERROR)-[0-9]+", result.stdout + result.stderr)
            raise RuntimeError(f"Transport failed for {target} {b', '.join(codes).decode()}. "
                               "Inspect App Store Connect before retrying.")


def upload():
    mode, targets, version, _ = settings()
    if (mode != "upload" or os.getenv("GITHUB_REPOSITORY") != "panandafog/MediaPlayer" or
            os.getenv("GITHUB_REF") != "refs/heads/master" or os.getenv("GITHUB_EVENT_NAME") != "workflow_dispatch"):
        raise ValueError("Only manual uploads from Trackfold master are allowed")
    build = int(os.environ["BUILD_NUMBER"])
    folder = Path(os.environ["RUNNER_TEMP"]) / "packages"
    artifacts = {}
    for target in targets:
        pattern = "export/*.ipa" if target == "ios" else "*.pkg"
        artifact, = (folder / target).glob(pattern)
        artifacts[target] = artifact
    store = Store()
    if build <= store.highest(targets):
        raise ValueError("Build number already used. Check Apple receipts before starting another run.")
    summary(f"### Trackfold {version} ({build})")
    for target, artifact in artifacts.items():
        transport(target, artifact)
        summary(f"{target} transport completed. Waiting for Apple processing.")
    for target in targets:
        store.wait_valid(target, version, build)
        summary(f"**{target} VALID** · [TestFlight](https://appstoreconnect.apple.com/apps/{store.app}/testflight)")


if __name__ == "__main__":
    if sys.argv[1:] == ["plan"]:
        plan()
    elif sys.argv[1:] == ["upload"]:
        upload()
    else:
        sys.exit("Use plan or upload")
