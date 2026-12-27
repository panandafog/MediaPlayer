"""Build App Store packages using installed identities or a disposable CI keychain."""
import argparse
import base64
from contextlib import contextmanager, ExitStack
from datetime import datetime, timezone
import hashlib
import os
from pathlib import Path
import plistlib
import re
import secrets
import subprocess
import tempfile
import uuid

from Scripts.release import ROOT, verify_bundle

TEAM = "3HG9ZBM8AV"
BUNDLE = "com.panandafog.MediaPlayer"
APP_ID = f"{TEAM}.{BUNDLE}"
PROFILES = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
PLATFORMS = {"ios": "iOS", "macos": "macOS"}
INSTALLER = "3rd Party Mac Developer Installer:"


def run(*args, sensitive=False):
    # Never inherit the workflow secret variables in Xcode, SwiftPM or child tools.
    env = {k: v for k, v in os.environ.items() if not k.startswith(("IOS_", "MAC_", "ASC_"))}
    result = subprocess.run(args, cwd=ROOT, env=env, capture_output=True)
    if result.returncode:
        diagnostic = "" if sensitive else (result.stdout + result.stderr).decode(errors="replace")[-2400:]
        raise RuntimeError(f"{args[0]} {args[1]} failed ({result.returncode}) {diagnostic}")
    return result.stdout


def check_profile(profile, platform):
    expires = profile["ExpirationDate"].replace(tzinfo=timezone.utc)
    ent = profile["Entitlements"]
    identifier = ent.get("application-identifier") or ent.get("com.apple.application-identifier")
    if (expires <= datetime.now(timezone.utc) or identifier != APP_ID or
            TEAM not in profile["TeamIdentifier"] or
            ("iOS" if platform == "ios" else "OSX") not in profile["Platform"] or
            profile.get("ProvisionedDevices") or profile.get("ProvisionsAllDevices") or
            ent.get("get-task-allow") or ent.get("com.apple.security.get-task-allow")):
        raise ValueError(f"Expected valid {platform} App Store distribution profile for {APP_ID}")
    uuid.UUID(profile["UUID"])


def read_profile(path):
    return plistlib.loads(run("security", "cms", "-D", "-i", path, sensitive=True))


def select_identity(profile, platform, identities):
    # security find-identity identifies a certificate by its SHA-1 fingerprint.
    allowed = {hashlib.sha1(cert).hexdigest().upper() for cert in profile["DeveloperCertificates"]}
    prefixes = ("Apple Distribution:", "iPhone Distribution:" if platform == "ios"
                else "3rd Party Mac Developer Application:")
    apps = [sha for sha, name in identities if sha.upper() in allowed and name.startswith(prefixes)
            and name.endswith(f"({TEAM})")]
    installers = [name for _, name in identities if name.startswith(INSTALLER) and name.endswith(f"({TEAM})")]
    if len(apps) != 1:
        raise ValueError(f"{platform} profile must include exactly one available distribution identity. "
                         "Regenerate the App Store profile with the installed Apple Distribution certificate.")
    if platform == "macos" and len(installers) != 1:
        raise ValueError("Expected one Mac Installer Distribution identity for this team")
    return apps[0], installers[0] if platform == "macos" else None


def installed_profile(platform):
    candidates = []
    for path in PROFILES.glob("*provision*"):
        try:
            profile = read_profile(path)
            check_profile(profile, platform)
            candidates.append(profile)
        except (RuntimeError, ValueError, KeyError, plistlib.InvalidFileException):
            continue
    if not candidates:
        raise ValueError(f"No matching {platform} App Store profile installed")
    return max(candidates, key=lambda p: p["ExpirationDate"])


def decode(name):
    try:
        return base64.b64decode(os.environ[name], validate=True)
    except (ValueError, KeyError):
        raise ValueError(f"Missing or invalid base64 for {name}") from None


@contextmanager
def credentials(platform, ci):
    if not ci:
        yield installed_profile(platform), None
        return

    with tempfile.TemporaryDirectory() as temp, ExitStack() as cleanup:
        work = Path(temp)
        chain = work / "trackfold.keychain-db"
        password = secrets.token_urlsafe(32)
        old = re.findall(r'"([^"\n]+)"', run("security", "list-keychains", "-d", "user").decode())
        run("security", "create-keychain", "-p", password, chain, sensitive=True)
        cleanup.callback(run, "security", "delete-keychain", chain)
        cleanup.callback(run, "security", "list-keychains", "-d", "user", "-s", *old)
        run("security", "set-keychain-settings", "-lut", "7200", chain)
        run("security", "unlock-keychain", "-p", password, chain, sensitive=True)
        run("security", "list-keychains", "-d", "user", "-s", chain, *old)
        prefixes = ["IOS_DISTRIBUTION"] if platform == "ios" else ["MAC_APP_DISTRIBUTION", "MAC_INSTALLER"]
        for prefix in prefixes:
            p12 = work / f"{prefix}.p12"
            p12.write_bytes(decode(prefix + "_P12_BASE64"))
            tool = "/usr/bin/productbuild" if prefix == "MAC_INSTALLER" else "/usr/bin/codesign"
            run("security", "import", p12, "-P", os.environ[prefix + "_P12_PASSWORD"],
                "-k", chain, "-T", tool, "-T", "/usr/bin/security", sensitive=True)
        run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:",
            "-k", password, chain, sensitive=True)
        source = work / "profile"
        source.write_bytes(decode(("IOS" if platform == "ios" else "MAC") + "_PROVISION_PROFILE_BASE64"))
        profile = read_profile(source)
        check_profile(profile, platform)
        PROFILES.mkdir(parents=True, exist_ok=True)
        dest = PROFILES / (profile["UUID"] + (".mobileprovision" if platform == "ios" else ".provisionprofile"))
        with dest.open("xb") as file:
            cleanup.callback(dest.unlink, missing_ok=True)
            file.write(source.read_bytes())
        yield profile, chain


def identities_for(profile, platform, chain):
    listing = run("security", "find-identity", "-v", *([chain] if chain else []))
    identities = re.findall(r'([A-Fa-f0-9]{40}) "([^"\n]+)"', listing.decode())
    return select_identity(profile, platform, identities)


def verify_signed(app, platform, build):
    verify_bundle(app, PLATFORMS[platform], build)
    run("codesign", "--verify", "--deep", "--strict", app)
    ent = plistlib.loads(run("codesign", "-d", "--entitlements", ":-", app))
    if (ent.get("get-task-allow") or ent.get("com.apple.security.get-task-allow") or
            ent.get("com.apple.developer.team-identifier") != TEAM or
            (ent.get("application-identifier") or ent.get("com.apple.application-identifier")) != APP_ID):
        raise ValueError("Unexpected signing entitlements")
    if platform == "macos" and ent.get("com.apple.security.app-sandbox") is not True:
        raise ValueError("Missing Mac App Sandbox")
    profile = "embedded.mobileprovision" if platform == "ios" else "Contents/embedded.provisionprofile"
    check_profile(read_profile(app / profile), platform)


def package(platform, build, folder, ci=False):
    if not re.fullmatch(r"[1-9][0-9]{0,8}", str(build)):
        raise ValueError("Expected a positive build number")
    work = folder.resolve() / platform
    work.mkdir(parents=True, exist_ok=False)
    archive = work / "Trackfold.xcarchive"
    with credentials(platform, ci) as (profile, chain):
        identity, installer = identities_for(profile, platform, chain)
        print(f"Signing {platform} build {build}", flush=True)
        run("xcodebuild", "-quiet", "-jobs", "4", "-project", "MediaPlayer.xcodeproj", "-scheme", "MediaPlayer",
            "-configuration", "Release", "-onlyUsePackageVersionsFromResolvedFile",
            "-destination", f"generic/platform={PLATFORMS[platform]}", "-archivePath", archive,
            "-derivedDataPath", work / "DerivedData", f"CURRENT_PROJECT_VERSION={build}",
            "CODE_SIGN_STYLE=Manual", f"DEVELOPMENT_TEAM={TEAM}", f"CODE_SIGN_IDENTITY={identity}",
            "PROVISIONING_PROFILE_SPECIFIER=" + profile["Name"],
            *([f"OTHER_CODE_SIGN_FLAGS=--keychain {chain}"] if chain else []), "archive")
        app = archive / "Products/Applications/Trackfold.app"
        verify_signed(app, platform, build)
        with tempfile.TemporaryDirectory() as tmp:
            extracted = Path(tmp) / "expanded"
            if platform == "ios":
                options = work / "ExportOptions.plist"
                options.write_bytes(plistlib.dumps(dict(method="app-store-connect", destination="export",
                    signingStyle="manual", teamID=TEAM, signingCertificate=identity,
                    provisioningProfiles={BUNDLE: profile["Name"]}, manageAppVersionAndBuildNumber=False)))
                run("xcodebuild", "-exportArchive", "-archivePath", archive,
                    "-exportOptionsPlist", options, "-exportPath", work / "export")
                package_file, = (work / "export").glob("*.ipa")
                run("ditto", "-x", "-k", package_file, extracted)
                exported = extracted / "Payload/Trackfold.app"
            else:
                package_file = work / "Trackfold.pkg"
                run("productbuild", "--component", app, "/Applications", "--sign", installer,
                    *(["--keychain", chain] if chain else []), package_file)
                if installer not in run("pkgutil", "--check-signature", package_file).decode():
                    raise ValueError("Wrong installer signature")
                run("pkgutil", "--expand-full", package_file, extracted)
                exported, = extracted.rglob("Trackfold.app")
            verify_signed(exported, platform, build)
        print(f"Verified {package_file.name}", flush=True)
        return package_file


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=[*PLATFORMS, "both"])
    parser.add_argument("--build", type=int, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    for target in PLATFORMS if args.platform == "both" else [args.platform]:
        package(target, args.build, args.out, ci=os.getenv("GITHUB_ACTIONS") == "true")
