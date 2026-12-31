# T-Cast TV Helper

[简体中文](README.zh-CN.md) | English

A Python client and CLI for the **T-Cast / MagiConnect** LAN protocol used by TCL / FFalcon / **ThunderBird (雷鸟)** Android TVs (TCP port **6553**).

Lets you list apps, launch activities and push-install APKs from your PC over Wi-Fi — **no ADB, no USB A-to-A cable, no TV developer-mode toggle required**. Supports both plaintext sessions (common on CN firmware) and AES-128-CBC sessions (used by global MagiConnect / T-Cast firmware).

## Compatibility matrix (honest status)

| Device family / firmware | Status | Notes |
|---|---|---|
| CN ThunderBird / FFalcon Android TV (plaintext `159>>1>>0`) | **Verified on real hardware** | Tested on **ThunderBird 65R795C** (MT9655, Android 14, firmware `V8-0015T11-LF1V487`): ping, app list, launch, APK install |
| Global TCL Android TV / Google TV (MagiConnect, AES-128-CBC or plaintext) | **Protocol implemented — pending real-device verification** | Handshake format, field offsets and AES-128-CBC parameters verified against the official MagiConnect Android app (`com.magiconnect.tcast` v2.0.207) and its native `libjnitool.so`. Not yet claimed as "tested worldwide" until confirmed on global sets |
| Roku OS TVs (many overseas TCL Roku TVs) | **Not supported** | Roku OS is not Android TV and does not run the T-Cast service on TCP 6553. Roku uses its own HTTP-based ECP protocol (port 8060), which this tool does not speak |

This is a clean-room Python implementation. It contains **no proprietary TCL code or binaries**.

## Features

- TCP 4-byte big-endian length-prefixed framing (`TCP_NODELAY` enabled)
- Three session modes (`--mode auto|plaintext|encrypted`, env `TCAST_MODE`):
  - `auto` (default): tries legacy plaintext `159>>1>>0` first; if the TV's `159` identity reply requests AES (field index `6` == `1`, per official SDK), switches to AES-128-CBC. If legacy handshake is ignored, reconnects with the official 6-field identity hello `159>>{name}>>1>>{client_id}>>1>>1`.
  - `plaintext`: forces unencrypted session (`159>>1>>0`).
  - `encrypted`: sends official identity hello and forces AES-128-CBC for subsequent non-159 commands.
- **Official encryption boundary rules**: `159` handshakes are always sent as plaintext even in AES mode; incoming frames are decoded **per frame** (plaintext and AES frames can be mixed, including JSON `{...}` frames).
- Heartbeat keep-alive during long operations (`150>>`, plus `234>>` fallback); `ping` accepts any valid protocol reply as liveness, not only `150>>YES`
- `info` command: print TV identity fields from the `159` reply (software version, device model, MAC, TV store/region, function code, negotiated encryption)
- `key` remote control: D-pad, OK, Back, Home, Menu, Power, Volume +/-, Mute, Channel +/- via official `149>>{code}` key codes (Home automatically selects 19 or 45 based on official `function_code` branch)
- `wake` Wake-on-LAN: official UDP **7778** 102-byte magic packet (5 packets, plus 1 standard UDP port 9 fallback), wakes a powered-off TV without needing TCP 6553
- `discover` LAN auto-discovery: official **UDP 6537** two-step handshake (broadcast request + unicast confirmation) finds TVs on your subnet along with MAC, name and protocol version
- List installed apps (`223>>GET`), launch activities (`263>>1>>...`), push-install APKs with progress (`223>>INSTALL...`)

## Requirements

- Python **3.8+**
- Plaintext mode and Windows AES mode use **only the standard library** (Windows CNG `bcrypt.dll` is built into Windows)
- On **macOS / Linux**, AES mode uses `cryptography` if installed (`pip install cryptography`), and automatically falls back to the system `openssl` CLI if `cryptography` is absent
- PC and TV on the same LAN, with TCP port `6553` reachable on the TV

## Quick start (CLI)

```bash
# 0. (Optional) Auto-negotiated mode is default; force AES if needed:
python tcast.py --host 192.168.1.100 --mode encrypted ping

# 1. Check connectivity & view negotiated mode / TV info
python tcast.py --host 192.168.1.100 ping
python tcast.py --host 192.168.1.100 info

# 2. List installed apps
python tcast.py --host 192.168.1.100 apps

# 3. Launch an app (pass --activity if default resolution fails)
python tcast.py --host 192.168.1.100 launch com.androidfung.drminfo \
  --activity com.androidfung.drminfo.TvActivity

# 4. Install an APK hosted at a URL the TV can download
python tcast.py --host 192.168.1.100 install https://example.com/DRMInfo.apk \
  --package com.androidfung.drminfo --label "DRM Info" --version 532 --size-mb 6

# 5. Remote control keys (up/down/left/right/ok/back/home/menu/power/volup/voldown/mute/chup/chdown)
python tcast.py --host 192.168.1.100 key ok
python tcast.py --host 192.168.1.100 key volup --count 3

# 6. Auto-discover TVs on the LAN (no --host required)
python tcast.py discover

# 7. Wake a powered-off TV (needs TV MAC, no --host required)
python tcast.py wake --mac AA:BB:CC:DD:EE:FF

# 8. Send any raw T-Cast command
python tcast.py --host 192.168.1.100 raw "223>>GET"
```

Set `TCAST_HOST=192.168.1.100` in your environment to omit `--host`. Use `--client-name "MyPC"` to change the device name announced in the handshake.

## Library usage

```python
from tcast import TCastClient

with TCastClient("192.168.1.100", mode="auto") as tv:
    print("encrypted session:", tv.encrypted)
    print("tv info:", tv.tv_info)
    print(tv.ping())
    tv.key("ok")  # remote key press (discover / wake_on_lan are module helpers)
    tv.launch("com.androidfung.drminfo", "com.androidfung.drminfo.TvActivity")
    tv.install_apk(
        "https://example.com/DRMInfo.apk",
        pkg="com.androidfung.drminfo",
        label="DRM Info",
        version_code="532",
        size_mb="6",
        on_progress=lambda stage, pct: print(stage, pct),
    )
```

## Important notes & limitations (measured on real hardware)

- **The TV downloads the URL itself.** Pass an `http://` or `https://` link reachable from the TV. On our CN test unit, URLs pointing to a temporary HTTP server on a LAN PC were not fetched by the TV's installer service, whereas a public HTTPS link downloaded normally.
- **Watch the TV screen during installation.** Some firmware builds show an on-screen confirmation dialog; accept it with the physical remote. First-time connections on global sets may also trigger a TV-side pairing prompt (handled in protocol as status messages `285`).
- **Launcher / HOME apps are rejected.** APKs declaring `android.intent.category.HOME` were refused by our test TV (`denied`).
- **Split APKs (XAPK / APKS) must be merged and re-signed** into one APK signed with a single key before installation.

## Protocol quick reference

Frames are `4-byte big-endian length` + payload, fields separated by `>>`.

| Message | Meaning |
|---|---|
| `159>>1>>0` | Legacy plaintext handshake (CN firmware) |
| `159>>{name}>>1>>{client_id}>>1>>1` | Official 6-field identity handshake (always sent in plaintext) |
| `159` reply layout | `[0]=159`, `[1]=clientType`, `[2]=appVer:code`, `[3]=softwareVersion`, `[4]=deviceNum`, `[5]=MAC`, `[6]=encrypt flag ('' or non-1 => plaintext, '1' => AES-128-CBC)` |
| AES-128-CBC parameters | Key `tnscreentnscreen` (16 ASCII bytes), IV hex `1234567890abcdef1234567890abcdef` (16 bytes: `0x12,0x34,...,0xef` x2), `AES/CBC/PKCS5Padding`. Length prefix is the **ciphertext byte length** (multiple of 16). Only `159` stays plaintext when AES is active |
| `150>>` / `234>>` | Keep-alive / heartbeat probes |
| `149>>{code}` | Remote key: up=11, down=12, left=13, right=14, ok=15, back=16, menu=18, home=19 (or 45), power=20, volup=21, voldown=22, mute=23, chup=27, chdown=28 |
| UDP 6537 broadcast | TV discovery (official two-step broadcast/unicast handshake) |
| UDP 7778 magic packet | Official Wake-on-LAN target port (TCP 6553 is closed when TV is off) |
| `285` | Pairing / connection status push (JSON `status` or `status=...`, `status=2` means rejected by TV) |
| `223>>GET` | Request installed app list |
| `263>>1>>{"action":...,"component":{"pkg":...,"cls":...}}` | Start activity |
| `223>>INSTALL>>pkg>>label>>url>>2>>ver>>sizeMB>>>>path_md5` | Start install (`path_md5` = hex MD5 of the URL string) |

## Tests

Offline unit tests (mocked sockets and mock AES-capable TV, no hardware needed):

```bash
python -m unittest discover -s tests -v
```

## Disclaimer

Unofficial, clean-room interoperability client. Protocol parameters were determined from local network observation on a personally owned TV and interoperability analysis of the publicly distributed MagiConnect Android application. This project is not affiliated with or endorsed by TCL, MagiConnect, FFalcon or ThunderBird. Use it on your own devices and within your own network.

## License

MIT — Copyright (c) 2026 NanFeng (Yufeng Studio).
