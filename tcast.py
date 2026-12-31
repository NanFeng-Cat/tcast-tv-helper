#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""T-Cast / MagiConnect client (TCP port 6553) for TCL / FFalcon / ThunderBird (雷鸟) TVs.

Supports plaintext and AES-128-CBC encrypted sessions (auto-negotiated per the official
MagiConnect / T-Cast Android SDK), heartbeat keep-alive, remote key presses, Wake-on-LAN,
UDP LAN discovery, app listing, activity launching and APK push-install.

Plaintext mode uses only the Python standard library (Python 3.8+).
AES-128-CBC uses built-in Windows CNG (bcrypt.dll) on Windows; on macOS/Linux it uses
'cryptography' if installed, falling back to the 'openssl' command-line tool.
"""
from __future__ import annotations

import argparse
import ctypes
import hashlib
import json
import os
import re
import socket
import struct
import subprocess
import sys
import time
import uuid
from typing import Callable, Dict, List, Optional, Tuple

DEFAULT_PORT = 6553
MAX_FRAME = 16 * 1024 * 1024
DISCOVERY_PORT = 6537
WOL_OFFICIAL_PORT = 7778

# T-Cast / MagiConnect "tnscreen" SDK AES-128-CBC parameters.
# Verified in official MagiConnect APK: key from libjnitool.so NativeUtil.getKey()
# ("tnscreentnscreen"), IV hardcoded in Cd.b.h as {0x12,0x34,...,0xef} x2 (16 bytes).
TCL_AES_KEY = b"tnscreentnscreen"
TCL_AES_IV = bytes.fromhex("1234567890abcdef1234567890abcdef")

# Remote key codes for '149>>{code}' verified from official MagiConnect ATV panel
# bindings (com.tcl.tcast.remotecontrol.AtvRemoteActivity, Qc.k, Qc.p, H.java).
KEYCODES = {
    "up": 11, "down": 12, "left": 13, "right": 14,
    "ok": 15, "center": 15, "back": 16, "menu": 18,
    "home": 19,  # becomes 45 when function_code[15] == '1' (official branch)
    "power": 20,
    "volup": 21, "volume_up": 21, "vol_up": 21,
    "voldown": 22, "volume_down": 22, "vol_down": 22,
    "mute": 23,
    "chup": 27, "channel_up": 27,
    "chdown": 28, "channel_down": 28,
    "enter": 68,
}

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


def extract_raw_frames(buf: bytes) -> Tuple[List[bytes], bytes]:
    """Extract complete length-prefixed raw byte frames; return (payloads, remaining)."""
    out: List[bytes] = []
    while len(buf) >= 4:
        (n,) = struct.unpack(">I", buf[:4])
        if n == 0 or n > MAX_FRAME:
            raise TCastError("Invalid frame length: %d" % n)
        if len(buf) < 4 + n:
            break
        out.append(buf[4:4 + n])
        buf = buf[4 + n:]
    return out, buf


def extract_frames(buf: bytes) -> Tuple[List[str], bytes]:
    """Extract complete length-prefixed UTF-8 frames; return (messages, remaining)."""
    raw, rest = extract_raw_frames(buf)
    return [b.decode("utf-8", "replace") for b in raw], rest


def _pkcs7_pad(data: bytes, block: int = 16) -> bytes:
    pad = block - (len(data) % block)
    return data + bytes([pad]) * pad


def _pkcs7_unpad(data: bytes, block: int = 16) -> bytes:
    if not data or len(data) % block != 0:
        raise TCastError("Invalid PKCS7 padded data length")
    pad = data[-1]
    if pad < 1 or pad > block or data[-pad:] != bytes([pad]) * pad:
        raise TCastError("Invalid PKCS7 padding")
    return data[:-pad]


_BCRYPT_DLL = None


def _get_bcrypt():
    global _BCRYPT_DLL
    if _BCRYPT_DLL is None:
        if sys.platform != "win32":
            raise TCastError("Windows CNG (bcrypt.dll) is only available on Windows")
        _BCRYPT_DLL = ctypes.WinDLL("bcrypt.dll")
    return _BCRYPT_DLL


def _cng_aes(data: bytes, key: bytes, iv: bytes, encrypt: bool) -> bytes:
    """AES-128-CBC with PKCS7 padding via Windows CNG (bcrypt.dll)."""
    dll = _get_bcrypt()
    BCRYPT_BLOCK_PADDING = 0x00000001
    STATUS_BUFFER_TOO_SMALL = 0xC0000023

    h_alg = ctypes.c_void_p()
    if dll.BCryptOpenAlgorithmProvider(ctypes.byref(h_alg), ctypes.c_wchar_p("AES"), None, 0) != 0:
        raise TCastError("BCryptOpenAlgorithmProvider failed")
    try:
        chain_mode = ctypes.c_wchar_p("ChainingModeCBC")
        st = dll.BCryptSetProperty(h_alg, ctypes.c_wchar_p("ChainingMode"), chain_mode,
                                   (len("ChainingModeCBC") + 1) * 2, 0)
        if st != 0:
            raise TCastError("BCryptSetProperty(ChainingModeCBC) failed")

        obj_len = ctypes.c_ulong(0)
        cb_ret = ctypes.c_ulong(0)
        if dll.BCryptGetProperty(h_alg, ctypes.c_wchar_p("ObjectLength"),
                                 ctypes.byref(obj_len), ctypes.sizeof(obj_len), ctypes.byref(cb_ret), 0) != 0:
            raise TCastError("BCryptGetProperty(ObjectLength) failed")
        key_obj = (ctypes.c_ubyte * obj_len.value)()
        h_key = ctypes.c_void_p()
        key_buf = (ctypes.c_ubyte * len(key)).from_buffer_copy(key)
        if dll.BCryptGenerateSymmetricKey(h_alg, ctypes.byref(h_key), key_obj, obj_len.value,
                                          key_buf, len(key), 0) != 0:
            raise TCastError("BCryptGenerateSymmetricKey failed")
        try:
            in_buf = (ctypes.c_ubyte * max(1, len(data)))()
            if data:
                ctypes.memmove(in_buf, data, len(data))
            iv_buf = (ctypes.c_ubyte * len(iv)).from_buffer_copy(iv)
            iv_len = len(iv)
            res_len = ctypes.c_ulong(0)

            fn = dll.BCryptEncrypt if encrypt else dll.BCryptDecrypt
            st = fn(h_key, in_buf, len(data), None, iv_buf, iv_len, None, 0, ctypes.byref(res_len), BCRYPT_BLOCK_PADDING)
            if st not in (0, STATUS_BUFFER_TOO_SMALL):
                raise TCastError("BCrypt%s size query failed (0x%08X)" % ("Encrypt" if encrypt else "Decrypt", st & 0xFFFFFFFF))

            out_cap = max(res_len.value, len(data) + 32)
            out_buf = (ctypes.c_ubyte * out_cap)()
            iv_buf2 = (ctypes.c_ubyte * iv_len).from_buffer_copy(iv)
            st = fn(h_key, in_buf, len(data), None, iv_buf2, iv_len, out_buf, out_cap, ctypes.byref(res_len), BCRYPT_BLOCK_PADDING)
            if st != 0:
                raise TCastError("BCrypt%s failed (0x%08X)" % ("Encrypt" if encrypt else "Decrypt", st & 0xFFFFFFFF))
            return bytes(out_buf[:res_len.value])
        finally:
            dll.BCryptDestroyKey(h_key)
    finally:
        dll.BCryptCloseAlgorithmProvider(h_alg, 0)


def _openssl_aes(data: bytes, key: bytes, iv: bytes, encrypt: bool) -> bytes:
    """AES-128-CBC with PKCS#7 via the openssl CLI (no third-party Python package needed)."""
    cmd = ["openssl", "enc", "-aes-128-cbc", "-K", key.hex(), "-iv", iv.hex()]
    if not encrypt:
        cmd.append("-d")
    try:
        proc = subprocess.run(cmd, input=data, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, check=False)
    except FileNotFoundError:
        raise TCastError("AES on this OS needs 'cryptography' (pip install cryptography) or OpenSSL in PATH")
    if proc.returncode != 0:
        raise TCastError("openssl AES failed: %s" % proc.stderr.decode("utf-8", "replace").strip())
    return proc.stdout


def aes_encrypt(data: bytes, key: bytes = TCL_AES_KEY, iv: bytes = TCL_AES_IV) -> bytes:
    """Encrypt bytes with AES-128-CBC + PKCS7 via Windows CNG, cryptography, or openssl CLI."""
    if sys.platform == "win32":
        return _cng_aes(data, key, iv, True)
    try:
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    except ImportError:
        return _openssl_aes(data, key, iv, True)
    pad = _pkcs7_pad(data)
    enc = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    return enc.update(pad) + enc.finalize()


def aes_decrypt(data: bytes, key: bytes = TCL_AES_KEY, iv: bytes = TCL_AES_IV) -> bytes:
    """Decrypt AES-128-CBC + PKCS7 bytes via Windows CNG, cryptography, or openssl CLI."""
    if sys.platform == "win32":
        return _cng_aes(data, key, iv, False)
    try:
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    except ImportError:
        return _openssl_aes(data, key, iv, False)
    dec = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
    padded = dec.update(data) + dec.finalize()
    return _pkcs7_unpad(padded)


def _is_protocol_text(text: str) -> bool:
    """Match official client validity check (Cd.f.a): JSON object or integer command head.

    Mirrors official SDK: trimmed non-empty text starting with '{', or whose first '>>'
    field parses as an integer (also rejects binary garbage containing control chars).
    """
    if not text or not all(ord(ch) in (9, 10, 13) or 32 <= ord(ch) != 127 for ch in text):
        return False
    t = text.strip()
    if not t:
        return False
    if t.startswith("{"):
        return True
    head = t.split(">>", 1)[0].strip()
    if not head:
        return False
    try:
        int(head)
        return True
    except ValueError:
        return False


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


def _handshake_wants_aes(msgs: List[str]) -> bool:
    """Return True if a 159 identity reply requests AES-128-CBC.

    Per official MagiConnect SDK (Bd.h.b), fields of a 159 reply ('>>' separated) are:
      [0]='159', [1]=clientType, [2]=appVersionName:Code, [3]=softwareVersion,
      [4]=tvDeviceNum, [5]=MAC address, [6]=encrypt flag ('' or 0 => plaintext, '1' => AES).
    """
    for m in msgs:
        parts = m.strip().split(">>")
        if parts and parts[0] == "159" and len(parts) > 6:
            tok = parts[6].strip()
            if tok == "":
                continue
            try:
                if int(tok) == 1:
                    return True
            except ValueError:
                continue
    return False


class TCastClient:
    """T-Cast / MagiConnect TCP client.

    mode:
      - "auto" (default): send legacy plaintext '159>>1>>0' first (proven on CN sets); if the
        TV's 159 identity reply puts a non-empty integer '1' at field index 6 (official SDK
        position), switch to AES-128-CBC. If legacy handshake gets no reply, retry with the
        official 6-field identity hello ('159>>name>>1>>client_id>>1>>1').
      - "plaintext": force unencrypted session with '159>>1>>0'.
      - "encrypted": send official identity hello (plaintext, as in the official app) and
        force AES-128-CBC for subsequent non-159 commands.

    Note (matches official client): '159' commands are ALWAYS sent in plaintext even when
    AES is active; incoming frames are decoded per-frame (plaintext or AES auto-detected).
    """

    def __init__(self, host: str, port: int = DEFAULT_PORT, timeout: float = 5.0,
                 mode: str = "auto", client_name: str = "T-Cast"):
        if mode not in ("auto", "plaintext", "encrypted"):
            raise ValueError("mode must be 'auto', 'plaintext' or 'encrypted'")
        self.host = host
        self.port = port
        self.timeout = timeout
        self.mode = mode
        self.client_name = re.sub(r"[\x00-\x1f>]", "", client_name) or "T-Cast"
        self.client_id = uuid.uuid4().hex[:16]
        self.encrypted = False
        self.tv_info: Dict[str, object] = {}
        self.function_code = ""
        self.sock: Optional[socket.socket] = None
        self._buf = b""

    def __enter__(self) -> "TCastClient":
        self.connect()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()

    def _secure_hello(self) -> str:
        # Official Bd.h.D() + p392zd.d(1): 159>>{device_name}>>1>>{android_id}>>1>>1
        return "159>>%s>>1>>%s>>1>>1" % (self.client_name, self.client_id)

    def _open_socket(self) -> None:
        self.sock = socket.create_connection((self.host, self.port), self.timeout)
        self.sock.settimeout(0.4)
        try:
            self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except (AttributeError, OSError):
            pass
        self._buf = b""

    def _send_hello_plain(self) -> None:
        self.send_text(self._secure_hello())

    def _parse_identity(self, text: str) -> None:
        """Parse a 159 reply's fields into self.tv_info (Bd.h.b field layout)."""
        parts = text.strip().split(">>")
        if not parts or parts[0] != "159":
            return
        self.tv_info["raw"] = text
        keys = [
            (1, "client_type"), (2, "app_version"), (3, "software_version"),
            (4, "device_num"), (5, "mac"), (7, "bluetooth_mac"), (8, "tv_type"),
            (9, "tv_store"), (10, "function_code"), (11, "tv_language"),
            (12, "sn_code"), (13, "client_code"), (14, "country_code"),
        ]
        for idx, key in keys:
            if len(parts) > idx and parts[idx] != "":
                self.tv_info[key] = parts[idx]
        if len(parts) > 10:
            self.function_code = parts[10]
        if len(parts) > 6:
            tok = parts[6].strip()
            if tok == "":
                self.tv_info["encrypt_type"] = -1
            else:
                try:
                    self.tv_info["encrypt_type"] = int(tok)
                except ValueError:
                    pass

    def _apply_identity_state(self, msgs: List[str], allow_switch: bool = True) -> None:
        """Apply official encryption-mode switching from 159 identity replies."""
        for m in msgs:
            parts = m.strip().split(">>")
            if not parts or parts[0] != "159":
                continue
            self._parse_identity(m)
            if allow_switch and len(parts) > 6:
                tok = parts[6].strip()
                if tok == "":
                    self.encrypted = False
                else:
                    try:
                        # Official e(int i): AES sender is used only when i == 1
                        self.encrypted = int(tok) == 1
                    except ValueError:
                        pass

    def connect(self) -> None:
        self.close()
        self.encrypted = False
        self.tv_info = {}
        self._open_socket()

        if self.mode == "plaintext":
            self.send_text("159>>1>>0")
            self.read_available(wait=0.8, predicate=lambda ms: any(m.startswith("159") for m in ms))
            return

        if self.mode == "encrypted":
            self._send_hello_plain()
            msgs = self.read_available(wait=1.0, predicate=lambda ms: any(m.startswith("159") for m in ms))
            if not msgs:
                # Some firmware expects the legacy form before speaking
                self.send_text("159>>1>>0")
                self.read_available(wait=0.6)
            self._apply_identity_state(msgs)
            self.encrypted = True  # explicit user override
            return

        # mode == "auto": legacy plaintext first (known-good on CN ThunderBird / FFalcon)
        self.send_text("159>>1>>0")
        msgs = self.read_available(wait=0.9, predicate=lambda ms: any(m.startswith("159") for m in ms))
        self._apply_identity_state(msgs)
        if self.encrypted or msgs:
            return

        # Legacy hello ignored: reconnect and send the official 6-field identity hello
        self.close()
        self.encrypted = False
        self._open_socket()
        self._send_hello_plain()
        s_msgs = self.read_available(wait=1.2, predicate=lambda ms: any(m.startswith("159") for m in ms))
        self._apply_identity_state(s_msgs)
        if s_msgs or self.encrypted:
            return

        # Silence from both: keep plaintext session and send legacy hello as last resort
        self.send_text("159>>1>>0")
        self.read_available(wait=0.4)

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
        payload = text.encode("utf-8")
        # Official rule (p378yd.b.d): cmd == 159 sets f2570b=True -> never encrypt 159 frames
        head = text.strip().split(">>", 1)[0].strip()
        if self.encrypted and head != "159":
            self.sock.sendall(frame(aes_encrypt(payload)))
        else:
            self.sock.sendall(frame(payload))

    def heartbeat(self) -> None:
        self.send_text("150>>")

    def _decode_frame(self, rf: bytes) -> Optional[str]:
        """Decode one frame body with per-frame plaintext / AES auto-detection (Cd.f.b)."""
        try:
            s = rf.decode("utf-8")
            if _is_protocol_text(s):
                self._apply_identity_state([s], allow_switch=(self.mode == "auto"))
                return s
        except UnicodeDecodeError:
            pass
        if rf and len(rf) % 16 == 0:
            try:
                plain = aes_decrypt(rf).decode("utf-8")
                if _is_protocol_text(plain):
                    self.encrypted = True  # receiving valid AES payloads implies AES mode
                    self._apply_identity_state([plain])
                    return plain
            except Exception:
                pass
        if not self.encrypted:
            return rf.decode("utf-8", "replace")
        return None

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
            raw_frames, self._buf = extract_raw_frames(self._buf)
            msgs = []
            for rf in raw_frames:
                decoded = self._decode_frame(rf)
                if decoded is not None:
                    msgs.append(decoded)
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
        # Official client treats any protocol reply within timeout as proof of a live link,
        # not strictly '150>>YES'.
        msgs = self.read_available(wait=2.0, predicate=lambda ms: any(_is_protocol_text(m) for m in ms))
        for m in msgs:
            if "YES" in m:
                return m
        if msgs:
            return msgs[0]
        # Secondary official keepalive command (234>>) fallback
        self.send_text("234>>")
        msgs2 = self.read_available(wait=1.5, predicate=lambda ms: any(_is_protocol_text(m) for m in ms))
        if msgs2:
            return msgs2[0]
        raise TCastError("No heartbeat reply from %s:%d" % (self.host, self.port))

    def key(self, key: object, count: int = 1, interval: float = 0.12) -> List[str]:
        """Send remote key press(es) via '149>>{keycode}' (official MagiConnect key map).

        `key` can be a KEYCODES name (e.g. 'up', 'ok', 'back', 'home', 'volup', 'mute', 'power')
        or a numeric string/int key code. 'home' follows the official function-code branch
        (code 45 if function_code[15] == '1', otherwise 19).
        """
        if count < 1:
            raise TCastError("count must be >= 1")
        if isinstance(key, str):
            k = key.strip().lower()
            if k in KEYCODES:
                code = KEYCODES[k]
            else:
                try:
                    code = int(k, 10)
                except ValueError:
                    raise TCastError("Unknown key '%s' (use a name like up/ok/back/home/volup or numeric code)" % key)
        else:
            code = int(key)
        if code < 0:
            raise TCastError("Key code must be >= 0")
        if str(key).strip().lower() == "home" and len(self.function_code) > 15 and self.function_code[15] == "1":
            code = 45

        replies: List[str] = []
        for i in range(count):
            self.send_text("149>>%d" % code)
            if i + 1 < count:
                if interval > 0:
                    time.sleep(interval)
        replies.extend(self.read_available(wait=0.35))
        return replies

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


def parse_mac(mac: str) -> bytes:
    """Parse 'AA:BB:CC:DD:EE:FF' / 'AA-BB-...' / 12 hex chars into 6 bytes."""
    s = re.sub(r"[:\-\s]", "", mac)
    if not re.fullmatch(r"[0-9a-fA-F]{12}", s):
        raise TCastError("Invalid MAC address: %r" % mac)
    return bytes.fromhex(s)


def wake_on_lan(
    mac: str,
    broadcast: str = "255.255.255.255",
    port: int = WOL_OFFICIAL_PORT,
    count: int = 5,
    interval: float = 1.0,
    also_standard_port: bool = True,
) -> int:
    """Send Wake-on-LAN magic packets (official MagiConnect method).

    Official app behavior (Ra/a.java): 102-byte magic packet to UDP port **7778** on
    255.255.255.255, repeated 5 times (1s apart). Returns number of packets sent.
    """
    mac_bytes = parse_mac(mac)
    magic = b"\xff" * 6 + mac_bytes * 16
    sent = 0
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        if also_standard_port and port != 9:
            sock.sendto(magic, (broadcast, 9))
            sent += 1
        for i in range(max(1, count)):
            sock.sendto(magic, (broadcast, port))
            sent += 1
            if i + 1 < max(1, count) and interval > 0:
                time.sleep(interval)
    finally:
        sock.close()
    return sent


def parse_discovery_reply(text: str) -> Optional[Dict[str, object]]:
    """Parse a UDP discovery datagram; only TCL/雷鸟 'TV' announcements are accepted.

    Layout (official Dd.a / B6.l0): colon-separated fields 0..5, where
      [0]=protocolVersion, [1]=timestamp, [2]=device name, [3]='TV' (or 'PHONE'),
      [4]=kind (1 announce/query, 3 ack, 2 offline), [5:]=extra info joined by ':'.
    In the extra field, index [1] is functionCode and [3] is MAC ('&#058' escapes ':').
    The NUL ('\\x00') byte is stripped (official removes '\\u0000').
    """
    parts = text.split(":")
    if len(parts) < 6 or parts[3] != "TV":
        return None
    try:
        kind = int(parts[4])
    except ValueError:
        return None
    extra = ":".join(parts[5:]).replace("\x00", "")
    ep = extra.split(":")
    function_code = ep[1] if len(ep) > 1 else ""
    mac = ep[3].replace("&#058", ":") if len(ep) > 3 else ""
    name = parts[2].replace("&#058", ":")
    return {
        "protocol_version": parts[0],
        "timestamp": parts[1],
        "name": name,
        "device_type": parts[3],
        "kind": kind,
        "function_code": function_code,
        "mac": mac,
        "raw": text,
    }


def _default_broadcast_addrs() -> List[str]:
    addrs = ["255.255.255.255"]
    try:
        for ip in socket.gethostbyname_ex(socket.gethostname())[2]:
            if ip.startswith("127.") or ip.startswith("169.254."):
                continue
            segs = ip.split(".")
            if len(segs) == 4 and segs[0].isdigit():
                b = ".".join(segs[:3] + ["255"])
                if b not in addrs:
                    addrs.append(b)
    except OSError:
        pass
    return addrs


def discover(
    timeout: float = 4.0,
    client_name: str = "T-Cast",
    broadcast_addrs: Optional[List[str]] = None,
) -> List[Dict[str, object]]:
    """Discover TVs on the local network via UDP port 6537 (official two-step handshake).

    Sends '1:{ts}:{name}:PHONE:1:{name}:{uuid}:0:0\\x00' broadcast, replies to 'kind=1'
    TV announcements with a unicast 'kind=3' confirmation, and returns deduplicated TV info.
    """
    safe_name = re.sub(r"[:\x00-\x1f>]", "", client_name) or "PC"
    cid = str(uuid.uuid4())
    targets = list(broadcast_addrs) if broadcast_addrs else _default_broadcast_addrs()

    def build_packet(kind: int) -> bytes:
        ts = int(time.time() * 1000)
        s = "1:%d:%s:PHONE:%d:%s:%s:0:0\x00" % (ts, safe_name, kind, safe_name, cid)
        return s.encode("utf-8")

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    found: Dict[str, Dict[str, object]] = {}
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        bound = False
        for p in range(DISCOVERY_PORT, DISCOVERY_PORT + 21):
            try:
                sock.bind(("", p))
                bound = True
                break
            except OSError:
                continue
        if not bound:
            sock.bind(("", 0))

        deadline = time.monotonic() + max(0.5, timeout)
        next_bcast = 0.0
        while True:
            now = time.monotonic()
            if now >= deadline:
                break
            if now >= next_bcast:
                pkt = build_packet(1)
                for baddr in targets:
                    try:
                        sock.sendto(pkt, (baddr, DISCOVERY_PORT))
                    except OSError:
                        continue
                next_bcast = now + 1.8
            sock.settimeout(min(0.25, max(0.01, deadline - time.monotonic())))
            try:
                data, addr = sock.recvfrom(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            if not data:
                continue
            info = parse_discovery_reply(data.decode("utf-8", "replace"))
            if info is None:
                continue
            info["ip"] = addr[0]
            kind = int(info["kind"])
            if kind == 1:
                try:
                    sock.sendto(build_packet(3), (addr[0], addr[1]))
                except OSError:
                    pass
            if kind in (1, 3, 4):
                found[addr[0]] = info
    finally:
        sock.close()
    return [found[k] for k in sorted(found)]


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
    p = argparse.ArgumentParser(description="T-Cast / MagiConnect LAN client for TCL / FFalcon / 雷鸟 TVs")
    p.add_argument("--host", default=os.environ.get("TCAST_HOST", ""), help="TV LAN IPv4 address (or set TCAST_HOST)")
    p.add_argument("--port", type=int, default=DEFAULT_PORT, help="T-Cast TCP port (default: 6553)")
    p.add_argument("--mode", choices=["auto", "plaintext", "encrypted"], default=os.environ.get("TCAST_MODE", "auto"),
                   help="Session mode: auto (default), plaintext, or encrypted (force AES-128-CBC)")
    p.add_argument("--client-name", default="T-Cast", help="Client device name announced in the handshake")
    sub = p.add_subparsers(dest="cmd", required=True)

    sub.add_parser("ping", help="Check heartbeat connectivity")
    sub.add_parser("info", help="Print TV identity/capability info from the 159 handshake")
    sub.add_parser("apps", help="Request installed app list from the TV")

    kp = sub.add_parser("key", help="Press a remote key (up/down/left/right/ok/back/home/menu/power/volup/voldown/mute/chup/chdown)")
    kp.add_argument("name", help="Key name (e.g. ok, volup, home) or numeric key code")
    kp.add_argument("--count", type=int, default=1, help="Repeat count (default: 1)")
    kp.add_argument("--interval", type=float, default=0.12, help="Delay between repeats in seconds")

    wp = sub.add_parser("wake", help="Wake a powered-off TV via Wake-on-LAN (no --host needed)")
    wp.add_argument("--mac", default=os.environ.get("TCAST_MAC", ""), help="TV MAC address (or set TCAST_MAC)")
    wp.add_argument("--broadcast", default="255.255.255.255", help="Broadcast address (default: 255.255.255.255)")
    wp.add_argument("--wol-port", type=int, default=WOL_OFFICIAL_PORT,
                    help="Official T-Cast WOL UDP port (default: 7778; standard WOL port 9 is also tried once)")
    wp.add_argument("--count", type=int, default=5, help="Number of magic packets to send (default: 5)")

    dp = sub.add_parser("discover", help="Find T-Cast TVs on the LAN via UDP 6537 (no --host needed)")
    dp.add_argument("--timeout", type=float, default=4.0, help="Discovery listen window in seconds")
    dp.add_argument("--broadcast", action="append", default=None,
                    help="Specific broadcast IP to target (repeatable; e.g. 192.168.31.255)")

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

    try:
        if args.cmd == "discover":
            devs = discover(timeout=args.timeout, client_name=args.client_name, broadcast_addrs=args.broadcast)
            if not devs:
                print("No TVs found via UDP discovery (try --broadcast <your-subnet>.255 or specify --host directly).")
                return 1
            for d in devs:
                print("%s\t%s\t(protocol %s, MAC %s)" % (d["ip"], d["name"], d["protocol_version"], d["mac"] or "n/a"))
            return 0

        if args.cmd == "wake":
            if not args.mac:
                p.error("--mac is required for wake (or set TCAST_MAC)")
            n = wake_on_lan(args.mac, broadcast=args.broadcast, port=args.wol_port, count=args.count)
            print("Sent %d Wake-on-LAN magic packets for %s. Cold boot may take 20-60s before TCP 6553 responds."
                  % (n, args.mac))
            return 0

        if not args.host:
            p.error("--host is required (or set TCAST_HOST environment variable)")

        with TCastClient(args.host, args.port, mode=args.mode, client_name=args.client_name) as tv:
            if args.cmd == "ping":
                print(tv.ping())
            elif args.cmd == "info":
                if not tv.tv_info:
                    tv._send_hello_plain()
                    tv.read_available(wait=1.0)
                if tv.tv_info:
                    for k, v in tv.tv_info.items():
                        print("%s: %s" % (k, v))
                    print("encrypted_session: %s" % tv.encrypted)
                else:
                    print("(no 159 identity fields reported; session encrypted=%s)" % tv.encrypted)
            elif args.cmd == "key":
                for m in tv.key(args.name, count=args.count, interval=args.interval):
                    print(m)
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
