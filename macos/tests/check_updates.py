"""Test the updater against a signed appcast or the live GitHub release."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import threading
import uuid


def run(*args):
    subprocess.run(args, check=True)


def check(stage, info, expected, version=None, feed=None):
    fixture = dict(info)
    fixture.update(CFBundleIdentifier="com.otcsoft.UpdateTests." + str(uuid.uuid4()),
                   CFBundleExecutable="Probe", CFBundleName="Probe")
    if version is not None:
        fixture["CFBundleVersion"] = str(version)
    if feed:
        fixture["SUFeedURL"] = feed
    (stage / "Info.plist").write_bytes(plistlib.dumps(fixture))
    run(stage / "MacOS/Probe", expected)


def main():
    sdk = subprocess.check_output(["./macos/sparkle.sh"], text=True).strip()
    info = plistlib.loads(Path("macos/Info.plist").read_bytes())
    build = int(info["CFBundleVersion"])
    assert info["SUScheduledCheckInterval"] == 4 * 60 * 60
    assert info["SUVerifyUpdateBeforeExtraction"] and info["SURequireSignedFeed"]
    with tempfile.TemporaryDirectory(dir="target/macos/checks") as temp:
        stage = Path(temp).resolve() / "Probe.app/Contents"
        (stage / "MacOS").mkdir(parents=True)
        run("xcrun", "swiftc", "-swift-version", "5", "-warnings-as-errors", "-F", sdk,
            "-framework", "Sparkle", "-Xlinker", "-rpath", "-Xlinker", sdk,
            "macos/AppUpdater.swift", "macos/tests/UpdateTests.swift", "-o", stage / "MacOS/Probe")
        if not sys.argv[1:]:
            check(stage, info, "settings")
        elif sys.argv[1] == "--live":
            check(stage, info, str(build), build - 1)
            check(stage, info, "current")
        else:
            root = Path(temp) / "feeds"
            root.mkdir()
            feed = Path(sys.argv[1]).read_bytes()
            (root / "appcast.xml").write_bytes(feed)
            (root / "tampered.xml").write_bytes(feed.replace(b"Simba Switcher", b"Tampered", 1))
            with ThreadingHTTPServer(("127.0.0.1", 0), partial(SimpleHTTPRequestHandler, directory=root)) as server:
                threading.Thread(target=server.serve_forever, daemon=True).start()
                url = f"http://127.0.0.1:{server.server_port}/"
                check(stage, info, str(build), build - 1, url + "appcast.xml")
                check(stage, info, "current", build, url + "appcast.xml")
                check(stage, info, "invalid", build - 1, url + "tampered.xml")
                server.shutdown()


if __name__ == "__main__":
    main()
