"""Delay a dedicated loopback test Host's desktop catalog while its real video flows normally.

Requires Python 3.13+ with TLS-PSK. Start a separate KKRemoteLabMac with --lab-role host,
--share-main-display, unused --port and --media-port, and a fresh private --key-file.
Pass that signaling port and key file to this script. Build a dedicated simulator client
with bundled host 127.0.0.1 and the fixture's pairing key. For xcodebuild test, set
TEST_RUNNER_MINIPAD_CATALOG_FIXTURE_PORT to the port printed below and
TEST_RUNNER_MINIPAD_CATALOG_FIXTURE_MEDIA_PORT to the dedicated Host's media port. Select
DeviceViewerTests/MiniPadWorkspaceTests/testDelayedCatalogOpensDesktopWithOneTap.

In the iPad simulator run, the Host's 1280x720 budget captured a 1194x770 desktop
but submitted zero H.264 frames. For the verified run, add "1136x560" to the
resolution allowlist in Apps/TransportLab/Sources/LabCLI.swift in a temporary
test worktree, rebuild KKRemoteLabMac there, and launch that test Host with
--resolution 1136x560. Its 992x640 physical-desktop capture produced real
displayed frames and completed the animation. The physical display, installed
Host and saved connection settings do not need any changes.
"""
import asyncio
import base64
import json
import ssl
import struct
import sys
from pathlib import Path

LOOPBACK = "127.0.0.1"
IDENTITY = "kkremote-lab-v1"
MAX_MESSAGE_BYTES = 256 * 1024


def tls_context(key, *, client):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT if client else ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = context.maximum_version = ssl.TLSVersion.TLSv1_2
    context.set_ciphers("PSK-AES128-GCM-SHA256")
    if client:
        # The fixture and Host authenticate each other with the temporary shared key.
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
        context.set_psk_client_callback(lambda _: (IDENTITY, key))
    else:
        context.set_psk_server_callback(lambda identity: key if identity == IDENTITY else b"")
    return context


def write_message(writer, message):
    body = json.dumps(message, separators=(",", ":")).encode()
    writer.write(struct.pack("!I", len(body)) + body)


async def main(host_port, key):
    connected = asyncio.Event()
    done = asyncio.get_running_loop().create_future()

    async def run_client(reader, writer):
        if connected.is_set():
            writer.close()
            return
        connected.set()
        refresh_task = None
        upstream = None
        try:
            host_reader, upstream = await asyncio.open_connection(
                LOOPBACK, host_port, ssl=tls_context(key, client=True), server_hostname="localhost"
            )
            catalog_available = False

            async def refresh(session):
                nonlocal catalog_available
                await asyncio.sleep(3.5)
                catalog_available = True
                write_message(writer, {"type": "window", "session": session, "window": {
                    "version": 1, "action": "catalogChanged", "requestID": "fixture-refresh"
                }})
                await writer.drain()

            async def host_to_client():
                nonlocal refresh_task
                while True:
                    length, = struct.unpack("!I", await host_reader.readexactly(4))
                    if not 0 < length <= MAX_MESSAGE_BYTES:
                        raise ValueError("Invalid signaling message size")
                    message = json.loads(await host_reader.readexactly(length))
                    window = message.get("window", {})
                    if window.get("action") == "catalog" and not catalog_available:
                        window.update(windows=[], dockOrder=[], appIcons={})
                        if refresh_task is None:
                            refresh_task = asyncio.create_task(refresh(message["session"]))
                    write_message(writer, message)
                    await writer.drain()

            async def client_to_host():
                while chunk := await reader.read(65536):
                    upstream.write(chunk)
                    await upstream.drain()

            tasks = [asyncio.create_task(host_to_client()), asyncio.create_task(client_to_host())]
            try:
                completed, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
                for task in completed:
                    task.result()
            finally:
                for task in tasks:
                    task.cancel()
                await asyncio.gather(*tasks, return_exceptions=True)
            done.set_result(None)
        except (asyncio.IncompleteReadError, ConnectionError):
            done.set_result(None)
        except Exception as error:
            done.set_exception(error)
        finally:
            if refresh_task is not None:
                refresh_task.cancel()
            if upstream is not None:
                upstream.close()
            writer.close()

    async with await asyncio.start_server(run_client, LOOPBACK, 0, ssl=tls_context(key, client=False)) as server:
        print(server.sockets[0].getsockname()[1], flush=True)
        await done


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: python3 Tests/MiniPadDelayedCatalogFixture.py TEST_HOST_PORT TEST_KEY_FILE")
    port = int(sys.argv[1])
    if not 0 < port < 65536 or port == 45990:
        raise SystemExit("Use a separate test Host on a non-default signaling port")
    secret = base64.b64decode(Path(sys.argv[2]).read_text().strip(), validate=True)
    if len(secret) != 32:
        raise SystemExit("Expected the test Host's generated pairing key")
    asyncio.run(main(port, secret))
