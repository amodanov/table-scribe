#!/usr/bin/env python3
"""Package a TableScribe release for Sparkle."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
RELEASES = "https://github.com/amodanov/table-scribe/releases/download"
ET.register_namespace("sparkle", SPARKLE)


def run(*arguments):
    return subprocess.check_output(arguments, text=True, cwd=ROOT).strip()


def sparkle(name):
    return f"{{{SPARKLE}}}{name}"


def package(notes_path, key_file):
    app = ROOT / "dist/TableScribe.app"
    tool = ROOT / ".build/sparkle/bin/sign_update"
    with (app / "Contents/Info.plist").open("rb") as file:
        meta = plistlib.load(file)
    build = meta["CFBundleVersion"]
    version = meta["CFBundleShortVersionString"]
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", build) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version):
        raise SystemExit("Некорректная версия приложения.")
    module_cache = ROOT / ".build/module-cache"
    module_cache.mkdir(parents=True, exist_ok=True)
    public = run("swift", "-module-cache-path", module_cache, ROOT / "scripts/update-key.swift", key_file)
    if public != meta.get("SUPublicEDKey"):
        raise SystemExit("Закрытый ключ не соответствует открытому ключу в TableScribe.app.")
    run("codesign", "--verify", "--deep", "--strict", app)

    output = ROOT / "dist/updates"
    output.mkdir(exist_ok=True)
    archive = output / f"TableScribe-{version}-arm64-update.zip"
    feed = output / "appcast-arm64.xml"
    notes = notes_path.read_text(encoding="utf-8").strip()
    if not notes:
        raise SystemExit("Добавьте описание релиза.")

    with tempfile.TemporaryDirectory(dir=output, prefix=".package-") as workdir:
        work = Path(workdir)
        zip_path = work / archive.name
        xml_path = work / feed.name
        run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, zip_path)
        signing = (tool, "--ed-key-file", key_file)
        signature = run(*signing, "-p", zip_path)
        run(*signing, "--verify", zip_path, signature)

        rss = ET.Element("rss", version="2.0")
        channel = ET.SubElement(rss, "channel")
        ET.SubElement(channel, "title").text = "TableScribe"
        item = ET.SubElement(channel, "item")
        ET.SubElement(item, "title").text = f"TableScribe {version}"
        ET.SubElement(item, sparkle("version")).text = build
        ET.SubElement(item, sparkle("shortVersionString")).text = version
        ET.SubElement(item, sparkle("minimumSystemVersion")).text = meta["LSMinimumSystemVersion"]
        ET.SubElement(item, "description", {sparkle("descriptionFormat"): "plain-text"}).text = notes
        ET.SubElement(item, "enclosure", {
            "url": f"{RELEASES}/v{version}/{archive.name}",
            "length": str(zip_path.stat().st_size),
            "type": "application/octet-stream",
            sparkle("edSignature"): signature,
        })
        ET.ElementTree(rss).write(xml_path, encoding="utf-8", xml_declaration=True)
        run(*signing, xml_path)
        run(*signing, "--verify", xml_path)
        zip_path.replace(archive)
        xml_path.replace(feed)
    print(f"Подготовлены {archive.name} и {feed.name}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--notes", required=True, type=Path)
    parser.add_argument("--key-file", type=Path)
    args = parser.parse_args()
    secret = os.environ.get("TABLESCRIBE_SPARKLE_PRIVATE_KEY")
    if secret:
        with tempfile.TemporaryDirectory(prefix="tablescribe-sign-") as work:
            key_file = Path(work) / "key"
            descriptor = os.open(key_file, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            with os.fdopen(descriptor, "w", encoding="utf-8") as file:
                file.write(secret)
            package(args.notes.resolve(), key_file)
    else:
        key_file = args.key_file or ROOT / ".build/sparkle/local-signing-key"
        package(args.notes.resolve(), key_file.resolve())


if __name__ == "__main__":
    main()
