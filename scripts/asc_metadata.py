"""Fills in the App Store page text in App Store Connect from appstore/metadata.json.

Sets, for every language in the file: name, subtitle and privacy policy URL
(app information) and description, keywords, promotional text and support URL
(version 1.0 page). Also sets the category to Photo & Video / Utilities.

Reads ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH and BUNDLE_ID from the environment.
A language that fails (for example because the name is already taken) is
reported and the rest still go through.
"""
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(__file__))
from asc_setup import API, token  # noqa: E402

VERSION = os.environ.get("APP_VERSION", "1.0")
problems = []


def call(method, path, body=None, soft=False):
    req = urllib.request.Request(path if path.startswith("http") else API + path, method=method)
    req.add_header("Authorization", "Bearer " + token())
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, data) as r:
            text = r.read()
            return json.loads(text) if text else {}
    except urllib.error.HTTPError as e:
        msg = f"{method} {path} failed: {e.code} {e.read().decode()[:600]}"
        if soft:
            print("::warning::" + msg)
            problems.append(msg)
            return None
        print("::error::" + msg)
        sys.exit(1)


def upsert(kind, existing, locale, attrs, parent_rel, parent_type, parent_id):
    if locale in existing:
        call("PATCH", f"/{kind}/{existing[locale]}",
             {"data": {"type": kind, "id": existing[locale], "attributes": attrs}}, soft=True)
        print(f"Updated {kind} {locale}")
    else:
        call("POST", f"/{kind}", {"data": {
            "type": kind, "attributes": dict(attrs, locale=locale),
            "relationships": {parent_rel: {"data": {"type": parent_type, "id": parent_id}}}}}, soft=True)
        print(f"Created {kind} {locale}")


def main():
    meta = json.load(open(os.path.join(os.path.dirname(__file__), "..", "appstore", "metadata.json")))
    q = urllib.parse.quote(os.environ["BUNDLE_ID"])
    app = call("GET", f"/apps?filter[bundleId]={q}")["data"][0]
    app_id = app["id"]
    print(f"App: {app['attributes']['name']} ({app_id}), primary locale {app['attributes'].get('primaryLocale')}")

    # App information (name, subtitle, privacy URL, category)
    infos = call("GET", f"/apps/{app_id}/appInfos")["data"]
    editable = [i for i in infos if i["attributes"].get("appStoreState") not in ("READY_FOR_SALE", "REPLACED_WITH_NEW_INFO")
                and i["attributes"].get("state") not in ("READY_FOR_DISTRIBUTION",)] or infos
    info_id = editable[0]["id"]
    call("PATCH", f"/appInfos/{info_id}", {"data": {"type": "appInfos", "id": info_id, "relationships": {
        "primaryCategory": {"data": {"type": "appCategories", "id": "PHOTO_AND_VIDEO"}},
        "secondaryCategory": {"data": {"type": "appCategories", "id": "UTILITIES"}}}}}, soft=True)
    locs = call("GET", f"/appInfos/{info_id}/appInfoLocalizations?limit=50")["data"]
    existing = {l["attributes"]["locale"]: l["id"] for l in locs}
    for locale, m in meta.items():
        upsert("appInfoLocalizations", existing, locale,
               {"name": m["name"], "subtitle": m["subtitle"], "privacyPolicyUrl": m["privacyPolicyUrl"]},
               "appInfo", "appInfos", info_id)

    # Version page (description, keywords, promo text, support URL)
    versions = call("GET", f"/apps/{app_id}/appStoreVersions?filter[platform]=IOS&limit=20")["data"]
    open_states = ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY")
    version = next((v for v in versions if v["attributes"]["appStoreState"] in open_states), None)
    if version is None:
        version = call("POST", "/appStoreVersions", {"data": {"type": "appStoreVersions",
            "attributes": {"platform": "IOS", "versionString": VERSION},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}})["data"]
        print(f"Created App Store version {VERSION}")
    vid = version["id"]
    print(f"Version {version['attributes']['versionString']} ({version['attributes']['appStoreState']})")
    vlocs = call("GET", f"/appStoreVersions/{vid}/appStoreVersionLocalizations?limit=50")["data"]
    existing = {l["attributes"]["locale"]: l["id"] for l in vlocs}
    for locale, m in meta.items():
        upsert("appStoreVersionLocalizations", existing, locale,
               {"description": m["description"], "keywords": m["keywords"],
                "promotionalText": m["promotionalText"], "supportUrl": m["supportUrl"]},
               "appStoreVersion", "appStoreVersions", vid)

    if problems:
        print(f"::warning::{len(problems)} step(s) failed, see warnings above.")
        sys.exit(1)
    print("All App Store texts are filled in.")


if __name__ == "__main__":
    main()
