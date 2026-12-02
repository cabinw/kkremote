#!/usr/bin/env python3
"""Exercise the iPhone relay against one disposable AppKit window on a separate Host."""
import argparse
import base64
from contextlib import ExitStack
import json
import os
from pathlib import Path
import plistlib
import socket
import subprocess
import tempfile
import uuid

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--host-binary", required=True, type=Path)
parser.add_argument("--products", required=True, type=Path, help="iOS simulator Build/Products after build-for-testing")
parser.add_argument("--simulator", required=True, help="iPhone simulator UDID")
args = parser.parse_args()
here = Path(__file__).resolve().parent
products = args.products.resolve()
base = Path.home() / "Library/Containers/com.cabinw.kkremote.lab.mac/Data/WatchLabTesting"
base.mkdir(parents=True, exist_ok=True)

def free_port(kind):
    with socket.socket(socket.AF_INET, kind) as sock:
        sock.bind(("127.0.0.1", 0))
        return str(sock.getsockname()[1])

def stop(process):
    if process.poll() is None:
        process.terminate()
        process.wait(timeout=15)

with tempfile.TemporaryDirectory(dir=base) as temp, ExitStack() as cleanup:
    folder = Path(temp)
    title = "KKRemote Watch 自动回归 " + uuid.uuid4().hex[:8]
    host_key = folder / "session.key"
    secret = base64.b64encode(os.urandom(32)).decode("ascii")
    host_key.touch(mode=0o600)
    host_key.write_text(secret)
    receipt = folder / "receipt"
    config = dict(port=free_port(socket.SOCK_STREAM), mediaPort=free_port(socket.SOCK_DGRAM), key=secret, title=title)
    contents = folder / "WatchFixture.app/Contents"
    exe = contents / "MacOS/WatchInputFixture"
    exe.parent.mkdir(parents=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleExecutable=exe.name,
        CFBundleIdentifier="com.cabinw.kkremote.watchtest.fixture.auto", CFBundlePackageType="APPL")))
    subprocess.run(["swiftc", str(here / "Fixture.swift"), "-o", exe], check=True)
    fixture = subprocess.Popen([exe], env={**os.environ, "KK_WATCH_WINDOW_TITLE": title,
                                           "KK_WATCH_RECEIPT": str(receipt)})
    cleanup.callback(stop, fixture)
    with open(folder / "host.log", "w") as log:
        host = subprocess.Popen([args.host_binary.resolve(), "--lab-role", "host", "--persistent-host",
            "--duration", "300", "--resolution", "1280x720", "--fps", "30", "--route", "direct-ice", "--report", folder / "host.json", "--mobile-window-control", "--key-file", host_key,
            "--port", config["port"], "--media-port", config["mediaPort"], "--bridge-transport", "socket"],
            stdout=log, stderr=subprocess.STDOUT)
        cleanup.callback(stop, host)
        original = next(products.glob("KKRemoteWatchPhone*.xctestrun"))
        plan = plistlib.loads(original.read_bytes())
        target = plan["WatchRelayTests"]
        target.setdefault("EnvironmentVariables", {})["WATCH_TEST_CONFIG"] = json.dumps(config)
        # Keep __TESTROOT__ relative to the built app and test bundles.
        custom = products / ("watch-roundtrip-" + uuid.uuid4().hex + ".xctestrun")
        custom.touch(mode=0o600)
        custom.write_bytes(plistlib.dumps(plan))
        cleanup.callback(custom.unlink, missing_ok=True)
        subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", custom,
                        "-parallel-testing-enabled", "NO", "-destination",
                        "platform=iOS Simulator,id=" + args.simulator], check=True)
        if receipt.read_text() != "手表输入验证 42\n":
            raise RuntimeError("Mac fixture did not receive the expected text and Return")
        print("PASS: real Mac fixture received the prompt and Return")
