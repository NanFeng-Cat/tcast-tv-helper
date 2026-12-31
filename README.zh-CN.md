# T-Cast TV Helper · TCL / 雷鸟电视局域网助手

[English](README.md) | 简体中文

一个 Python 命令行工具 + 库，走 TCL / FFalcon / **雷鸟（ThunderBird）**电视内置的 **T-Cast / MagiConnect** 局域网协议（TCP **6553** 端口）。

不用 ADB、不用 USB A 对 A 线、不用进工程菜单开调试——**电脑和电视在同一个局域网里**，就能查应用、拉起应用、远程推送安装 APK。同时支持明文会话（多见于国行固件）与 AES-128-CBC 加密会话（海外 MagiConnect / 国际版 T-Cast 固件）。

## 兼容性矩阵（实话实说，不吹「全球通用」）

| 设备 / 固件类型 | 当前状态 | 说明 |
|---|---|---|
| 国行雷鸟 / FFalcon Android 电视（明文 `159>>1>>0`） | **真机实测通过** | 实测机型 **雷鸟 65R795C**（MT9655、Android 14、固件 `V8-0015T11-LF1V487`）：心跳、查应用、拉起应用、推装 APK 全部实测通过 |
| 海外 TCL Android TV / Google TV（MagiConnect 协议，AES-128-CBC 或明文） | **协议层已按官方实现适配，待海外真机验证** | 握手格式、字段偏移、AES 密钥与 IV 均已对照官方 MagiConnect 安卓版（`com.magiconnect.tcast` v2.0.207）及其原生库 `libjnitool.so` 核实；未在海外真机实测前不标榜「全球通用」 |
| Roku OS 电视（不少海外 TCL 电视是 Roku 系统） | **不支持** | Roku OS 不是安卓电视，没有 TCP 6553 的 T-Cast 服务；Roku 用的是自家基于 HTTP 的 ECP 协议（8060 端口），本工具不讲这套协议 |

本项目为独立的 Python 净室实现，**不包含任何 TCL 专有代码或二进制文件**。

## 功能

- TCP 4 字节大端长度前缀封包（开启 `TCP_NODELAY`）
- 三种会话模式（`--mode auto|plaintext|encrypted`，或环境变量 `TCAST_MODE`）：
  - `auto`（默认）：先发国行验证过的明文 `159>>1>>0`；若电视回的 `159` 身份帧第 7 段（索引 `6`，官方 SDK 定义位置）为 `1`，自动切到 AES-128-CBC；若 `159>>1>>0` 被电视忽略无回包，自动重连发官方 6 段身份握手 `159>>{设备名}>>1>>{客户端ID}>>1>>1`。
  - `plaintext`：强制走 `159>>1>>0` 明文模式。
  - `encrypted`：发明文官方 6 段身份握手后，强制后续非 159 指令走 AES-128-CBC。
- **对齐官方的加解密边界规则**：即使在 AES 模式下，所有 `159` 报文依然明文发送；接收端**逐帧自适应**（明文与密文帧可混收，也支持 `{...}` 开头的 JSON 状态帧）。
- 长任务自动心跳保活（`150>>`，带 `234>>` 兜底）；`ping` 收到任意有效协议回包即判定链路存活（不局限于 `150>>YES`）。
- `info` 命令：打印握手拿到的电视身份信息（固件版本、设备型号、MAC、区域商店、功能码、是否启用加密会话）。
- `key` 遥控按键：方向、确定、返回、主页、菜单、电源、音量±、静音、频道±（官方 `149>>{键码}` 键码表；Home 键按官方 `functionCode` 分支自动选 19 或 45）。
- `wake` 网络唤醒（WOL）：按官方做法向 **UDP 7778** 发送 102 字节魔术包（同时兼容发一次标准 UDP 9），无需电视开机即可唤醒。
- `discover` 局域网自动发现：按官方 **UDP 6537** 两步握手（广播请求 + 单播确认）自动找出同网段的电视及 MAC、名称和协议版本。
- 查应用（`223>>GET`）、启动应用（`263>>1>>...`）、带进度推送安装 APK（`223>>INSTALL...`）。

## 环境要求

- Python **3.8+**
- 明文模式和 **Windows 下的 AES 模式只用标准库**（调用 Windows 自带的 `bcrypt.dll` 加密接口，无需 pip 装包）
- **macOS / Linux** 的 AES 模式优先用 `cryptography`（可选 `pip install cryptography`），没装会自动调用系统自带的 `openssl` 命令
- 电脑与电视在同一局域网，且电视的 TCP 6553 端口可达

## 命令行用法

```bash
# 1. 测连通 + 查看电视身份信息与会话加密状态
python tcast.py --host 192.168.1.100 ping
python tcast.py --host 192.168.1.100 info

# 2. 查已安装应用
python tcast.py --host 192.168.1.100 apps

# 3. 启动应用（建议带 Activity 类名）
python tcast.py --host 192.168.1.100 launch com.androidfung.drminfo \
  --activity com.androidfung.drminfo.TvActivity

# 4. 推送安装 APK（链接必须是电视自己能访问到的）
python tcast.py --host 192.168.1.100 install https://example.com/DRMInfo.apk \
  --package com.androidfung.drminfo --label "DRM Info" --version 532 --size-mb 6

# 5. 遥控按键（方向/确定/返回/主页/音量加减/静音/电源等）
python tcast.py --host 192.168.1.100 key ok
python tcast.py --host 192.168.1.100 key volup --count 3

# 6. 自动搜索局域网内的电视（不需要 --host）
python tcast.py discover

# 7. 唤醒已关机的电视（需要电视 MAC，不需要 --host）
python tcast.py wake --mac AA:BB:CC:DD:EE:FF

# 8. 发任意原始指令调试
python tcast.py --host 192.168.1.100 raw "223>>GET"

# 如遇自动协商异常，可强制加密或强制明文：
python tcast.py --host 192.168.1.100 --mode encrypted ping
python tcast.py --host 192.168.1.100 --mode plaintext ping
```

设置环境变量 `TCAST_HOST=192.168.1.100` 可省略 `--host`；用 `--client-name "MyPC"` 修改握手上报的客户端名称。

## 作为 Python 库调用

```python
from tcast import TCastClient

with TCastClient("192.168.1.100", mode="auto") as tv:
    print("当前是否加密会话:", tv.encrypted)
    print("电视信息:", tv.tv_info)
    print(tv.ping())
    tv.key("ok")  # 遥控按键（discover / wake_on_lan 可直接从 tcast 导入）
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

## 实测踩坑与限制（国行真机实测结论）

- **APK 是电视自己去下载的，不是你电脑传过去的。** 实测中发现指向局域网电脑临时 HTTP 服务的链接，国行测试机的安装服务不发起请求；换公网 HTTPS 直链就正常下载。海外固件未逐一实测此行为。
- **安装中途看一眼电视屏幕。** 部分固件会弹确认框，需要拿遥控器点确认；海外机型首次连接可能弹出配对授权提示（协议中对应 `285` 状态推送）。
- **带桌面（HOME）属性的 APK 会被拒装。** 国行测试机上声明了 `android.intent.category.HOME` 的包实测返回 `denied`。
- **分包（XAPK / APKS）要先合并重签成单个 APK**，使用同一签名密钥。

## 协议速查

封包格式：`4 字节大端长度` + 载荷，字段间用 `>>` 分隔。

| 报文 | 含义 |
|---|---|
| `159>>1>>0` | 简写明文握手（国行常见） |
| `159>>{设备名}>>1>>{客户端ID}>>1>>1` | 官方 6 段身份握手（始终明文发送） |
| `159` 回包字段布局 | `[0]=159`、`[1]=clientType`、`[2]=版本名:版本号`、`[3]=电视固件版本`、`[4]=设备型号`、`[5]=MAC`、`[6]=加密标志（空或非 1 为明文，'1' 为 AES-128-CBC）` |
| AES-128-CBC 参数 | Key 为 ASCII `tnscreentnscreen`（16 字节），IV 十六进制 `1234567890abcdef1234567890abcdef`（16 字节 `0x12,0x34,...,0xef` 重复两次），`AES/CBC/PKCS5Padding`；4 字节长度头写的是**密文长度**（16 的倍数）；加密模式下只有 `159` 保持明文 |
| `150>>` / `234>>` | 心跳 / 保活探测 |
| `149>>{键码}` | 遥控按键：上11 下12 左13 右14 确定15 返回16 菜单18 主页19(或45) 电源20 音量+21 音量-22 静音23 频道+27 频道-28 |
| UDP 6537 广播 | 设备自动发现（官方两步广播/单播确认握手） |
| UDP 7778 魔术包 | 官方 Wake-on-LAN 唤醒（关机时 TCP 6553 是断开的，需用 WOL） |
| `285` | 配对 / 连接状态推送（JSON `status` 或 `status=...`，`status=2` 表示电视端拒绝） |
| `223>>GET` | 请求已安装应用列表 |
| `263>>1>>{"action":...,"component":{"pkg":...,"cls":...}}` | 启动 Activity |
| `223>>INSTALL>>pkg>>label>>url>>2>>ver>>sizeMB>>>>path_md5` | 开始安装（`path_md5` = URL 字符串的 MD5 十六进制） |

## 测试

离线单元测试（模拟 socket 与模拟 AES 电视，无需真机）：

```bash
python -m unittest discover -s tests -v
```

## 免责声明

非官方互操作性客户端。协议参数整理自自有电视的局域网通信观察以及对公开分发的 MagiConnect 安卓应用的互操作性分析，不包含其专有源码或二进制。本项目与 TCL、MagiConnect、FFalcon、雷鸟无任何隶属或背书关系。请仅在你自己拥有或获授权的设备与网络中使用。

## License

MIT — Copyright (c) 2026 NanFeng (Yufeng Studio).
