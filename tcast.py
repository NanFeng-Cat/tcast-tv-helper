#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Minimal T-Cast client (TCP port 6553) for TCL / FFalcon / ThunderBird (雷鸟) Android TVs.

Provides handshake, heartbeat keep-alive, app listing, activity launching and
APK push-install over the local network without ADB or USB cables.

Only the Python standard library is required (Python 3.8+).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import socket
import struct
import sys
import time
from typing import Callable, List, Optional, Tuple

DEFAULT_PORT = 6553
MAX_FRAME = 16 * 1024 * 1024

STATE_LABELS = {
    "1": "downloading",
    "2": "failed",
    "3": "installing",
    "4": "refused",
    "5": "installed",
}


class TCastError(Exception):
    """Protocol, connection or installation error."""


def frame(payload: bytes) -> bytes:
    return struct.pack(">I", len(payload)) + payload


def encode_text(text: str) -> bytes:
    return frame(text.encode("utf-8"))


def extract_frames(buf: bytes) -> Tuple[List[str], bytes]:
    """Extract complete length-prefixed UTF-8 frames; return (messages, remaining)."""
    out: List[str] = []
    while len(buf) >= 4:
        (n,) = struct.unpack(">I", buf[:4])
        if n == 0 or n > MAX_FRAME:
            raise TCastError("Invalid frame length: %d" % n)
        if len(buf) < 4 + n:
            break
        out.append(buf[4:4 + n].decode("utf-8", "replace"))
        buf = buf[4 + n:]
    return out, buf


def parse_install_status(msg: str, pkg: str) -> Optional[Tuple[str, str]]:
    """Return (kind, code) if msg is an install/progress event for pkg.

    Observed format on TCL/FFalcon MT9655 (Android 14):
      223>>INSTALL>>pkg>>label>>...>>state_code
      223>>PROGRESS>>pkg>>label>>...>>state_code>>progress
    State tokens can appear after an optional host/status field, so scan from index 4.
    """
    parts = msg.split(">>")
    if len(parts) < 3 or parts[0] != "223":
        return None
    if pkg not in (parts[2], parts[3] if len(parts) > 3 else None):
        return None
    if parts[1] not in ("INSTALL", "PROGRESS"):
        return None
    for i in range(4, len(parts)):
        tok = parts[i].strip()
        low = tok.lower()
        if tok in ("1", "2", "3", "4", "5") or low in ("denied", "confirm_pending") or "confirm" in low:
            nxt = parts[i + 1].strip() if i + 1 < len(parts) else ""
            return parts[1], (tok + (":" + nxt if nxt and tok == "1" and nxt.replace(".", "", 1).isdigit() else ""))
    return parts[1], ""


class TCastClient:
    def __init__(self, host: str, port: int = DEFAULT_PORT, timeout: float = 5.0):
        self.host = host
        self.port = port
        self.timeout = timeout
        self.sock: Optional[socket.socket] = None
        self._buf = b""

    def __enter__(self) -> "TCastClient":
        self.connect()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()

    def connect(self) -> None:
        self.close()
        self.sock = socket.create_connection((self.host, self.port), self.timeout)
        self.sock.settimeout(0.4)
        self._buf = b""
        self.send_text("159>>1>>0")
        time.sleep(0.3)
        self.read_available(wait=0.7)

    def close(self) -> None:
        if self.sock is not None:
            try:
                self.sock.close()
            finally:
                self.sock = None
        self._buf = b""

    def send_text(self, text: str) -> None:
        if self.sock is None:
            raise TCastError("Client is not connected")
        self.sock.sendall(encode_text(text))

    def heartbeat(self) -> None:
        self.send_text("150>>")

    def read_available(self, wait: float = 1.5, predicate: Optional[Callable[[List[str]], bool]] = None) -> List[str]:
        """Collect frames for up to `wait` seconds. Stop early if predicate(messages) is True."""
        if self.sock is None:
            raise TCastError("Client is not connected")
        deadline = time.time() + wait
        last_beat = time.time()
        collected: List[str] = []
        while time.time() < deadline:
            try:
                chunk = self.sock.recv(65536)
                if not chunk:
                    break
                self._buf += chunk
            except socket.timeout:
                pass
            msgs, self._buf = extract_frames(self._buf)
            if msgs:
                collected.extend(msgs)
                if predicate and predicate(collected):
                    return collected
            if time.time() - last_beat >= 3.0:
                self.heartbeat()
                last_beat = time.time()
        return collected

    def ping(self) -> str:
        self.read_available(wait=0.2)
        self.send_text("150>>")
        msgs = self.read_available(wait=2.0, predicate=lambda ms: any("YES" in m for m in ms))
        for m in msgs:
            if "YES" in m:
                return m
        raise TCastError("No heartbeat reply from %s:%d" % (self.host, self.port))

    def list_apps(self) -> List[str]:
        self.read_available(wait=0.2)
        self.send_text("223>>GET")
        msgs = self.read_available(wait=4.0, predicate=lambda ms: len("".join(ms)) > 40)
        return msgs

    def launch(self, pkg: str, activity: Optional[str] = None,
               action: str = "android.intent.action.MAIN",
               category: str = "android.intent.category.LEANBACK_LAUNCHER") -> List[str]:
        component = {"pkg": pkg}
        if activity:
            component["cls"] = activity
        intent = {"action": action, "component": component}
        if category:
            intent["category"] = category
        payload = "263>>1>>" + json.dumps(intent, separators=(",", ":"))
        self.read_available(wait=0.2)
        self.send_text(payload)
        return self.read_available(wait=2.0, predicate=lambda ms: any(m.startswith("263>>") for m in ms))

    def install_apk(
        self,
        url: str,
        pkg: str,
        label: str = "App",
        version_code: str = "1",
        size_mb: str = "10",
        timeout: float = 300.0,
        on_progress: Optional[Callable[[str, int], None]] = None,
    ) -> None:
        """Push an APK install request. `url` must be reachable from the TV (public URL works best)."""
        if not (url.startswith("http://") or url.startswith("https://")):
            raise TCastError("Install URL must start with http:// or https://")
        path_md5 = hashlib.md5(url.encode("utf-8")).hexdigest()
        fields = ["223", "INSTALL", pkg, label, url, "2", str(version_code), str(size_mb), "", "", "", path_md5]
        self.read_available(wait=0.2)
        self.send_text(">>".join(fields))

        deadline = time.time() + timeout
        last_pct = -1
        noted_confirm = False
        while time.time() < deadline:
            remain = max(0.1, min(2.0, deadline - time.time()))
            msgs = self.read_available(wait=remain, predicate=None)
            for m in msgs:
                parsed = parse_install_status(m, pkg)
                if parsed is None:
                    continue
                kind, code = parsed
                if kind == "INSTALL" and code == "denied":
                    raise TCastError("TV refused the install request (denied). Some packages (e.g. launchers) are blocked.")
                if kind != "PROGRESS":
                    continue
                st = code.split(":", 1)[0]
                if st == "1":
                    pct = -1
                    if ":" in code:
                        try:
                            pct = int(float(code.split(":", 1)[1]))
                        except ValueError:
                            pct = -1
                    if on_progress and pct != last_pct and pct >= 0:
                        on_progress("downloading", pct)
                    last_pct = pct
                elif st == "3":
                    if on_progress:
                        on_progress("installing", 100)
                    if not noted_confirm:
                        print("[info] Installing on TV. If a confirmation prompt appears on screen, accept it with the remote.", flush=True)
                        noted_confirm = True
                elif st == "5":
                    if on_progress:
                        on_progress("installed", 100)
                    return
                elif st == "2":
                    raise TCastError("Download or install failed on TV (state 2). Check that the URL is reachable from the TV.")
                elif st == "4":
                    raise TCastError("Refused by the TV package installer (state 4).")
                else:
                    if not noted_confirm and ("confirm" in code.lower() or st not in STATE_LABELS):
                        print("[info] TV status: %s (check the TV screen if confirmation is required)" % code, flush=True)
                        noted_confirm = True
        raise TCastError("Timed out waiting for installation to finish (%.0fs)" % timeout)


def _progress_printer(stage: str, pct: int) -> None:
    if stage == "downloading":
        print("\rDownloading: %3d%%" % pct, end="", flush=True)
        if pct >= 100:
            print()
    elif stage == "installing":
        print("\nInstalling...", flush=True)
    elif stage == "installed":
        print("Installed successfully.", flush=True)


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(description="T-Cast LAN control client for TCL / FFalcon / 雷鸟 Android TVs")
    p.add_argument("--host", default=os.environ.get("TCAST_HOST", ""), help="TV LAN IPv4 address (or set TCAST_HOST)")
    p.add_argument("--port", type=int, default=DEFAULT_PORT, help="T-Cast TCP port (default: 6553)")
    sub = p.add_subparsers(dest="cmd", required=True)

    sub.add_parser("ping", help="Check heartbeat connectivity")
    sub.add_parser("apps", help="Request installed app list from the TV")

    lp = sub.add_parser("launch", help="Launch an app by package name")
    lp.add_argument("package", help="e.g. com.androidfung.drminfo")
    lp.add_argument("--activity", default=None, help="Activity class name (recommended if default resolution fails)")
    lp.add_argument("--category", default="android.intent.category.LEANBACK_LAUNCHER",
                    help="Intent category (use android.intent.category.LAUNCHER for phone-style apps)")

    ip = sub.add_parser("install", help="Push an APK from a URL to install on the TV")
    ip.add_argument("url", help="HTTP(S) URL of the APK that the TV can reach")
    ip.add_argument("--package", required=True, help="APK package name")
    ip.add_argument("--label", default="App", help="Human-readable app label shown on TV")
    ip.add_argument("--version", default="1", help="versionCode (integer string)")
    ip.add_argument("--size-mb", default="10", help="Approximate APK size in MB")
    ip.add_argument("--timeout", type=float, default=300.0, help="Max seconds to wait for install")

    rp = sub.add_parser("raw", help="Send a raw T-Cast command string and print replies")
    rp.add_argument("text", help="Raw command, e.g. '223>>GET'")
    rp.add_argument("--wait", type=float, default=3.0, help="Seconds to listen for replies")

    args = p.parse_args(argv)
    if not args.host:
        p.error("--host is required (or set TCAST_HOST environment variable)")

    try:
        with TCastClient(args.host, args.port) as tv:
            if args.cmd == "ping":
                print(tv.ping())
            elif args.cmd == "apps":
                for m in tv.list_apps():
                    print(m)
            elif args.cmd == "launch":
                for m in tv.launch(args.package, args.activity, category=args.category):
                    print(m)
            elif args.cmd == "install":
                tv.install_apk(args.url, args.package, args.label, args.version, args.size_mb,
                               timeout=args.timeout, on_progress=_progress_printer)
            elif args.cmd == "raw":
                tv.read_available(wait=0.2)
                tv.send_text(args.text)
                for m in tv.read_available(wait=args.wait):
                    print(m)
        return 0
    except (TCastError, OSError) as e:
        print("Error: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
