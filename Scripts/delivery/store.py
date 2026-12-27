"""Read Apple build inventory and wait for an exact TestFlight build."""
import json
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request

from .sign import BUNDLE, decode

API = "https://api.appstoreconnect.apple.com"
PLATFORM = {"ios": "IOS", "macos": "MAC_OS"}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class Store:
    def __init__(self):
        self.open = urllib.request.build_opener(NoRedirect()).open
        apps = self.list("/v1/apps", {"filter[bundleId]": BUNDLE})
        if len(apps) != 1 or apps[0]["attributes"]["bundleId"] != BUNDLE:
            raise ValueError(f"Expected one App Store Connect record for {BUNDLE}")
        self.app = apps[0]["id"]

    def get(self, url):
        if not url.startswith(API + "/v1/"):
            raise ValueError("Unexpected App Store Connect pagination URL")
        import jwt
        for attempt in range(4):
            now = int(time.time())
            token = jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now - 5, "exp": now + 900,
                                "aud": "appstoreconnect-v1"}, decode("ASC_PRIVATE_KEY_P8_BASE64"),
                               algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"]})
            request = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
            try:
                with self.open(request, timeout=40) as response:
                    return json.load(response)
            except urllib.error.HTTPError as error:
                if error.code not in (429, 500, 502, 503, 504) or attempt == 3:
                    raise RuntimeError(f"Apple inventory request failed with HTTP {error.code}") from None
            except OSError:
                if attempt == 3:
                    raise RuntimeError("Unable to reach App Store Connect") from None
            time.sleep(2 ** attempt)

    def list(self, path, params):
        url = API + path + "?" + urllib.parse.urlencode(dict(params, limit=200))
        rows, seen = [], set()
        while url:
            if url in seen:
                raise RuntimeError("Repeated App Store Connect page")
            seen.add(url)
            page = self.get(url)
            rows.extend(page["data"])
            url = page.get("links", {}).get("next")
        return rows

    def highest(self, targets):
        """Include recent upload receipts even before a build appears in TestFlight."""
        numbers = [0]
        for target in targets:
            builds = self.list("/v1/builds", {"filter[app]": self.app,
                               "filter[preReleaseVersion.platform]": PLATFORM[target]})
            receipts = self.list(f"/v1/apps/{self.app}/buildUploads", {"filter[platform]": PLATFORM[target]})
            for items, field in [(builds, "version"), (receipts, "cfBundleVersion")]:
                for item in items:
                    value = item["attributes"][field]
                    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", value):
                        raise ValueError("Unexpected Apple build number. Check App Store Connect.")
                    numbers.append(int(value.split(".")[0]))
        return max(numbers)

    def wait_valid(self, target, version, build, attempts=90):
        for attempt in range(attempts):
            rows = self.list("/v1/builds", {"filter[app]": self.app, "filter[version]": str(build),
                             "filter[preReleaseVersion.version]": version,
                             "filter[preReleaseVersion.platform]": PLATFORM[target]})
            if len(rows) > 1:
                raise ValueError("Ambiguous TestFlight build")
            if rows:
                row, = rows
                attrs = row["attributes"]
                prerelease = self.get(f"{API}/v1/builds/{row['id']}/preReleaseVersion")["data"]["attributes"]
                if (attrs["version"] != str(build) or prerelease["version"] != version
                        or prerelease["platform"] != PLATFORM[target]):
                    raise ValueError("Wrong TestFlight platform, build or version")
                if attrs["processingState"] == "VALID" and not attrs.get("expired"):
                    return
                if attrs["processingState"] != "PROCESSING":
                    raise RuntimeError(f"Apple rejected or expired {target} build {build}. Check App Store Connect.")
            if attempt + 1 < attempts:
                time.sleep(30)
        raise TimeoutError(f"Apple processing for {target} build {build} unconfirmed. Check before retrying.")
