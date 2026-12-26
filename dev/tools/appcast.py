"""The Sparkle appcast of a desktop app release, signed with the release key."""

import argparse
import base64
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path
from xml.etree import ElementTree

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

from dev.tools import package_app

ROOT = Path(__file__).resolve().parents[2]
# The release key's account in the login keychain, under Sparkle's own service.
ACCOUNT = package_app.BUNDLE_ID
SERVICE = "https://sparkle-project.org"
# Where SwiftPM unpacks the Sparkle package that app/Package.swift pins.
TOOLS = ROOT / "app/.build/artifacts/sparkle/Sparkle/bin"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def generate(image, notes, version, key_file):
    """The appcast generate_appcast writes for image and notes, signed with
    key_file or, by default, the login keychain's key."""
    with tempfile.TemporaryDirectory(prefix=".appcast-", dir=image.parent) as temporary:
        folder = Path(temporary)
        os.link(image, folder / image.name)
        shutil.copyfile(notes, folder / f"{image.stem}.md")
        key = ["--ed-key-file", str(key_file)] if key_file else ["--account", ACCOUNT]
        subprocess.run(
            [str(TOOLS / "generate_appcast"), *key]
            + ["--download-url-prefix", f"{package_app.RELEASES}/download/{version}/"]
            + ["--embed-release-notes"]
            + ["--full-release-notes-url", package_app.RELEASES]
            + ["-o", str(folder / "appcast.xml"), str(folder)],
            check=True,
        )
        return (folder / "appcast.xml").read_bytes()


def keychain_holds_key():
    """Whether a keychain holds the release key, found without reading it."""
    found = subprocess.run(
        ["security", "find-generic-password", "-s", SERVICE, "-a", ACCOUNT],
        capture_output=True,
    )
    return found.returncode == 0


def check(appcast, image, version, macos_min, build, previous):
    """Check that appcast offers image alone, signed with the release key, where
    generate_appcast only warns; previous is the last release's tag and build."""
    items = ElementTree.fromstring(appcast).findall("channel/item")
    if len(items) != 1:
        raise RuntimeError(f"the appcast offers {len(items)} updates, not 1")
    item = items[0]
    enclosure = item.find("enclosure")
    expected = {
        "url": f"{package_app.RELEASES}/download/{version}/{image.name}",
        "length": str(image.stat().st_size),
        "version": build,
        "shortVersionString": package_app.short_version(version),
        "minimumSystemVersion": macos_min,
    }
    found = {
        "url": enclosure.get("url"),
        "length": enclosure.get("length"),
        "version": item.findtext(f"{SPARKLE}version"),
        "shortVersionString": item.findtext(f"{SPARKLE}shortVersionString"),
        "minimumSystemVersion": item.findtext(f"{SPARKLE}minimumSystemVersion"),
    }
    if found != expected:
        raise RuntimeError(f"the appcast offers {found}, not {expected}")
    if previous and int(build) <= int(previous[1]):
        raise RuntimeError(
            f"the appcast offers build {build}, not above build {previous[1]} of "
            f"release {previous[0]}, whose apps Sparkle would not update"
        )
    key = base64.b64decode(package_app.SPARKLE_PUBLIC_KEY)
    signature = base64.b64decode(enclosure.get(f"{SPARKLE}edSignature", ""))
    try:
        Ed25519PublicKey.from_public_bytes(key).verify(signature, image.read_bytes())
    except InvalidSignature:
        raise RuntimeError(
            f"{image.name} is not signed with the release key whose public half "
            "is SPARKLE_PUBLIC_KEY in dev/tools/package_app.py"
        ) from None


def image_info(image):
    """The Info.plist of the app in the disk image, read with the image mounted
    read-only and unmounted again."""
    with tempfile.TemporaryDirectory(prefix=".appcast-mount-") as mountpoint:
        subprocess.run(
            ["hdiutil", "attach", "-readonly", "-nobrowse", "-noverify"]
            + ["-mountpoint", mountpoint, str(image)],
            check=True,
            capture_output=True,
        )
        try:
            with (Path(mountpoint) / "Splash.app/Contents/Info.plist").open("rb") as stream:
                return plistlib.load(stream)
        finally:
            subprocess.run(["hdiutil", "detach", "-force", mountpoint], capture_output=True)


def published_build():
    """The build the latest release's appcast offers, which the next release's
    must exceed, as `("the latest release", build)` for `check`, or None where
    no release carries an appcast yet."""
    # With an Accept header, as the apps send, as GitHub's edge may answer a
    # request without one from a cache of the release before.
    request = urllib.request.Request(package_app.APPCAST_URL, headers={"Accept": "*/*"})
    try:
        with urllib.request.urlopen(request, timeout=30) as feed:
            items = ElementTree.fromstring(feed.read()).findall("channel/item")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise
    builds = [int(item.findtext(f"{SPARKLE}version")) for item in items]
    return ("the latest release", str(max(builds))) if builds else None


def main(argv=None):
    """Write the appcast of the disk image IMAGE of release VERSION, with the
    release notes NOTES, a Markdown file, beside it, and check it: the versions
    it offers are read from the app in the image, which must hold this
    edition's public key, and its build must be above the one the latest
    release offers. Nothing is uploaded."""
    parser = argparse.ArgumentParser(description=main.__doc__)
    parser.add_argument("image", type=Path)
    parser.add_argument("notes", type=Path)
    parser.add_argument("version")
    parser.add_argument("--key-file", type=Path, help="the private key, not the keychain's")
    parser.add_argument("--output", type=Path, help="default: appcast.xml beside the image")
    args = parser.parse_args(argv)
    info = image_info(args.image)
    if info.get("SUPublicEDKey") != package_app.SPARKLE_PUBLIC_KEY:
        sys.exit(f"{args.image.name} holds the key {info.get('SUPublicEDKey')}, not SPARKLE_PUBLIC_KEY")
    if info.get("SUFeedURL") != package_app.APPCAST_URL:
        sys.exit(f"{args.image.name} checks {info.get('SUFeedURL')}, not {package_app.APPCAST_URL}")
    if not args.key_file and not keychain_holds_key():
        sys.exit(f"no release key in the login keychain for the account {ACCOUNT}")
    feed = generate(args.image, args.notes, args.version, args.key_file)
    check(
        feed,
        args.image,
        args.version,
        info["LSMinimumSystemVersion"],
        info["CFBundleVersion"],
        published_build(),
    )
    output = args.output or args.image.with_name("appcast.xml")
    output.write_bytes(feed)
    print(f"Wrote {output}: offers {args.image.name}, build {info['CFBundleVersion']}.")


if __name__ == "__main__":
    main()
