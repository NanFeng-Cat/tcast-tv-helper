# T-Cast TV Helper

[简体中文](README.zh-CN.md) | English

A tiny, zero-dependency Python client for the **T-Cast** LAN protocol used by TCL / FFalcon / **雷鸟 (ThunderBird)** Android TVs (TCP port **6553**).

Lets you list apps, launch activities and push-install APKs from your PC over Wi-Fi — **no ADB, no USB A-to-A cable, no TV developer-mode toggle required**.

Tested on a **ThunderBird / FFalcon 65R795C** (MT9655, Android 14, firmware `V8-0015T11-LF1V487`). Other TCL/雷鸟 models with T-Cast service on port 6553 may work, but are untested.

## Features

- TCP length-prefixed framing and T-Cast handshake (`159>>1>>0`)
- Automatic heartbeat keep-alive during long installs (`150>>` → `150>>YES`)
- List installed apps (`223>>GET`)
- Launch an app via Android intent (`263>>1>>...`)
- Push-install an APK from an HTTP(S) URL with download progress and state tracking (`223>>INSTALL...`)
- Clean library API (`TCastClient`) and command-line interface

## Requirements

- Python **3.8+** (standard library only — nothing to `pip install`)
- PC and TV on the same LAN, with TCP port `6553` reachable on the TV

## Quick start (CLI)

```bash
# 1. Check connectivity
python tcast.py --host 192.168.1.100 ping

# 2. List installed apps
python tcast.py --host 192.168.1.100 apps

# 3. Launch an app (pass --activity if default launch does not resolve)
python tcast.py --host 192.168.1.100 launch com.androidfung.drminfo \
  --activity com.androidfung.drminfo.TvActivity

# 4. Install an APK hosted at a URL the TV can download
python tcast.py --host 192.168.1.100 install https://example.com/DRMInfo.apk \
  --package com.androidfung.drminfo --label "DRM Info" --version 532 --size-mb 6

# 5. Send any raw T-Cast command for tinkering
python tcast.py --host 192.168.1.100 raw "223>>GET"
```

Set `TCAST_HOST=192.168.1.100` in your environment so you can omit `--host` every time.

## Library usage

```python
from tcast import TCastClient

with TCastClient("192.168.1.100") as tv:
    print(tv.ping())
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

- **The TV downloads the URL itself.** Pass an `http://` or `https://` link that the TV can actually reach. On our test unit, URLs pointing to a temporary HTTP server on a LAN PC were **not** fetched by the TV's installer service, whereas a public HTTPS link downloaded normally.
- **Watch the TV screen during installation.** On some firmware builds the TV shows an on-screen confirmation dialog. If installation stalls, look at the TV and accept it with the remote. Keeping the script running maintains the heartbeat.
- **Launcher / HOME apps are rejected.** APKs declaring `android.intent.category.HOME` were refused by the TV installer (`denied`).
- **Split APKs (XAPK / APKS) must be merged and re-signed** into a single APK with one consistent signing key before the TV can install them.
- **Screenshots (`225>>`) are firmware-dependent.** Some firmware returns a local HTTP screenshot URL, but on our test build the temporary image server port refused connections. This tool intentionally does not advertise screenshot support.
- Non-TV (phone-only) apps may need `--category android.intent.category.LAUNCHER` when launching.

## Protocol quick reference

Frames are `4-byte big-endian length` + `UTF-8 payload`, with `>>` separating fields.

| Message | Meaning |
|---|---|
| `159>>1>>0` | Handshake (sent on connect) |
| `150>>` / `150>>YES` | Heartbeat ping / pong |
| `223>>GET` | Request installed apps list |
| `263>>1>>{"action":...,"component":{"pkg":...,"cls":...}}` | Start activity |
| `223>>INSTALL>>pkg>>label>>url>>2>>ver>>sizeMB>>>>path_md5` | Start install (`path_md5` = hex MD5 of the URL string) |
| `223>>PROGRESS>>pkg>>...` | Progress / result (`1` downloading, `3` installing, `5` installed, `2` failed, `4` refused) |

## Tests

Offline unit tests (mocked sockets, no TV needed):

```bash
python -m unittest discover -s tests -v
```

## Disclaimer

Unofficial protocol notes derived from local network observation of a personal TV. This project is not affiliated with or endorsed by TCL, FFalcon or ThunderBird. Use it on your own devices and within your own network.

## License

MIT — Copyright (c) 2026 NanFeng (Yufeng Studio).
