import hashlib
import os
import sys
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import tcast  # noqa: E402


class FakeSock:
    """Scripted socket: replies are only produced after a matching command is sent."""

    def __init__(self, script):
        self.script = list(script)  # list of (trigger_substring_in_sent, [reply_str, ...])
        self.incoming = []
        self.sent = b""
        self.closed = False

    def sendall(self, data):
        self.sent += data
        text = data.decode("utf-8", "ignore")
        for i, (trig, replies) in enumerate(self.script):
            if trig in text:
                self.script.pop(i)
                self.incoming.extend(tcast.encode_text(r) for r in replies)
                break

    def recv(self, n):
        if self.incoming:
            return self.incoming.pop(0)
        time.sleep(0.02)
        raise tcast.socket.timeout()

    def settimeout(self, t):
        pass

    def close(self):
        self.closed = True


class TCastTests(unittest.TestCase):
    def run_with(self, script, fn):
        fake = FakeSock(script)
        with patch("socket.create_connection", return_value=fake):
            with tcast.TCastClient("192.0.2.10") as tv:
                result = fn(tv)
        self.assertTrue(fake.closed)
        return fake, result

    def test_frame_roundtrip_and_partial(self):
        raw = tcast.encode_text("150>>YES") + tcast.encode_text("223>>OK")
        msgs, rest = tcast.extract_frames(raw[:7])
        self.assertEqual(msgs, [])
        self.assertEqual(rest, raw[:7])
        msgs, rest = tcast.extract_frames(raw)
        self.assertEqual(msgs, ["150>>YES", "223>>OK"])
        self.assertEqual(rest, b"")

    def test_ping(self):
        fake, result = self.run_with(
            [("150>>", ["150>>YES"]), ("159>>1>>0", ["159>>OK"])],
            lambda tv: tv.ping(),
        )
        self.assertIn("YES", result)
        self.assertIn(tcast.encode_text("159>>1>>0"), fake.sent)

    def test_launch_intent(self):
        _, result = self.run_with(
            [("263>>", ["263>>1>>ok"]), ("159>>1>>0", ["159>>OK"])],
            lambda tv: tv.launch("com.example.app", "com.example.app.MainActivity"),
        )
        self.assertEqual(result, ["263>>1>>ok"])

    def test_launch_payload_format(self):
        fake, _ = self.run_with(
            [("263>>", ["263>>1>>ok"]), ("159>>1>>0", ["159>>OK"])],
            lambda tv: tv.launch("com.example.app", "com.example.app.MainActivity"),
        )
        self.assertIn(b"263>>1>>", fake.sent)
        self.assertIn(b'"pkg":"com.example.app"', fake.sent)
        self.assertIn(b'"cls":"com.example.app.MainActivity"', fake.sent)

    def test_install_success_and_md5(self):
        url = "https://example.com/app.apk"
        progress_msgs = [
            "223>>PROGRESS>>com.example.app>>Demo>>0.0.0.0>>1>>40",
            "223>>PROGRESS>>com.example.app>>Demo>>0.0.0.0>>1>>100",
            "223>>PROGRESS>>com.example.app>>Demo>>0.0.0.0>>3>>",
            "223>>PROGRESS>>com.example.app>>Demo>>0.0.0.0>>5>>",
        ]
        events = []
        _, _ = self.run_with(
            [("223>>INSTALL>>", progress_msgs), ("159>>1>>0", ["159>>OK"])],
            lambda tv: tv.install_apk(url, "com.example.app", "Demo", "7", "12", timeout=5,
                                      on_progress=lambda st, p: events.append((st, p))),
        )
        fake2 = FakeSock([("159>>1>>0", ["159>>OK"])])
        with patch("socket.create_connection", return_value=fake2):
            with tcast.TCastClient("192.0.2.10") as tv:
                with self.assertRaises(tcast.TCastError):
                    tv.install_apk(url, "com.example.app", timeout=0.3)
        self.assertIn(hashlib.md5(url.encode()).hexdigest().encode(), fake2.sent)
        self.assertIn(("installed", 100), events)
        self.assertIn(("downloading", 40), events)

    def test_install_failure_raises(self):
        with self.assertRaises(tcast.TCastError):
            self.run_with(
                [("223>>INSTALL>>", ["223>>PROGRESS>>com.example.app>>Demo>>0>>2>>"]), ("159>>1>>0", ["159>>OK"])],
                lambda tv: tv.install_apk("https://example.com/a.apk", "com.example.app", timeout=5),
            )

    def test_rejects_non_http_url(self):
        with patch("socket.create_connection", return_value=FakeSock([])):
            with tcast.TCastClient("192.0.2.10") as tv:
                with self.assertRaises(tcast.TCastError):
                    tv.install_apk("file:///tmp/a.apk", "com.example.app")


_ORIG_SLEEP = time.sleep


class FakeSecureSock:
    """Simulates an overseas MagiConnect / T-Cast TV per official SDK source code.

    Official behavior modelled here:
    - 159 identity reply fields (Bd.h.b): [1]=clientType, [2]=appVer:code, [3]=swVer,
      [4]=deviceNum, [5]=MAC, [6]=encrypt flag ('1' => AES, '' => plaintext).
    - When encrypt flag is '1': TV ignores legacy '159>>1>>0' (when ignore_legacy=True),
      expects official 6-field plaintext hello, sends plaintext 159 identity reply
      (optionally preceded/followed by plaintext notification / JSON frames), and from then
      on expects non-159 client commands AES-encrypted (159 is always accepted plaintext).
    - Incoming client non-159 plaintext frames in AES mode are IGNORED by the TV, proving
      the client really encrypted its outgoing business commands.
    """

    def __init__(self, encrypt_flag="1", ignore_legacy=True, send_mixed_plaintext=True,
                 plaintext_identity_on_legacy=False):
        self.encrypt_flag = encrypt_flag
        self.aes_active = False
        self.ignore_legacy = ignore_legacy
        self.send_mixed_plaintext = send_mixed_plaintext
        self.plaintext_identity_on_legacy = plaintext_identity_on_legacy
        self._sent_plain_extra = False
        self.incoming = []
        self.plaintext_frames_on_wire = []
        self.encrypted_frames_on_wire = 0
        self.decoded_cmds = []
        self.received_keys = []
        self.closed = False
        self.identity_frame = (
            "159>>1>>2.0.207:207>>V8-R75-GLB>>65C745-GL>>AA:BB:CC:DD:EE:FF>>%s>>"
            "11:22:33:44:55:66>>TCLTV>>US>>%s>>zh>>SN123>>C1>>US"
        ) % (encrypt_flag, "1" * 20 + "0" * 20)

    def _queue_plain(self, text):
        self.incoming.append(tcast.encode_text(text))

    def _queue_enc(self, text):
        self.incoming.append(tcast.frame(tcast.aes_encrypt(text.encode("utf-8"))))

    def _reply(self, text):
        if self.aes_active and self.encrypt_flag == "1":
            self._queue_enc(text)
        else:
            self._queue_plain(text)

    def _handle_cmd(self, cmd):
        self.decoded_cmds.append(cmd)
        if cmd.startswith("159"):
            self._queue_plain(self.identity_frame)
            if self.send_mixed_plaintext and not self._sent_plain_extra:
                # Official-style unsolicited plaintext notification + JSON status push
                self._queue_plain("253>>1>>1")
                self._queue_plain('{"cmd":285,"status":1}')
                self._sent_plain_extra = True
            self.aes_active = True
        elif not self.aes_active:
            return
        elif cmd == "150>>":
            self._reply("150>>YES")
        elif cmd.startswith("149>>"):
            self.received_keys.append(cmd)
        elif cmd == "223>>GET":
            self._reply("223>>GET>>com.google.android.youtube.tv::YouTube>>com.netflix.ninja::Netflix")
        elif cmd.startswith("223>>INSTALL>>"):
            parts = cmd.split(">>")
            pkg = parts[2]
            for st, pct in [("1", "50"), ("1", "100"), ("3", ""), ("5", "")]:
                msg = ">>".join(["223", "PROGRESS", pkg, "Demo", "0.0.0.0", st, pct])
                self._reply(msg)

    def sendall(self, data):
        raw_list, rest = tcast.extract_raw_frames(data)
        assert not rest, "partial frame sent"
        for rf in raw_list:
            is_plain = False
            try:
                s = rf.decode("utf-8")
                if tcast._is_protocol_text(s):
                    is_plain = True
            except UnicodeDecodeError:
                s = ""
            if is_plain:
                self.plaintext_frames_on_wire.append(s)
                if self.ignore_legacy and s == "159>>1>>0":
                    continue  # overseas firmware ignores the legacy short handshake
                # Official: in AES mode TV ignores plaintext business commands (except 159)
                if self.aes_active and self.encrypt_flag == "1" and not s.startswith("159"):
                    continue
                self._handle_cmd(s)
            else:
                self.encrypted_frames_on_wire += 1
                try:
                    plain = tcast.aes_decrypt(rf).decode("utf-8")
                except Exception:
                    continue
                self._handle_cmd(plain)

    def recv(self, n):
        if self.incoming:
            return self.incoming.pop(0)
        _ORIG_SLEEP(0.002)
        raise tcast.socket.timeout()

    def settimeout(self, t):
        pass

    def close(self):
        self.closed = True


class TCastAESTests(unittest.TestCase):
    def test_nist_aes_cbc_pkcs7_vector(self):
        key = bytes.fromhex("2b7e151628aed2a6abf7158809cf4f3c")
        iv = bytes.fromhex("000102030405060708090a0b0c0d0e0f")
        pt = bytes.fromhex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")
        expected_hex = (
            "7649abac8119b246cee98e9b12e9197d"
            "5086cb9b507219ee95db113a917678b2"
            "55e21d7100b988ffec32feeafaf23538"
        )
        ct = tcast.aes_encrypt(pt, key, iv)
        self.assertEqual(ct.hex(), expected_hex)
        self.assertEqual(tcast.aes_decrypt(ct, key, iv), pt)

    def test_tcl_key_iv_unicode_roundtrip(self):
        for n in [0, 1, 15, 16, 17, 1000]:
            msg = ("223>>GET>>中文测试" + "x" * 50)[:n] if n < 20 else ("中文标签" + "a" * n)
            raw = msg.encode("utf-8")
            ct = tcast.aes_encrypt(raw)
            self.assertEqual(len(ct) % 16, 0)
            self.assertEqual(tcast.aes_decrypt(ct), raw)

    def test_openssl_cli_backend_roundtrip(self):
        data = "159>>hello>>中文".encode("utf-8")
        ct = tcast._openssl_aes(data, tcast.TCL_AES_KEY, tcast.TCL_AES_IV, True)
        self.assertEqual(ct, tcast.aes_encrypt(data))
        pt = tcast._openssl_aes(ct, tcast.TCL_AES_KEY, tcast.TCL_AES_IV, False)
        self.assertEqual(pt, data)

    def test_is_protocol_text_json_and_int(self):
        self.assertTrue(tcast._is_protocol_text('{"cmd":285,"status":1}'))
        self.assertTrue(tcast._is_protocol_text("150>>YES"))
        self.assertTrue(tcast._is_protocol_text("  -12>>err"))
        self.assertFalse(tcast._is_protocol_text("hello world"))
        self.assertFalse(tcast._is_protocol_text("\x00\x01\x02garbage"))

    def test_auto_official_index6_ignoring_legacy_hello(self):
        fake = FakeSecureSock(encrypt_flag="1", ignore_legacy=True)
        with patch("socket.create_connection", return_value=fake):
            with tcast.TCastClient("192.0.2.20", mode="auto") as tv:
                self.assertTrue(tv.encrypted)
                self.assertEqual(tv.tv_info.get("mac"), "AA:BB:CC:DD:EE:FF")
                self.assertEqual(tv.tv_info.get("software_version"), "V8-R75-GLB")
                self.assertEqual(tv.function_code, "1" * 20 + "0" * 20)
                self.assertIn("YES", tv.ping())
        # Official hello format was sent (6 fields ending in >>1>>1), plus legacy attempt
        self.assertIn("159>>1>>0", fake.plaintext_frames_on_wire)
        official_hellos = [s for s in fake.plaintext_frames_on_wire if s.startswith("159>>T-Cast>>1>>")]
        self.assertTrue(official_hellos and all(s.endswith(">>1>>1") and len(s.split(">>")) == 6 for s in official_hellos))
        # Business commands (150>>) went out encrypted, never as plaintext 150 on wire
        self.assertNotIn("150>>", fake.plaintext_frames_on_wire)
        self.assertTrue(fake.encrypted_frames_on_wire > 0)

    def test_auto_plaintext_global_tv_with_empty_encrypt_field(self):
        # TV returns full identity frame with MAC in [5] (set MAC string to '1' on purpose) and '' in [6]
        fake = FakeSecureSock(encrypt_flag="", ignore_legacy=False, plaintext_identity_on_legacy=True)
        fake.identity_frame = "159>>1>>2.0.0:10>>FW1>>M1>>1>>>>11:22:33:44:55:66>>TCLTV>>US>>0000>>en"
        with patch("socket.create_connection", return_value=fake):
            with tcast.TCastClient("192.0.2.21", mode="auto") as tv:
                self.assertFalse(tv.encrypted)  # MAC '1' at [5] must NOT trigger AES
                self.assertIn("YES", tv.ping())
        self.assertIn("150>>", fake.plaintext_frames_on_wire)

    def test_159_always_plaintext_even_in_encrypted_mode(self):
        fake = FakeSecureSock(encrypt_flag="1", ignore_legacy=False, send_mixed_plaintext=False)
        with patch("socket.create_connection", return_value=fake):
            with tcast.TCastClient("192.0.2.22", mode="encrypted") as tv:
                self.assertTrue(tv.encrypted)
                tv.send_text("150>>")  # encrypted -> queued 150>>YES
                tv.send_text("159>>renegotiate")  # must go plaintext
                # Make sure both commands were processed by fake TV before closing
                deadline = time.time() + 1.0
                while len(fake.decoded_cmds) < 4 and time.time() < deadline:
                    _ORIG_SLEEP(0.01)
        self.assertIn("159>>renegotiate", fake.plaintext_frames_on_wire)
        self.assertNotIn("150>>", fake.plaintext_frames_on_wire)

    def test_mixed_frames_and_json_decoded(self):
        fake = FakeSecureSock(encrypt_flag="1", ignore_legacy=False)
        with patch("socket.create_connection", return_value=fake):
            with tcast.TCastClient("192.0.2.23", mode="auto") as tv:
                msgs = tv.read_available(wait=0.4)
                self.assertIn("253>>1>>1", msgs)
                self.assertIn('{"cmd":285,"status":1}', msgs)
                # TV replies to encrypted list_apps
                self.assertIn("YouTube", "\n".join(tv.list_apps()))

    def test_encrypted_install_progress(self):
        fake = FakeSecureSock(encrypt_flag="1", ignore_legacy=True, send_mixed_plaintext=False)
        events = []
        with patch("socket.create_connection", return_value=fake):
            with tcast.TCastClient("192.0.2.20", mode="auto") as tv:
                self.assertTrue(tv.encrypted)
                tv.install_apk("https://example.com/global.apk", "com.example.app", "Demo",
                               timeout=5, on_progress=lambda st, p: events.append((st, p)))
        self.assertIn(("installed", 100), events)
        self.assertIn(("downloading", 50), events)
        self.assertTrue(any(c.startswith("223>>INSTALL>>com.example.app") for c in fake.decoded_cmds))

    def test_force_plaintext_mode_keeps_legacy_handshake(self):
        fake = FakeSock([("159>>1>>0", ["159>>OK"]), ("150>>", ["150>>YES"])])
        with patch("socket.create_connection", return_value=fake):
            with tcast.TCastClient("192.0.2.10", mode="plaintext") as tv:
                self.assertFalse(tv.encrypted)
                self.assertIn("YES", tv.ping())

    def test_key_keycodes_and_home_branch(self):
        fake = FakeSecureSock(encrypt_flag="", ignore_legacy=False, send_mixed_plaintext=False)
        with patch("socket.create_connection", return_value=fake):
            with tcast.TCastClient("192.0.2.24", mode="auto") as tv:
                tv.key("up")
                tv.key("ok")
                tv.key("back")
                tv.key("mute")
                tv.key("volup")
                tv.key("voldown")
                tv.key("power")
                tv.key("42")
                # Explicitly clear function_code[15] first -> Home uses 19
                tv.function_code = "0" * 40
                tv.key("home")
                # Simulate TV advertising function_code[15] == '1' -> Home uses 45
                tv.function_code = "0" * 15 + "1" + "0" * 20
                tv.key("home")
        self.assertEqual(fake.received_keys, [
            "149>>11", "149>>15", "149>>16", "149>>23", "149>>21", "149>>22",
            "149>>20", "149>>42", "149>>19", "149>>45",
        ])


class FakeUdpSock:
    def __init__(self, scripted_replies=None):
        self.sent = []  # list of (data, addr)
        self.bound_port = None
        self.closed = False
        self._queue = list(scripted_replies or [])

    def setsockopt(self, *a):
        pass

    def bind(self, addr):
        self.bound_port = addr[1]

    def settimeout(self, t):
        pass

    def sendto(self, data, addr):
        self.sent.append((bytes(data), addr))
        return len(data)

    def recvfrom(self, n):
        if self._queue:
            item = self._queue.pop(0)
            if isinstance(item, Exception):
                raise item
            return item
        raise tcast.socket.timeout()

    def close(self):
        self.closed = True


class TCastWakeAndDiscoveryTests(unittest.TestCase):
    def test_wake_on_lan_official_port_7778_and_magic_packet(self):
        fake = FakeUdpSock()
        mac = "AA:BB:CC:DD:EE:FF"
        with patch("socket.socket", return_value=fake):
            n = tcast.wake_on_lan(mac, broadcast="192.0.2.255", port=7778, count=5, interval=0)
        self.assertEqual(n, 6)  # 1 standard port-9 fallback + 5 official port-7778 packets
        p9 = [x for x in fake.sent if x[1] == ("192.0.2.255", 9)]
        p7778 = [x for x in fake.sent if x[1] == ("192.0.2.255", 7778)]
        self.assertEqual(len(p9), 1)
        self.assertEqual(len(p7778), 5)
        for pkt, _ in fake.sent:
            self.assertEqual(len(pkt), 102)
            self.assertEqual(pkt[:6], b"\xff" * 6)
            self.assertEqual(pkt[6:], bytes.fromhex("AABBCCDDEEFF") * 16)
        self.assertTrue(fake.closed)
        with self.assertRaises(tcast.TCastError):
            tcast.parse_mac("not-a-mac")

    def test_udp_discover_two_step_and_mac_unescape(self):
        fc = "1" * 20 + "0" * 20
        # field0=protocol '6', field1=ts, field2=name ('Living&#058TV'), field3='TV',
        # field4=kind '1', extra: [0]='x', [1]=functionCode, [2]='0', [3]=MAC with &#058, NUL at end
        tv_pkt = (
            "6:1730000000000:Living&#058Room TV:TV:1:"
            "x:%s:0:AA&#058BB&#058CC&#058DD&#058EE&#058FF\x00" % fc
        ).encode("utf-8")
        # Non-TV packet (another phone) must be ignored
        phone_pkt = b"1:1730000000001:SomePhone:PHONE:1:x:0:0:0\x00"
        fake = FakeUdpSock(scripted_replies=[
            (phone_pkt, ("192.0.2.99", 6537)),
            (tv_pkt, ("192.0.2.55", 6537)),
        ])
        with patch("socket.socket", return_value=fake):
            devs = tcast.discover(timeout=0.6, client_name="MyPC", broadcast_addrs=["192.0.2.255"])
        self.assertEqual(len(devs), 1)
        d = devs[0]
        self.assertEqual(d["ip"], "192.0.2.55")
        self.assertEqual(d["protocol_version"], "6")
        self.assertEqual(d["name"], "Living:Room TV")
        self.assertEqual(d["function_code"], fc)
        self.assertEqual(d["mac"], "AA:BB:CC:DD:EE:FF")

        # Broadcast probe format matches official client string layout
        bcasts = [(pkt, addr) for pkt, addr in fake.sent if addr[1] == 6537 and addr[0] == "192.0.2.255"]
        self.assertTrue(bcasts)
        btxt = bcasts[0][0].decode("utf-8")
        self.assertTrue(btxt.startswith("1:"))
        self.assertTrue(btxt.endswith(":0:0\x00"))
        bparts = btxt.split(":")
        self.assertEqual(bparts[3], "PHONE")
        self.assertEqual(bparts[4], "1")

        # Client must have unicast-replied kind=3 confirmation back to TV's source port
        acks = [(pkt, addr) for pkt, addr in fake.sent if addr == ("192.0.2.55", 6537)]
        self.assertTrue(acks, "expected unicast confirmation sent to TV source port")
        aparts = acks[0][0].decode("utf-8").split(":")
        self.assertEqual(aparts[3], "PHONE")
        self.assertEqual(aparts[4], "3")
        self.assertTrue(fake.closed)


if __name__ == "__main__":
    unittest.main()
