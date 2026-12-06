"""Prepares App Store Connect before a TestFlight upload.

1. Registers the app's bundle ID in the Apple Developer account if it is missing.
2. Checks that the app record exists in App Store Connect and prints clear
   instructions if it does not.

Reads ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH and BUNDLE_ID from the environment.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt

API = "https://api.appstoreconnect.apple.com/v1"


def token():
    with open(os.environ["ASC_KEY_PATH"]) as f:
        key = f.read()
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
        key,
        algorithm="ES256",
        headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
    )


def call(method, path, body=None):
    req = urllib.request.Request(API + path, method=method)
    req.add_header("Authorization", "Bearer " + token())
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, data) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        print(f"::error::App Store Connect API {method} {path} failed: {e.code} {e.read().decode()}")
        sys.exit(1)


def main():
    bundle_id = os.environ["BUNDLE_ID"]
    for extra in os.environ.get("EXTRA_BUNDLE_IDS", "").split():
        ensure_bundle_id(extra, "Screen Mirror " + extra.rsplit(".", 1)[-1].capitalize())
    ensure_bundle_id(bundle_id, "Screen Mirror")
    q = urllib.parse.quote(bundle_id)

    apps = call("GET", f"/apps?filter[bundleId]={q}")["data"]
    if not apps:
        print(f"::error::No app in App Store Connect uses {bundle_id} yet. "
              "Create it at https://appstoreconnect.apple.com/apps (New App), "
              f"choose the bundle ID {bundle_id}, then run this workflow again.")
        sys.exit(1)
    print(f"App record found: {apps[0]['attributes']['name']} (id {apps[0]['id']}).")


def ensure_bundle_id(bundle_id, name):
    q = urllib.parse.quote(bundle_id)
    found = call("GET", f"/bundleIds?filter[identifier]={q}")["data"]
    found = [b for b in found if b["attributes"]["identifier"] == bundle_id]
    if found:
        print(f"Bundle ID {bundle_id} is already registered.")
    else:
        call("POST", "/bundleIds", {
            "data": {
                "type": "bundleIds",
                "attributes": {"identifier": bundle_id, "name": name, "platform": "IOS"},
            }
        })
        print(f"Registered bundle ID {bundle_id}.")


if __name__ == "__main__":
    main()
