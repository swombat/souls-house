#!/usr/bin/env python3
"""iOS Simulator smoke test for the real Capacitor local offline error page.

Exercises the full runtime flow on an iOS Simulator:
  1. Launches App.app pointed at an unreachable local test house (http://127.0.0.1:<port>).
  2. Asserts Capacitor loads capacitor://localhost/offline.html with Try again disabled
     before native injection, then enabled with http://127.0.0.1:<port>/ (never production).
  3. Taps Try again while the house is still offline; asserts the app stays active and
     reloads capacitor://localhost/offline.html with Try again re-enabled.
  4. Brings the test house online, taps Try again a second time, and asserts the configured
     house URL loads inside the WebView.
"""

import http.server
import json
import os
import plistlib
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time

BUNDLE_ID = "house.souls.app"


def pick_closed_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def find_simulator_udid() -> str:
    out = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"], text=True)
    data = json.loads(out)
    candidates = []
    for runtime, devices in data.get("devices", {}).items():
        if "iOS" not in runtime:
            continue
        for dev in devices:
            if dev.get("isAvailable") and "iPhone" in dev.get("name", ""):
                candidates.append((dev.get("state") == "Booted", runtime, dev["udid"], dev["name"]))
    if not candidates:
        raise RuntimeError("No available iPhone Simulator found")
    candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
    _, runtime, udid, name = candidates[0]
    print(f"Using iOS Simulator: {name} ({udid}) [{runtime}]", flush=True)
    return udid


class ReusableHTTPServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} /path/to/App.app", file=sys.stderr)
        return 2

    app_src = os.path.abspath(sys.argv[1])
    if not os.path.isdir(app_src):
        print(f"App bundle not found: {app_src}", file=sys.stderr)
        return 2

    house_port = pick_closed_port()
    expected_retry_url = f"http://127.0.0.1:{house_port}/"
    offline_events = []
    recovered_event_payload = {"value": None}
    recovered_event = threading.Event()
    error_holder = {"msg": None}
    house_server_holder = {"server": None}

    def start_house_server():
        class HouseHandler(http.server.BaseHTTPRequestHandler):
            def log_message(self, fmt, *args):
                pass

            def do_GET(self):
                html = (
                    "<!doctype html><html><head><title>HOUSE_RECOVERED</title></head>"
                    "<body><h1>House recovered</h1></body></html>"
                ).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(html)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(html)

        srv = ReusableHTTPServer(("127.0.0.1", house_port), HouseHandler)
        house_server_holder["server"] = srv
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        print(f"Started test house server on {expected_retry_url}", flush=True)

    class ControlHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass

        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            payload = json.loads(self.rfile.read(length).decode("utf-8"))
            kind = payload.get("event")
            print(f"iOS smoke event ({kind}): {json.dumps(payload)}", flush=True)

            action = "noop"
            try:
                if kind == "offline_loaded":
                    if payload.get("hasGen") is True:
                        # Transient isLoading=false on the previous offline.html when provisional
                        # navigation fails right before Capacitor loads the fresh error page.
                        assert payload.get("appState") == "active", f"App left active state during failed retry: {payload}"
                        resp = json.dumps({"action": "noop"}).encode("utf-8")
                        self.send_response(200)
                        self.send_header("Content-Type", "application/json")
                        self.send_header("Content-Length", str(len(resp)))
                        self.end_headers()
                        self.wfile.write(resp)
                        return
                    offline_events.append(payload)
                    step = len(offline_events)
                    assert payload.get("url") == "capacitor://localhost/offline.html", f"Unexpected error page URL: {payload}"
                    assert payload.get("disabledBefore") is True, f"Button was not disabled before native injection: {payload}"
                    assert payload.get("disabledAfter") is False, f"Button was not enabled after native injection: {payload}"
                    assert payload.get("retryUrl") == expected_retry_url, f"Unexpected retryUrl: {payload}"
                    assert payload.get("appState") == "active", f"App left active state: {payload}"
                    if step == 1:
                        # First tap while test house is still offline.
                        action = "click"
                    elif step == 2:
                        # Failed retry reloaded capacitor://localhost/offline.html; bring house online and tap again.
                        start_house_server()
                        action = "click"
                elif kind == "webview_recovered":
                    assert len(offline_events) >= 2, f"Recovered before second offline_loaded event: {payload}"
                    assert payload.get("url") == expected_retry_url, f"WKWebView recovered to unexpected URL: {payload}"
                    assert payload.get("title") == "HOUSE_RECOVERED", f"WKWebView did not render recovered house page: {payload}"
                    assert payload.get("appState") == "active", f"App was not active on WKWebView recovery: {payload}"
                    recovered_event_payload["value"] = payload
                    recovered_event.set()
                else:
                    raise AssertionError(f"Unexpected smoke event type: {payload}")
            except AssertionError as exc:
                error_holder["msg"] = str(exc)
                recovered_event.set()

            resp = json.dumps({"action": action}).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(resp)))
            self.end_headers()
            self.wfile.write(resp)

    control_server = ReusableHTTPServer(("127.0.0.1", 0), ControlHandler)
    control_port = control_server.server_address[1]
    threading.Thread(target=control_server.serve_forever, daemon=True).start()

    udid = find_simulator_udid()
    tmp_dir = tempfile.mkdtemp(prefix="ios-offline-smoke-")
    try:
        patched_app = os.path.join(tmp_dir, "App.app")
        shutil.copytree(app_src, patched_app)
        cap_config_path = os.path.join(patched_app, "capacitor.config.json")
        with open(cap_config_path, "r", encoding="utf-8") as f:
            cap_config = json.load(f)
        cap_config.setdefault("server", {})
        cap_config["server"]["url"] = f"http://127.0.0.1:{house_port}"
        cap_config["server"]["allowNavigation"] = ["127.0.0.1"]
        cap_config["server"]["errorPath"] = "offline.html"
        with open(cap_config_path, "w", encoding="utf-8") as f:
            json.dump(cap_config, f, indent=2)
        info_plist_path = os.path.join(patched_app, "Info.plist")
        with open(info_plist_path, "rb") as f:
            info_plist = plistlib.load(f)
        ats = info_plist.setdefault("NSAppTransportSecurity", {})
        ats["NSAllowsLocalNetworking"] = True
        with open(info_plist_path, "wb") as f:
            plistlib.dump(info_plist, f)

        subprocess.run(["xcrun", "simctl", "boot", udid], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True)
        subprocess.run(["xcrun", "simctl", "terminate", udid, BUNDLE_ID], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["xcrun", "simctl", "uninstall", udid, BUNDLE_ID], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["xcrun", "simctl", "install", udid, patched_app], check=True)

        env = os.environ.copy()
        env["SIMCTL_CHILD_SOULS_OFFLINE_RETRY_SMOKE_CONTROL_URL"] = f"http://127.0.0.1:{control_port}"
        subprocess.run(["xcrun", "simctl", "launch", udid, BUNDLE_ID], env=env, check=True)

        if not recovered_event.wait(timeout=60):
            print(f"FAIL: Timed out waiting for iOS WKWebView recovery. Offline events seen: {offline_events}", file=sys.stderr)
            return 1
        if error_holder["msg"]:
            print(f"FAIL: {error_holder['msg']}", file=sys.stderr)
            return 1
        if len(offline_events) < 2:
            print(f"FAIL: Expected at least 2 offline_loaded events (initial + after failed retry), saw {len(offline_events)}", file=sys.stderr)
            return 1
        if not recovered_event_payload["value"]:
            print("FAIL: Missing webview_recovered event from app's WKWebView", file=sys.stderr)
            return 1

        print(f"PASS: iOS Simulator verified capacitor://localhost/offline.html -> failed retry -> active WKWebView recovery to {expected_retry_url}", flush=True)
        return 0
    finally:
        subprocess.run(["xcrun", "simctl", "terminate", udid, BUNDLE_ID], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["xcrun", "simctl", "shutdown", udid], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        control_server.shutdown()
        if house_server_holder["server"] is not None:
            house_server_holder["server"].shutdown()
        shutil.rmtree(tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
