"""Offline release planning and validation of Trackfold archives."""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess


ROOT = Path(__file__).resolve().parents[1]
VERSION = re.compile(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)")


def version_settings(path=ROOT / "Version.xcconfig"):
    settings = {}
    for line in path.read_text().splitlines():
        line = line.partition("//")[0].strip()
        if not line:
            continue
        key, _, value = line.partition("=")
        if key.strip() in settings:
            raise ValueError(f"Duplicate setting {key}")
        settings[key.strip()] = value.strip()
    version = settings.get("MARKETING_VERSION", "")
    base = settings.get("CURRENT_PROJECT_VERSION", "")
    if not VERSION.fullmatch(version) or not re.fullmatch(r"[1-9][0-9]*", base):
        raise ValueError("Expected X.Y.Z and a positive build number in Version.xcconfig")
    return version, int(base)


def latest_version(version, tags):
    def parts(value):
        return tuple(map(int, value.split(".")))

    previous = max((tag[1:] for tag in tags if tag.startswith("v") and VERSION.fullmatch(tag[1:])),
                   key=parts, default=None)
    if previous and parts(version) <= parts(previous):
        raise ValueError(f"Increase MARKETING_VERSION above {previous} before releasing")
    return f"v{previous}" if previous else None


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def plan(args):
    version, base = version_settings()
    if args.run_number < 1:
        raise ValueError("Expected a positive workflow run number")
    build = base + args.run_number
    previous = latest_version(version, git("tag", "--list").splitlines())
    if previous:
        git("merge-base", "--is-ancestor", previous, "HEAD")
    revision = f"{previous}..HEAD" if previous else "HEAD"
    changes = git("log", "--no-merges", "--format=- %s (%h)", revision)
    if not changes:
        raise ValueError("No changes to release")
    notes = (f"## Trackfold {version} (build {build})\n\n"
             f"Source revision `{git('rev-parse', 'HEAD')}`\n\n"
             f"### Changes{f' since {previous}' if previous else ''}\n\n{changes}\n")
    args.notes.write_text(notes)
    print(f"tag=v{version}\nbuild={build}")


def verify(archive, platform, build=None):
    verify_bundle(archive / "Products/Applications/Trackfold.app", platform, build)


def verify_bundle(app, platform, build):
    version, base = version_settings()
    mac = platform == "macOS"
    contents = app / "Contents" if mac else app
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    expected = {
        "CFBundleIdentifier": "com.panandafog.MediaPlayer",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": str(base if build is None else build),
        "CFBundleExecutable": "Trackfold",
        "DTPlatformName": "macosx" if mac else "iphoneos",
    }
    for key, value in expected.items():
        if info.get(key) != value:
            raise ValueError(f"{key} expected {value}, got {info.get(key)}")
    executable = contents / "MacOS/Trackfold" if mac else contents / "Trackfold"
    if not executable.is_file() or not executable.stat().st_size:
        raise ValueError("Missing Trackfold executable")
    if not info.get("NSAppleMusicUsageDescription", "").strip():
        raise ValueError("Missing Apple Music permission description")
    if not mac and "audio" not in info.get("UIBackgroundModes", []):
        raise ValueError("Missing iOS background audio mode")
    print(f"{platform} Trackfold {version} ({info['CFBundleVersion']}) verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    prepare = commands.add_parser("plan")
    prepare.add_argument("--run-number", type=int, required=True)
    prepare.add_argument("--notes", type=Path, required=True)
    check = commands.add_parser("verify")
    check.add_argument("platform", choices=["iOS", "macOS"])
    check.add_argument("archive", type=Path)
    check.add_argument("--build", type=int)
    args = parser.parse_args()
    if args.command == "plan":
        plan(args)
    else:
        verify(args.archive, args.platform, args.build)


if __name__ == "__main__":
    main()
