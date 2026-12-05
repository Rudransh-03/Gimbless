#!/usr/bin/env python3
"""
App Store Connect setup for Gimbless via the official API (stdlib only).

  export ASC_KEY_ID=XXXXXXXXXX ASC_ISSUER_ID=xxxxxxxx-xxxx-... ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_XXXX.p8
  python3 scripts/appstore-metadata.py setup          # listing text, categories, age rating, price, review info, screenshots
  python3 scripts/appstore-metadata.py status         # version state, builds, screenshot states
  python3 scripts/appstore-metadata.py screenshots [--dry-run]   # replace screenshots with store/appstore/*.png
  python3 scripts/appstore-metadata.py attach-build [BUILD_NUMBER|latest]
  python3 scripts/appstore-metadata.py territory CHN off   # e.g. leave out China mainland
  python3 scripts/appstore-metadata.py review-notes [--dry-run]   # App Review notes from store/appstore/REVIEW_REPLY.md
  python3 scripts/appstore-metadata.py submit         # submit the version for review

Optional env: ASC_REVIEW_PHONE (review contact phone), ASC_BUNDLE_ID (default com.rudransh.followcam).
Listing text comes from APPSTORE.md; App Review notes from store/appstore/REVIEW_REPLY.md (the
guideline 2.1 answers); screenshots from store/appstore/*.png.
The JWT is signed by scripts/asc-token.swift (CryptoKit), compiled to a temp dir on first use.
App Privacy ("Data Not Collected") and App Store Connect's compliance forms (e.g. the security
and AI-generated-content declarations required for new apps) are not in the public API: complete
them once in the web UI before `submit`.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = os.environ.get("ASC_BUNDLE_ID", "com.rudransh.followcam")

_token = {"value": None, "at": 0.0}


def token():
    if _token["value"] and time.time() - _token["at"] < 600:
        return _token["value"]
    key_id = os.environ["ASC_KEY_ID"]
    issuer = os.environ["ASC_ISSUER_ID"]
    key_path = os.path.expanduser(os.environ["ASC_KEY_PATH"])
    binary = os.path.join(tempfile.gettempdir(), "gimbless-asc-token")
    src = os.path.join(ROOT, "scripts", "asc-token.swift")
    if not os.path.exists(binary) or os.path.getmtime(binary) < os.path.getmtime(src):
        subprocess.run(["swiftc", "-O", "-o", binary, src], check=True)
    out = subprocess.run([binary, key_id, issuer, key_path], check=True, capture_output=True, text=True)
    _token.update(value=out.stdout.strip(), at=time.time())
    return _token["value"]


def call(method, path, body=None, ok=(200, 201, 204)):
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Bearer " + token())
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        if e.code in ok:
            return json.loads(detail) if detail else {}
        raise RuntimeError(f"{method} {path} -> {e.code}: {detail[:1500]}")


def get(path):
    return call("GET", path)


def rel(type_, id_):
    return {"data": {"type": type_, "id": id_}}


# ---------- listing text from APPSTORE.md ----------

def listing():
    md = open(os.path.join(ROOT, "APPSTORE.md"), encoding="utf-8").read()

    def block(title):
        m = re.search(r"\*\*" + re.escape(title) + r"\*\*[^\n]*\n(.*?)(?=\n\*\*|\Z)", md, re.S)
        return m.group(1).strip() if m else ""

    def unwrap(text):
        # Markdown wraps lines at ~100 chars; App Store text wants real paragraphs.
        paras = []
        for p in re.split(r"\n\s*\n", text):
            lines = [l.strip() for l in p.splitlines() if l.strip()]
            out = []
            for l in lines:
                standalone = l.startswith("•") or (l.isupper() and len(l) < 40)
                if out and not standalone and not out[-1].startswith("•") and not (out[-1].isupper() and len(out[-1]) < 40):
                    out[-1] += " " + l
                elif out and not standalone and out[-1].startswith("•"):
                    out[-1] += " " + l
                else:
                    out.append(l)
            paras.append("\n".join(out))
        return "\n\n".join(paras)

    keywords = block("Keywords").splitlines()[0].strip()
    # Other companies' app names are not allowed as keywords (guideline 2.3.7).
    keywords = ",".join(k for k in keywords.split(",") if k.strip().lower() not in {"tiktok", "instagram", "youtube"})
    return {
        "description": unwrap(block("Description")),
        "keywords": keywords[:100],
        "promotionalText": unwrap(block("Promotional text"))[:170],
        "reviewNotes": review_notes() or unwrap(block("App Review notes")),
        "subtitle": "Auto-follow selfie reels",
        "supportUrl": "https://github.com/Rudransh-03/Gimbless",
        "privacyPolicyUrl": "https://github.com/Rudransh-03/Gimbless/blob/main/PRIVACY.md",
        "copyright": "2026 Rudransh Tyagi",
    }


def review_notes():
    # The numbered answers of the reply to App Review; point 1 says where the recording is.
    path = os.path.join(ROOT, "store", "appstore", "REVIEW_REPLY.md")
    if not os.path.exists(path):
        return None
    reply = open(path, encoding="utf-8").read().split("<!-- reply -->", 1)[1].split("<!-- /reply -->", 1)[0]
    answers = reply[reply.index("1. "):].split("\n\nWe have added", 1)[0].strip()
    return re.sub(r"(1\. Screen recording\n)[^\n]*", r"\1A screen recording on a physical iPhone, from launch through the "
                  "typical flow, is attached to our reply to App Review in App Store Connect. There are no accounts, "
                  "user-generated content sharing, or paid content.", answers)


# ---------- lookups ----------

def app_id():
    apps = get(f"/v1/apps?filter[bundleId]={BUNDLE_ID}")["data"]
    if not apps:
        sys.exit(f"No App Store Connect app with bundle id {BUNDLE_ID}; create it in the web UI first.")
    return apps[0]["id"]


def editable_version(aid, create=True):
    versions = get(f"/v1/apps/{aid}/appStoreVersions?filter[platform]=IOS&limit=20")["data"]
    editable = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"}
    for v in versions:
        state = v["attributes"].get("appVersionState") or v["attributes"].get("appStoreState")
        if state in editable:
            return v
    if not create:
        return versions[0] if versions else None
    body = {"data": {"type": "appStoreVersions", "attributes": {"platform": "IOS", "versionString": "1.0"},
                     "relationships": {"app": rel("apps", aid)}}}
    return call("POST", "/v1/appStoreVersions", body)["data"]


def editable_app_info(aid):
    infos = get(f"/v1/apps/{aid}/appInfos")["data"]
    for i in infos:
        state = i["attributes"].get("appStoreState") or i["attributes"].get("state")
        if state not in ("READY_FOR_SALE", "READY_FOR_DISTRIBUTION"):
            return i
    return infos[0]


# ---------- setup steps ----------

def set_texts(aid, ver, text):
    call("PATCH", f"/v1/appStoreVersions/{ver['id']}", {"data": {"type": "appStoreVersions", "id": ver["id"],
         "attributes": {"copyright": text["copyright"], "releaseType": "AFTER_APPROVAL"}}})
    locs = get(f"/v1/appStoreVersions/{ver['id']}/appStoreVersionLocalizations")["data"]
    loc = locs[0]
    call("PATCH", f"/v1/appStoreVersionLocalizations/{loc['id']}", {"data": {"type": "appStoreVersionLocalizations",
         "id": loc["id"], "attributes": {k: text[k] for k in ("description", "keywords", "promotionalText", "supportUrl")}}})
    print(f"  version text set ({loc['attributes']['locale']})")

    info = editable_app_info(aid)
    call("PATCH", f"/v1/appInfos/{info['id']}", {"data": {"type": "appInfos", "id": info["id"], "relationships": {
         "primaryCategory": rel("appCategories", "PHOTO_AND_VIDEO"),
         "secondaryCategory": rel("appCategories", "MUSIC")}}})
    iloc = get(f"/v1/appInfos/{info['id']}/appInfoLocalizations")["data"][0]
    call("PATCH", f"/v1/appInfoLocalizations/{iloc['id']}", {"data": {"type": "appInfoLocalizations", "id": iloc["id"],
         "attributes": {"subtitle": text["subtitle"], "privacyPolicyUrl": text["privacyPolicyUrl"]}}})
    print("  subtitle, privacy URL, categories set")
    return loc, info


def set_age_rating(info):
    decl = get(f"/v1/appInfos/{info['id']}/ageRatingDeclaration")["data"]
    skip = {"kidsAgeBand", "ageRatingOverride", "ageRatingOverrideV2", "koreaAgeRatingOverride",
            "gracRatingClassificationNumber", "developerAgeRatingInfoUrl"}
    frequency = {"alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated", "gunsOrOtherWeapons",
                 "horrorOrFearThemes", "matureOrSuggestiveThemes", "medicalOrTreatmentInformation",
                 "profanityOrCrudeHumor", "sexualContentGraphicAndNudity", "sexualContentOrNudity",
                 "violenceCartoonOrFantasy", "violenceRealistic", "violenceRealisticProlongedGraphicOrSadistic"}
    attrs = {}
    for k in decl["attributes"]:
        if k in skip:
            continue
        attrs[k] = "NONE" if k in frequency else False   # everything else is a yes/no question
    # The questionnaire changes over time; fix field types from the API's own error messages.
    for _ in range(25):
        try:
            call("PATCH", f"/v1/ageRatingDeclarations/{decl['id']}", {"data": {"type": "ageRatingDeclarations", "id": decl["id"], "attributes": attrs}})
            break
        except RuntimeError as e:
            msg = str(e)
            m = re.search(r"attribute '(\w+)'\. Expected a (\w+)", msg) or re.search(r'"/data/attributes/(\w+)"', msg)
            if not m:
                raise
            name = m.group(1)
            expected = m.group(2) if m.lastindex and m.lastindex > 1 else ""
            if expected == "BOOLEAN":
                attrs[name] = False
            elif expected in ("STRING", "ENUM") and attrs.get(name) != "NONE":
                attrs[name] = "NONE"
            else:
                attrs.pop(name, None)
    else:
        raise RuntimeError("age rating: could not satisfy the questionnaire")
    print("  age rating: all None (4+)")


def set_price_free(aid):
    try:
        existing = get(f"/v1/apps/{aid}/appPriceSchedule")
        if existing.get("data"):
            manual = get(f"/v1/appPriceSchedules/{existing['data']['id']}/manualPrices")["data"]
            if manual:
                print("  price schedule already set")
                return
    except RuntimeError:
        pass
    points = get(f"/v1/apps/{aid}/appPricePoints?filter[territory]=USA&limit=200")["data"]
    free = next(p for p in points if float(p["attributes"]["customerPrice"]) == 0.0)
    body = {"data": {"type": "appPriceSchedules", "relationships": {
                "app": rel("apps", aid),
                "baseTerritory": rel("territories", "USA"),
                "manualPrices": {"data": [{"type": "appPrices", "id": "${price0}"}]}}},
            "included": [{"type": "appPrices", "id": "${price0}", "attributes": {"startDate": None},
                          "relationships": {"appPricePoint": rel("appPricePoints", free["id"])}}]}
    call("POST", "/v1/appPriceSchedules", body)
    print("  price: free")


def set_availability(aid):
    try:
        cur = get(f"/v1/apps/{aid}/appAvailabilityV2")
        if cur.get("data"):
            print("  availability already set")
            return
    except RuntimeError:
        pass
    territories, url = [], "/v1/territories?limit=200"
    while url:
        page = get(url)
        territories += [t["id"] for t in page["data"]]
        url = page.get("links", {}).get("next")
    data, included = [], []
    for i, t in enumerate(territories):
        tid = "${t%d}" % i
        data.append({"type": "territoryAvailabilities", "id": tid})
        included.append({"type": "territoryAvailabilities", "id": tid,
                         "attributes": {"available": True, "releaseDate": None, "preOrderEnabled": False},
                         "relationships": {"territory": rel("territories", t)}})
    call("POST", "/v2/appAvailabilities", {"data": {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": True},
         "relationships": {"app": rel("apps", aid), "territoryAvailabilities": {"data": data}}}, "included": included})
    print(f"  available in {len(territories)} territories")


def set_content_rights(aid):
    call("PATCH", f"/v1/apps/{aid}", {"data": {"type": "apps", "id": aid,
         "attributes": {"contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"}}})
    print("  content rights: no third-party content")


def set_review_detail(ver, text):
    attrs = {"contactFirstName": "Rudransh", "contactLastName": "Tyagi", "contactEmail": "rudranshtyagi2002@gmail.com",
             "demoAccountRequired": False, "notes": text["reviewNotes"]}
    phone = os.environ.get("ASC_REVIEW_PHONE")
    if phone:
        attrs["contactPhone"] = phone
    existing = get(f"/v1/appStoreVersions/{ver['id']}/appStoreReviewDetail").get("data")
    if existing:
        call("PATCH", f"/v1/appStoreReviewDetails/{existing['id']}", {"data": {"type": "appStoreReviewDetails", "id": existing["id"], "attributes": attrs}})
    else:
        call("POST", "/v1/appStoreReviewDetails", {"data": {"type": "appStoreReviewDetails", "attributes": attrs,
             "relationships": {"appStoreVersion": rel("appStoreVersions", ver["id"])}}})
    print("  review contact + notes set" + ("" if phone else " (no phone: set ASC_REVIEW_PHONE)"))


def set_review_notes(ver, dry_run=False):
    notes = review_notes()
    if not notes:
        sys.exit("store/appstore/REVIEW_REPLY.md not found")
    if len(notes) > 4000:
        sys.exit(f"notes are {len(notes)} chars; App Store Connect allows 4000")
    if dry_run:
        print(notes + f"\n\n({len(notes)} chars, not uploaded)")
        return
    existing = get(f"/v1/appStoreVersions/{ver['id']}/appStoreReviewDetail").get("data")
    if not existing:
        sys.exit("no App Review Information yet; run setup first")
    call("PATCH", f"/v1/appStoreReviewDetails/{existing['id']}", {"data": {"type": "appStoreReviewDetails",
         "id": existing["id"], "attributes": {"notes": notes}}})
    print(f"  review notes set ({len(notes)} chars)")


def version_localization(ver, locale="en-US"):
    locs = get(f"/v1/appStoreVersions/{ver['id']}/appStoreVersionLocalizations")["data"]
    return next((l for l in locs if l["attributes"]["locale"] == locale), locs[0])


def upload_screenshots(loc, display_type="APP_IPHONE_67", dry_run=False):
    """Replaces the whole screenshot set: deletes what's there, uploads store/appstore/*.png in
    filename order, waits for processing, then fixes the display order."""
    folder = os.path.join(ROOT, "store", "appstore")
    files = sorted(f for f in os.listdir(folder) if f.endswith(".png"))
    sets = get(f"/v1/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")["data"]
    sset = next((s for s in sets if s["attributes"]["screenshotDisplayType"] == display_type), None)
    existing = get(f"/v1/appScreenshotSets/{sset['id']}/appScreenshots")["data"] if sset else []
    if dry_run:
        print(f"  [{loc['attributes']['locale']} {display_type}] would delete {len(existing)}: "
              + ", ".join(o["attributes"].get("fileName", o["id"]) for o in existing))
        print(f"  would upload {len(files)}: " + ", ".join(files))
        return
    if sset is None:
        sset = call("POST", "/v1/appScreenshotSets", {"data": {"type": "appScreenshotSets",
                    "attributes": {"screenshotDisplayType": display_type},
                    "relationships": {"appStoreVersionLocalization": rel("appStoreVersionLocalizations", loc["id"])}}})["data"]
    for old in existing:
        call("DELETE", f"/v1/appScreenshots/{old['id']}")
        print(f"  deleted {old['attributes'].get('fileName', old['id'])}")
    ids = []
    for name in files:
        path = os.path.join(folder, name)
        blob = open(path, "rb").read()
        shot = call("POST", "/v1/appScreenshots", {"data": {"type": "appScreenshots",
                    "attributes": {"fileName": name, "fileSize": len(blob)},
                    "relationships": {"appScreenshotSet": rel("appScreenshotSets", sset["id"])}}})["data"]
        for op in shot["attributes"]["uploadOperations"]:
            part = blob[op["offset"]:op["offset"] + op["length"]]
            req = urllib.request.Request(op["url"], data=part, method=op["method"])
            for h in op.get("requestHeaders", []):
                req.add_header(h["name"], h["value"])
            urllib.request.urlopen(req).read()
        call("PATCH", f"/v1/appScreenshots/{shot['id']}", {"data": {"type": "appScreenshots", "id": shot["id"],
             "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(blob).hexdigest()}}})
        ids.append(shot["id"])
        print(f"  uploaded {name}")
    for _ in range(60):
        states = [get(f"/v1/appScreenshots/{i}")["data"]["attributes"]["assetDeliveryState"]["state"] for i in ids]
        if all(s == "COMPLETE" for s in states):
            break
        if any(s == "FAILED" for s in states):
            errs = [get(f"/v1/appScreenshots/{i}")["data"]["attributes"]["assetDeliveryState"].get("errors") for i in ids]
            raise RuntimeError(f"screenshot processing failed: {errs}")
        time.sleep(5)
    else:
        raise RuntimeError("screenshots still processing after 5 minutes")
    call("PATCH", f"/v1/appScreenshotSets/{sset['id']}/relationships/appScreenshots",
         {"data": [{"type": "appScreenshots", "id": i} for i in ids]})
    now = [o["attributes"].get("fileName") for o in get(f"/v1/appScreenshotSets/{sset['id']}/appScreenshots")["data"]]
    if now != files:
        raise RuntimeError(f"screenshot set is {now}, expected {files}")
    print(f"  {len(ids)} screenshots processed and ordered ({display_type}): {', '.join(now)}")


def set_territory(aid, territory, available):
    """Turn one territory on/off (e.g. CHN off: China mainland needs extra licences/forms)."""
    avail = get(f"/v1/apps/{aid}/appAvailabilityV2")["data"]
    url = f"/v2/appAvailabilities/{avail['id']}/territoryAvailabilities?include=territory&limit=200"
    while url:
        page = get(url)
        for ta in page["data"]:
            tid = ta["relationships"]["territory"]["data"]["id"]
            if tid == territory:
                if ta["attributes"].get("available") != available:
                    call("PATCH", f"/v1/territoryAvailabilities/{ta['id']}", {"data": {"type": "territoryAvailabilities",
                         "id": ta["id"], "attributes": {"available": available}}})
                return territory_state(aid, territory)
        url = page.get("links", {}).get("next")
    raise RuntimeError(f"territory {territory} not found")


def territory_state(aid, territory):
    """Reads one territory's availability (the instance endpoint isn't readable; list instead)."""
    avail = get(f"/v1/apps/{aid}/appAvailabilityV2")["data"]
    url = f"/v2/appAvailabilities/{avail['id']}/territoryAvailabilities?include=territory&limit=200"
    available = 0
    found = None
    while url:
        page = get(url)
        for ta in page["data"]:
            tid = ta["relationships"]["territory"]["data"]["id"]
            available += 1 if ta["attributes"].get("available") else 0
            if tid == territory:
                found = ta["attributes"]
        url = page.get("links", {}).get("next")
    print(f"  {territory}: available={found and found.get('available')}; {available} territories available in total")
    return found


# ---------- builds / submission ----------

def builds(aid):
    return get(f"/v1/builds?filter[app]={aid}&sort=-uploadedDate&limit=20")["data"]


def attach_build(aid, ver, which="latest"):
    for _ in range(90):
        candidates = [b for b in builds(aid) if which == "latest" or b["attributes"]["version"] == which]
        if candidates:
            b = candidates[0]
            state = b["attributes"]["processingState"]
            if state == "VALID":
                call("PATCH", f"/v1/appStoreVersions/{ver['id']}/relationships/build", {"data": {"type": "builds", "id": b["id"]}})
                print(f"  attached build {b['attributes']['version']}")
                return b
            if state in ("FAILED", "INVALID"):
                raise RuntimeError(f"build {b['attributes']['version']} is {state}")
            print(f"  build {b['attributes']['version']} {state}, waiting...")
        else:
            print("  build not visible yet, waiting...")
        time.sleep(30)
    raise RuntimeError("build did not finish processing in 45 minutes")


def submit(aid, ver):
    # Reuse an unsubmitted draft if one exists (drafts can't be cancelled, only submitted).
    drafts = [s for s in get(f"/v1/reviewSubmissions?filter[app]={aid}&filter[platform]=IOS&limit=20")["data"]
              if s["attributes"].get("state") == "READY_FOR_REVIEW"]
    sub = drafts[0] if drafts else call("POST", "/v1/reviewSubmissions", {"data": {"type": "reviewSubmissions",
          "attributes": {"platform": "IOS"}, "relationships": {"app": rel("apps", aid)}}})["data"]
    items = get(f"/v1/reviewSubmissions/{sub['id']}/items")["data"]
    if not items:
        call("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems",
             "relationships": {"reviewSubmission": rel("reviewSubmissions", sub["id"]),
                               "appStoreVersion": rel("appStoreVersions", ver["id"])}}})
    call("PATCH", f"/v1/reviewSubmissions/{sub['id']}", {"data": {"type": "reviewSubmissions", "id": sub["id"],
         "attributes": {"submitted": True}}})
    print("  submitted for review")


def status(aid):
    ver = editable_version(aid, create=False)
    if ver:
        a = ver["attributes"]
        print(f"version {a['versionString']}: {a.get('appVersionState') or a.get('appStoreState')}")
        b = get(f"/v1/appStoreVersions/{ver['id']}/build").get("data")
        print("attached build:", b["attributes"]["version"] if b else None)
    for b in builds(aid)[:5]:
        print("build", b["attributes"]["version"], b["attributes"]["processingState"])


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "status"
    aid = app_id()
    if cmd == "setup":
        text = listing()
        ver = editable_version(aid)
        print(f"app {aid}, version {ver['attributes']['versionString']}")
        loc, info = set_texts(aid, ver, text)
        set_age_rating(info)
        set_content_rights(aid)
        set_price_free(aid)
        set_availability(aid)
        set_review_detail(ver, text)
        upload_screenshots(loc)
    elif cmd == "screenshots":   # screenshots [--dry-run]: replace the iPhone screenshot set
        upload_screenshots(version_localization(editable_version(aid, create=False)), dry_run="--dry-run" in sys.argv)
    elif cmd == "attach-build":
        attach_build(aid, editable_version(aid), sys.argv[2] if len(sys.argv) > 2 else "latest")
    elif cmd == "territory":   # territory CHN off|on
        set_territory(aid, sys.argv[2], sys.argv[3] == "on")
    elif cmd == "review-notes":   # review-notes [--dry-run]: notes only, does not resubmit
        set_review_notes(editable_version(aid, create=False), dry_run="--dry-run" in sys.argv)
    elif cmd == "submit":
        submit(aid, editable_version(aid))
    else:
        status(aid)


if __name__ == "__main__":
    main()
