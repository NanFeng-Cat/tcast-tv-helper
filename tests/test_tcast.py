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
        with tcast.TCastClient("192.0.2.10") as tv:
            with self.assertRaises(tcast.TCastError):
                tv.install_apk("file:///tmp/a.apk", "com.example.app")


if __name__ == "__main__":
    unittest.main()
