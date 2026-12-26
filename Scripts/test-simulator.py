import argparse
import json
import subprocess
import sys
import time

IOS_RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-"
IPHONE_17 = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"


def simctl(*args):
    return ["xcrun", "simctl", *args]


def inventory(attempts=1):
    for attempt in range(attempts):
        try:
            return json.loads(subprocess.check_output(simctl("list", "--json"), text=True))
        except subprocess.CalledProcessError:
            if attempt + 1 == attempts:
                raise
            time.sleep(5)


def ios_runtimes(data):
    return {
        runtime["identifier"]: runtime
        for runtime in data["runtimes"]
        if runtime["identifier"].startswith(IOS_RUNTIME) and runtime["isAvailable"]
    }


def version(value):
    return tuple(map(int, value.split(".")))


def select_device(data, runtimes):
    devices = (
        (version(runtime["version"]), device)
        for runtime_id, runtime in runtimes.items()
        for device in data["devices"].get(runtime_id, [])
        if device["isAvailable"] and device["name"].startswith(("iPhone", "iPad"))
    )
    return max(
        devices,
        key=lambda item: (
            item[0], item[1]["state"] == "Booted", item[1]["name"].startswith("iPhone"), item[1]["name"], item[1]["udid"]
        ),
        default=(None, None),
    )[1]


def matching_runtimes(data, sdk_version):
    runtimes = ios_runtimes(data)
    for runtime_id, runtime in sorted(runtimes.items()):
        devices = [device["name"] for device in data["devices"].get(runtime_id, []) if device["isAvailable"]]
        print(f'iOS {runtime["version"]}: {", ".join(devices) or "no available devices"}', file=sys.stderr)
    return {
        runtime_id: runtime for runtime_id, runtime in runtimes.items()
        if version(runtime["version"])[:2] == version(sdk_version)[:2]
    }


def prepare_device():
    sdk_version = subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"], text=True).strip()
    print(f"Xcode iOS Simulator SDK: {sdk_version}", file=sys.stderr)
    data = inventory(attempts=3)
    runtimes = matching_runtimes(data, sdk_version)
    if not runtimes:
        print(f"Installing the iOS {sdk_version} simulator runtime", file=sys.stderr)
        subprocess.run(["xcodebuild", "-downloadPlatform", "iOS", "-buildVersion", sdk_version], stdout=sys.stderr, check=True)
        data = inventory(attempts=3)
        runtimes = matching_runtimes(data, sdk_version)
        if not runtimes:
            sys.exit(f"iOS {sdk_version} simulator runtime is unavailable after installation.")

    device = select_device(data, runtimes)
    if device:
        device_id = device["udid"]
        print(f'Selected {device["name"]} ({device_id})', file=sys.stderr)
    else:
        runtime = max(runtimes.values(), key=lambda item: version(item["version"]))
        print(f'Creating an iPhone 17 simulator on iOS {runtime["version"]}', file=sys.stderr)
        device_id = subprocess.check_output(
            simctl("create", "Trackfold CI", IPHONE_17, runtime["identifier"]), text=True
        ).strip()

    subprocess.run(simctl("bootstatus", device_id, "-b"), stdout=sys.stderr, check=True)
    return device_id


def main():
    parser = argparse.ArgumentParser(description="Print the Xcode destination for MediaPlayerTests.")
    parser.add_argument("--prepare", action="store_true", help="Install or create a missing simulator on a CI runner.")
    args = parser.parse_args()
    if args.prepare:
        device_id = prepare_device()
    else:
        data = inventory()
        device = select_device(data, ios_runtimes(data))
        if not device:
            sys.exit("No iOS simulator is available. Install a runtime and add an iPhone or iPad simulator, or set TEST_DESTINATION.")
        device_id = device["udid"]
    print(f"platform=iOS Simulator,id={device_id}")


if __name__ == "__main__":
    main()
