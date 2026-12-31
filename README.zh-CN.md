# T-Cast TV Helper · 雷鸟/TCL 电视局域网助手

[English](README.md) | 简体中文

一个零第三方依赖的 Python 小工具，走 TCL / FFalcon / **雷鸟（ThunderBird）**电视内置的 **T-Cast** 局域网协议（TCP **6553** 端口）。

不用 ADB、不用 USB A 对 A 线、不用进工程菜单开调试——**电脑和电视在同一个局域网里**，就能给电视查应用、拉起应用、远程推送安装 APK。

已在 **雷鸟 65R795C**（MT9655 芯片、Android 14、固件 `V8-0015T11-LF1V487`）上实测通过。其它开有 6553 端口的 TCL / 雷鸟机型理论上可用，但未逐一实测。

## 功能

- T-Cast 长度前缀帧封包与握手（`159>>1>>0`）
- 长任务自动心跳保活（`150>>` → `150>>YES`）
- 获取已安装应用列表（`223>>GET`）
- 按包名 / Activity 启动应用（`263>>1>>...`）
- 推送公网/可达 URL 的 APK 安装包，实时显示下载进度与安装状态（`223>>INSTALL...`）
- 既能当命令行工具直接跑，也能当 Python 库（`TCastClient`）调

## 环境要求

- Python **3.8 及以上**（纯标准库，不用 pip 装任何包）
- 电脑与电视处于同一局域网，且能连通电视的 6553 端口

## 命令行用法

```bash
# 1. 测连通（有回 150>>YES 就是通的）
python tcast.py --host 192.168.1.100 ping

# 2. 查已安装应用
python tcast.py --host 192.168.1.100 apps

# 3. 启动应用（建议带上 Activity 类名，省得系统解析不到）
python tcast.py --host 192.168.1.100 launch com.androidfung.drminfo \
  --activity com.androidfung.drminfo.TvActivity

# 4. 推送安装 APK（链接必须是电视自己能下载到的）
python tcast.py --host 192.168.1.100 install https://example.com/DRMInfo.apk \
  --package com.androidfung.drminfo --label "DRM Info" --version 532 --size-mb 6

# 5. 发任意原始指令调试
python tcast.py --host 192.168.1.100 raw "223>>GET"
```

把环境变量 `TCAST_HOST=192.168.1.100` 设上以后，命令里可以省掉 `--host`。

## 作为 Python 库调用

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

## 实测踩坑与限制（都是真机试出来的）

- **APK 是电视自己去下载的，不是你电脑传过去的。** 链接必须是电视网络能访问到的 `http(s)://`。实测中发现：**指向局域网电脑临时 HTTP 服务的链接，电视安装服务根本不发起请求**；换公网 HTTPS 直链就正常下载安装。所以推荐传到对象存储、图床附件或 GitHub Release 再填链接。
- **安装中途看一眼电视屏幕。** 部分固件推送后会在电视上弹确认框，卡住不动就拿遥控器点确认。脚本运行期间会自动发心跳，别关窗口。
- **带桌面（HOME）属性的 APK 会被拒装。** 声明了 `android.intent.category.HOME` 的包实测返回 `denied`。
- **分包（XAPK / APKS）要先合并重签成单个 APK。** 否则电视安装器不认或报签名冲突。
- **截图指令（`225>>`）看机型脸色。** 有些固件会返回一个局域网图片链接，但在我们这台测试机上图片服务端口拒绝连接。所以本工具不把截图当稳定功能提供。
- 启动非 TV 原生（手机版）应用时，加上 `--category android.intent.category.LAUNCHER` 试试。

## 协议速查

封包格式：`4 字节大端长度` + `UTF-8 文本`，字段之间用 `>>` 分隔。

| 报文 | 含义 |
|---|---|
| `159>>1>>0` | 连接后的握手 |
| `150>>` / `150>>YES` | 心跳请求 / 应答 |
| `223>>GET` | 获取应用列表 |
| `263>>1>>{"action":...,"component":{"pkg":...,"cls":...}}` | 启动 Activity |
| `223>>INSTALL>>pkg>>label>>url>>2>>ver>>sizeMB>>>>path_md5` | 发起安装（`path_md5` 为 URL 字符串的 MD5 十六进制值） |
| `223>>PROGRESS>>pkg>>...` | 进度与结果（`1` 下载中、`3` 安装中、`5` 已安装、`2` 失败、`4` 被拒） |

## 运行测试

测试不需要真电视（用模拟 Socket 离线跑）：

```bash
python -m unittest discover -s tests -v
```

## 免责声明

本协议说明来自对个人自有电视局域网流量的观察与整理，非官方文档，与 TCL、FFalcon、雷鸟官方无任何隶属或背书关系。请只在自己拥有的设备和家庭网络中使用。

## 许可证

MIT — 版权所有 (c) 2026 NanFeng (Yufeng Studio)。
