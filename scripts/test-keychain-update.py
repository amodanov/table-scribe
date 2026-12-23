#!/usr/bin/env python3
"""Install a Sparkle update between two isolated, release-signed test apps."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import plistlib
import secrets
import subprocess
import tempfile
import threading
import time
import uuid
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
FRAMEWORK = ROOT / ".build/sparkle"
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def run(*arguments):
    return subprocess.check_output(arguments, cwd=ROOT, text=True).strip()


class Handler(SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass


def build_app(work, directory, version, meta):
    app = work / directory / "TableScribe Update Probe.app"
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    run("ditto", FRAMEWORK / "Sparkle.framework", contents / "Frameworks/Sparkle.framework")
    (contents / "Info.plist").write_bytes(plistlib.dumps(
        dict(meta, CFBundleVersion=str(version), CFBundleShortVersionString=f"{version}.0")
    ))
    run("swiftc", "-module-cache-path", ROOT / ".build/module-cache",
        "-F", FRAMEWORK, "-framework", "Sparkle",
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        ROOT / "tests/updates/KeychainProbe.swift", "-o", contents / "MacOS/Probe")
    run("bash", ROOT / "scripts/sign-release.sh", "--app", app)
    return app


def publish(work, app, address, key):
    archive = work / "update.zip"
    run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, archive)
    signer = (FRAMEWORK / "bin/sign_update", "--ed-key-file", key)
    signature = run(*signer, "-p", archive)
    run(*signer, "--verify", archive, signature)
    ET.register_namespace("sparkle", SPARKLE)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "TableScribe Update Test"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = "Test 2.0"
    ET.SubElement(item, f"{{{SPARKLE}}}version").text = "2"
    ET.SubElement(item, "enclosure", {
        "url": address + "update.zip", "length": str(archive.stat().st_size),
        "type": "application/octet-stream", f"{{{SPARKLE}}}edSignature": signature,
    })
    feed = work / "appcast.xml"
    ET.ElementTree(rss).write(feed, encoding="utf-8", xml_declaration=True)
    run(*signer, feed)
    run(*signer, "--verify", feed)


def signature_field(app, prefix, *arguments):
    details = subprocess.check_output(
        ["codesign", "-d", *arguments, app], stderr=subprocess.STDOUT, text=True
    )
    return next(line for line in details.splitlines() if line.startswith(prefix))


def test(work, address, migrate=False):
    key = work / "sparkle-key"
    public_key = run("swift", "-module-cache-path", ROOT / ".build/module-cache",
                     ROOT / "scripts/update-key.swift", "--generate", key)
    keychain = work / "probe.keychain-db"
    marker = work / "read-success"
    meta = {
        "CFBundleIdentifier": f"local.tablescribe.update-test.{uuid.uuid4().hex}",
        "CFBundleExecutable": "Probe", "CFBundleName": "TableScribe Update Probe",
        "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": "15.0",
        "SUFeedURL": address + "appcast.xml", "SUPublicEDKey": public_key,
        "SUEnableAutomaticChecks": False, "SUAutomaticallyUpdate": False,
        "SURequireSignedFeed": True, "SUVerifyUpdateBeforeExtraction": True,
        "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
        "TestKeychainPath": str(keychain), "TestMarkerPath": str(marker),
    }
    old = build_app(work, "current", 1, meta)
    new = build_app(work, "next", 2, meta)
    assert signature_field(old, "designated =>", "-r", "-") == signature_field(new, "designated =>", "-r", "-")
    assert signature_field(old, "CDHash=", "--verbose=4") != signature_field(new, "CDHash=", "--verbose=4")
    if migrate:
        run("codesign", "--force", "--sign", "-", old)
    publish(work, new, address, key)
    password = secrets.token_urlsafe(32)
    run("security", "create-keychain", "-p", password, keychain)
    try:
        run("security", "unlock-keychain", "-p", password, keychain)
        with (work / "probe.log").open("w") as log:
            process = subprocess.Popen([old / "Contents/MacOS/Probe"], stdout=log, stderr=log)
            plist = old / "Contents/Info.plist"
            try:
                deadline = time.monotonic() + 120
                while time.monotonic() < deadline:
                    if plist.is_file() and plistlib.loads(plist.read_bytes())["CFBundleVersion"] == "2":
                        break
                    if process.poll() not in (None, 0):
                        raise RuntimeError((work / "probe.log").read_text())
                    time.sleep(0.25)
                else:
                    raise RuntimeError((work / "probe.log").read_text())
            finally:
                if process.poll() is None:
                    process.terminate()
                process.wait(timeout=10)
        run("bash", ROOT / "scripts/sign-release.sh", "--verify", old)
        if migrate:
            run(old / "Contents/MacOS/Probe", "--read-only")
            print("OK: Sparkle migrated an ad-hoc install; the old Keychain ACL still requires approval.")
            return
        run(old / "Contents/MacOS/Probe")
        assert marker.read_text() == "read without prompting"
        # A build with the same bundle identifier but no certificate must fail.
        control = work / "control" / old.name
        run("ditto", old, control)
        run("codesign", "--force", "--sign", "-", control)
        run(control / "Contents/MacOS/Probe", "--read-only")
    finally:
        run("security", "delete-keychain", keychain)
    print("OK: Sparkle installed version 2. Keychain access survived; ad-hoc access was denied.")


if __name__ == "__main__":
    if not os.environ.get("TABLESCRIBE_SIGN_KEYCHAIN"):
        raise SystemExit("Use scripts/with-release-identity.sh to run the test.")
    for migrate in (False, True):
        with tempfile.TemporaryDirectory(prefix="tablescribe-update-probe-") as directory:
            work = Path(directory)
            with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=work)) as server:
                threading.Thread(target=server.serve_forever, daemon=True).start()
                try:
                    test(work, f"http://127.0.0.1:{server.server_port}/", migrate)
                finally:
                    server.shutdown()
