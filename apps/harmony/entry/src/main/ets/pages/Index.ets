import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import picker from '@ohos.file.picker';
import fs from '@ohos.file.fs';
import window from '@ohos.window';
import { DeviceGate, GateKind, GateResult } from '../gate/DeviceGate';
import { I18n, LangMode, LangItem, SITE_LANGS } from '../common/I18n';
import { WindowHolder } from '../entryability/EntryAbility';
import { TCastTcpClient } from '../protocol/TCastTcpClient';
import {
  DiscoveredDevice,
  InstallStatus,
  parseInstallStatus,
  TCastException
} from '../protocol/TCastProtocol';
import {
  discoverTVs,
  LocalApkServer,
  runProtocolSelfTest,
  sendWakeOnLan
} from '../protocol/LanHelpers';

@Entry
@Component
struct Index {
  // Preview build sets this true via build script patch; formal package keeps false (full gate).
  private readonly PREVIEW_MODE: boolean = false;

  private client: TCastTcpClient = new TCastTcpClient();
  private gate: DeviceGate = new DeviceGate(false);
  private apkServer: LocalApkServer = new LocalApkServer();
  private i18nObj: I18n = new I18n();

  @State private dark: boolean = true;
  @State private gateKind: number = GateKind.CHECKING;
  @State private gateDetail: string = '';
  @State private formCode: string = 'slab';
  @State private formSource: string = 'sys';
  @State private isTriFold: boolean = false;
  @State private modelSummary: string = '';

  @State private langMode: number = LangMode.AUTO;
  @State private langRev: number = 0;
  @State private showLangMenu: boolean = false;

  @State private splashVisible: boolean = false;
  @State private narrowTab: number = 0;
  @State private winW: number = 1280;

  // Splash animation state
  @State private spIconScale: number = 0.55;
  @State private spTextOp: number = 0;
  @State private spRingScale: number = 0.8;
  @State private spRingOp: number = 0.85;
  @State private spBarW: number = 8;
  @State private spRootOp: number = 1;

  // Unfold hint animation state
  @State private foldAngle: number = 78;

  @State private ip: string = '';
  @State private portText: string = '6553';
  @State private macText: string = '';
  @State private modeIndex: number = 0;
  @State private isConnected: boolean = false;
  @State private isBusy: boolean = false;
  @State private isDiscovering: boolean = false;
  @State private statusText: string = 'status_disconnected';
  @State private tvInfoText: string = '';

  @State private apps: string[] = [];
  @State private searchText: string = '';
  @State private pkgInput: string = '';
  @State private urlInput: string = '';

  @State private installStatus: string = '';
  @State private progressPct: number = 0;
  @State private installing: boolean = false;

  @State private logs: string[] = [];
  @State private foundLabels: string[] = [];
  private foundDevices: DiscoveredDevice[] = [];

  @State private wolNote: string = '';
  @State private selfTestText: string = '';

  private keepTimerId: number = -1;
  private keepBusy: boolean = false;
  private holdDelayId: number = -1;
  private holdTimerId: number = -1;
  private installTimeoutId: number = -1;
  private cancelInstallFlag: boolean = false;
  private lastPctLogged: number = -1;
  private serverCachePath: string = '';
  private splashTimerId: number = -1;
  private splashFinishId: number = -1;
  private gatePollTimerId: number = -1;
  private unfoldLoopActive: boolean = false;
  private unfoldTimerId: number = -1;
  private unfoldNextIsZero: boolean = false;

  aboutToAppear(): void {
    try {
      this.langMode = I18n.loadMode(getContext(this) as Context);
    } catch (e) {
      this.langMode = LangMode.AUTO;
    }
    this.i18nObj.setMode(this.langMode);
    this.gate = new DeviceGate(this.PREVIEW_MODE);
    this.gate.onFormResolved = () => {
      this.evaluateGateNow();
    };
    this.modelSummary = this.gate.modelSummary();
    this.gateKind = GateKind.CHECKING;
    this.evaluateGateNow();

    this.gate.registerFoldListener(() => {
      this.evaluateGateNow();
    });
    // Light polling catches hinge/fold changes even where callbacks are unavailable (e.g. containers).
    this.gatePollTimerId = setInterval(() => {
      this.evaluateGateNow();
    }, 1500);

    this.client.setDisconnectHandler(() => {
      this.handleDrop('disconnected');
    });
    this.log('T-Cast ArkUI native v1.2.0 started');
    this.log(this.modelSummary);
  }

  aboutToDisappear(): void {
    this.stopKeepalive();
    this.stopHoldTimers();
    this.stopSplashTimers();
    this.stopUnfoldLoop();
    if (this.gatePollTimerId !== -1) {
      clearInterval(this.gatePollTimerId);
      this.gatePollTimerId = -1;
    }
    this.gate.unregisterFoldListener();
    this.client.close();
    this.apkServer.stop();
  }

  private L(key: string): string {
    const rev = this.langRev;
    if (rev < 0) {
      return '';
    }
    return this.i18nObj.t(key);
  }

  private setLang(m: number): void {
    this.langMode = m;
    this.langRev = this.langRev + 1;
    this.i18nObj.setMode(m);
    try {
      I18n.saveMode(getContext(this) as Context, m);
    } catch (e) {}
  }

  private statusLabel(): string {
    return this.L(this.statusText);
  }

  private applyGateOrientation(kind: number): void {
    try {
      if (kind === GateKind.ALLOWED) {
        WindowHolder.setOrientation(window.Orientation.UNSPECIFIED);
      } else {
        WindowHolder.setOrientation(window.Orientation.PORTRAIT);
      }
    } catch (e) {}
  }

  private stopSplashTimers(): void {
    if (this.splashTimerId !== -1) {
      clearTimeout(this.splashTimerId);
      this.splashTimerId = -1;
    }
    if (this.splashFinishId !== -1) {
      clearTimeout(this.splashFinishId);
      this.splashFinishId = -1;
    }
  }

  private enterMainWithSplash(): void {
    this.stopSplashTimers();
    this.spIconScale = 0.55;
    this.spTextOp = 0;
    this.spRingScale = 0.8;
    this.spRingOp = 0.85;
    this.spBarW = 8;
    this.spRootOp = 1;
    this.splashVisible = true;

    this.splashTimerId = setTimeout(() => {
      try {
        animateTo({ duration: 850, curve: Curve.EaseOut }, () => {
          this.spIconScale = 1.0;
          this.spRingScale = 1.5;
          this.spRingOp = 0.0;
        });
        animateTo({ duration: 950, curve: Curve.EaseOut }, () => {
          this.spTextOp = 1;
          this.spBarW = 180;
        });
      } catch (e) {}
    }, 50);

    this.splashFinishId = setTimeout(() => {
      try {
        animateTo({ duration: 260, curve: Curve.EaseInOut }, () => {
          this.spRootOp = 0;
        });
      } catch (e) {}
      setTimeout(() => {
        this.splashVisible = false;
      }, 260);
    }, 1750);
  }

  private startUnfoldLoop(): void {
    if (this.unfoldLoopActive) {
      return;
    }
    this.unfoldLoopActive = true;
    this.foldAngle = 78;
    this.unfoldNextIsZero = true;
    this.tickUnfold();
  }

  private tickUnfold(): void {
    if (!this.unfoldLoopActive || this.gateKind !== GateKind.HINGE_NEEDS_OPEN) {
      this.unfoldLoopActive = false;
      return;
    }
    const target = this.unfoldNextIsZero ? 0 : 78;
    try {
      animateTo({ duration: 1350, curve: Curve.EaseInOut }, () => {
        this.foldAngle = target;
      });
    } catch (e) {
      this.foldAngle = target;
    }
    this.unfoldNextIsZero = !this.unfoldNextIsZero;
    const holdMs = target === 0 ? 1650 : 900;
    this.unfoldTimerId = setTimeout(() => {
      this.tickUnfold();
    }, holdMs);
  }

  private stopUnfoldLoop(): void {
    this.unfoldLoopActive = false;
    if (this.unfoldTimerId !== -1) {
      clearTimeout(this.unfoldTimerId);
      this.unfoldTimerId = -1;
    }
  }

  private evaluateGateNow(): void {
    const prevKind = this.gateKind;
    let r: GateResult;
    try {
      r = this.gate.evaluate();
    } catch (e) {
      // Never let gate evaluation crash the ability: fail closed to slab prompt.
      r = new GateResult(GateKind.UNSUPPORTED_SLAB, this.modelSummary, 'slab', 'sys', false, 0);
    }
    this.gateKind = r.kind;
    this.gateDetail = r.detail;
    this.formCode = r.formCode;
    this.formSource = r.sourceCode;
    this.isTriFold = r.isTriFold || r.formCode === 'trifold';
    this.modelSummary = this.gate.modelSummary();
    this.applyGateOrientation(r.kind);

    if (r.kind === GateKind.ALLOWED) {
      this.stopUnfoldLoop();
      if (prevKind !== GateKind.ALLOWED) {
        this.enterMainWithSplash();
      }
    } else if (r.kind === GateKind.HINGE_NEEDS_OPEN) {
      this.stopSplashTimers();
      this.splashVisible = false;
      this.startUnfoldLoop();
    } else {
      this.stopSplashTimers();
      this.splashVisible = false;
      this.stopUnfoldLoop();
    }
  }

  private log(line: string): void {
    const d = new Date();
    const hh = d.getHours().toString().padStart(2, '0');
    const mm = d.getMinutes().toString().padStart(2, '0');
    const ss = d.getSeconds().toString().padStart(2, '0');
    const next = this.logs.concat([`[${hh}:${mm}:${ss}] ${line}`]);
    if (next.length > 200) {
      this.logs = next.slice(next.length - 200);
    } else {
      this.logs = next;
    }
  }

  private toast(msg: string): void {
    try {
      promptAction.showToast({ message: msg, duration: 2200 });
    } catch (e) {}
  }

  private glassCardStyle(): string {
    return '';
  }

  // MARK: - Connection actions

  private modeName(): string {
    if (this.modeIndex === 1) {
      return this.L('mode_plain');
    }
    if (this.modeIndex === 2) {
      return this.L('mode_enc');
    }
    return this.L('mode_auto');
  }

  private modeCode(): string {
    if (this.modeIndex === 1) {
      return 'plaintext';
    }
    if (this.modeIndex === 2) {
      return 'encrypted';
    }
    return 'auto';
  }

  private async doConnect(): Promise<void> {
    if (this.isConnected) {
      await this.doDisconnect();
      return;
    }
    if (this.isBusy) {
      return;
    }
    const host = this.ip.trim();
    if (host.length === 0) {
      this.log('请先输入电视 IP，或点击「搜索」自动发现。');
      this.toast(this.L('toast_input_ip'));
      return;
    }
    let port = parseInt(this.portText.trim(), 10);
    if (isNaN(port) || port <= 0 || port > 65535) {
      port = 6553;
      this.portText = '6553';
    }
    this.isBusy = true;
    this.statusText = 'status_connecting';
    this.log(`连接电视 ${host}:${port}（${this.modeName()}）…`);
    try {
      await this.client.connect(host, port, this.modeCode(), 'T-Cast-Harmony');
      this.isConnected = true;
      this.statusText = 'status_connected';
      if (this.client.macAddress.length > 0) {
        this.macText = this.client.macAddress;
      }
      const modeTxt = this.client.encrypted ? 'AES 加密' : '明文会话';
      const typeTxt = this.client.tvType.length > 0 ? this.client.tvType : 'Android TV';
      const swTxt = this.client.softwareVersion.length > 0 ? ` 系统 ${this.client.softwareVersion}` : '';
      this.tvInfoText = `${typeTxt}${swTxt} · ${modeTxt}`;
      this.log(`握手成功（${this.tvInfoText}），正在读取应用列表…`);
      this.isBusy = false;
      this.startKeepalive();
      await this.refreshAppsInner();
    } catch (e) {
      await this.client.close();
      this.isConnected = false;
      this.isBusy = false;
      this.statusText = 'status_failed';
      const err = e as Error;
      this.log('连接失败：' + (err.message ? err.message : '未知错误'));
    }
  }

  private async doDisconnect(): Promise<void> {
    this.stopKeepalive();
    this.cancelInstallFlag = true;
    this.stopInstallMonitor();
    this.apkServer.stop().catch(() => {});
    await this.client.close();
    this.isConnected = false;
    this.isBusy = false;
    this.installing = false;
    this.statusText = 'status_disconnected';
    this.tvInfoText = '';
    this.log('已断开连接。');
  }

  private handleDrop(reason: string): void {
    if (!this.isConnected) {
      return;
    }
    this.stopKeepalive();
    this.stopInstallMonitor();
    this.apkServer.stop().catch(() => {});
    this.client.close().catch(() => {});
    this.isConnected = false;
    this.isBusy = false;
    this.installing = false;
    this.statusText = 'status_dropped';
    this.log(reason);
  }

  private startKeepalive(): void {
    this.stopKeepalive();
    this.keepTimerId = setInterval(() => {
      if (!this.isConnected || this.isBusy || this.installing || this.keepBusy) {
        return;
      }
      this.keepBusy = true;
      this.client.ping().then(() => {
        this.keepBusy = false;
      }).catch(() => {
        this.keepBusy = false;
        this.handleDrop('心跳无响应，连接已断开（可重新点击连接）。');
      });
    }, 10000);
  }

  private stopKeepalive(): void {
    if (this.keepTimerId !== -1) {
      clearInterval(this.keepTimerId);
      this.keepTimerId = -1;
    }
  }

  private doDiscover(): void {
    if (this.isDiscovering) {
      return;
    }
    this.isDiscovering = true;
    this.foundLabels = [];
    this.foundDevices = [];
    this.log('正在 UDP 6537 广播搜索电视（约 4 秒）…');
    discoverTVs(4000, (d: DiscoveredDevice) => {
      this.foundDevices = this.foundDevices.concat([d]);
      this.foundLabels = this.foundLabels.concat([`${d.name.length > 0 ? d.name : 'TV'} · ${d.ip}`]);
    }).then((devs: DiscoveredDevice[]) => {
      this.isDiscovering = false;
      if (devs.length === 0) {
        this.log('未收到广播回应。部分电视默认不应答广播，可直接手输 IP 连接。');
      } else {
        this.log(`搜索完成，发现 ${devs.length} 台电视`);
        if (this.ip.trim().length === 0) {
          this.ip = devs[0].ip;
          if (devs[0].mac.length > 0) {
            this.macText = devs[0].mac;
          }
        }
      }
    }).catch(() => {
      this.isDiscovering = false;
      this.log('UDP 广播搜索异常（可直接手输 IP 连接）。');
    });
  }

  private doWol(): void {
    const mac = this.macText.trim();
    if (mac.length === 0) {
      this.toast(this.L('toast_input_mac'));
      return;
    }
    this.wolNote = this.L('wol_sending');
    this.log(`向 ${mac} 发送 WOL 魔术包…`);
    sendWakeOnLan(mac).then(() => {
      this.wolNote = this.L('wol_sent');
      this.log('WOL 魔术包发送完成。');
    }).catch((e: Error) => {
      this.wolNote = this.i18nObj.tf('wol_fail', (e.message ? e.message : 'invalid MAC'));
      this.log(this.wolNote);
    });
  }

  private doKey(key: string): void {
    if (!this.isConnected) {
      return;
    }
    this.client.sendKeyFast(key).catch(() => {
      this.log(`按键 ${key} 发送失败`);
    });
  }

  // MARK: - Apps

  private async refreshAppsInner(): Promise<void> {
    if (!this.isConnected) {
      this.log(this.L('toast_connect_first'));
      return;
    }
    this.isBusy = true;
    try {
      const raw = await this.client.listAppsRaw();
      const pkgs = raw.length > 0 ? extractPkgs(raw) : [];
      this.apps = pkgs;
      this.log(`读取到 ${pkgs.length} 个应用包名。`);
    } catch (e) {
      this.log('读取应用列表失败：' + (e as Error).message);
    } finally {
      this.isBusy = false;
    }
  }

  private launchApp(pkg: string): void {
    if (!this.isConnected) {
      return;
    }
    this.client.launch(pkg).then(() => {
      this.log('已发送启动指令：' + pkg);
    }).catch((e: Error) => {
      this.log('启动失败：' + (e.message ? e.message : pkg));
    });
  }

  private filteredApps(): string[] {
    const q = this.searchText.trim().toLowerCase();
    if (q.length === 0) {
      return this.apps;
    }
    const out: string[] = [];
    for (let i = 0; i < this.apps.length; i++) {
      if (this.apps[i].toLowerCase().includes(q)) {
        out.push(this.apps[i]);
      }
    }
    return out;
  }

  // MARK: - Install

  private canInstall(): boolean {
    return this.isConnected && !this.installing && this.pkgInput.trim().length > 0;
  }

  private installFromUrl(): void {
    const url = this.urlInput.trim();
    const pkg = this.pkgInput.trim();
    if (!this.isConnected) {
      this.toast(this.L('toast_connect_first'));
      return;
    }
    if (!this.canInstall()) {
      this.installStatus = this.L('install_need_pkg');
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      this.installStatus = this.L('install_bad_url');
      return;
    }
    this.installStatus = this.L('install_sending_url');
    this.progressPct = 0;
    this.installing = true;
    this.log(`发送安装指令 (223>>INSTALL) → 包名 ${pkg}，来源 ${url}`);

    this.startInstallMonitor(pkg);
    this.client.sendInstallRequest(url, pkg, 'App', '10').catch((e: Error) => {
      this.failInstall(this.L('install_fail_prefix') + (e.message ? e.message : ''));
    });
  }

  private pickAndPushApk(): void {
    if (!this.canInstall()) {
      if (!this.isConnected) {
        this.toast(this.L('toast_connect_first'));
      } else if (this.pkgInput.trim().length === 0) {
        this.toast(this.L('toast_fill_pkg'));
      }
      return;
    }
    try {
      const docPicker = new picker.DocumentViewPicker(getContext(this));
      docPicker.select().then((uris: Array<string>) => {
        if (uris.length === 0) {
          return;
        }
        const uri = uris[0];
        this.installing = true;
        this.installStatus = this.L('install_prep_local');
        this.progressPct = 0;
        this.cancelInstallFlag = false;
        this.prepareAndPushLocal(uri, this.pkgInput.trim()).catch((e: Error) => {
          this.failInstall(this.L('install_fail_prefix') + (e.message ? e.message : ''));
        });
      }).catch(() => {
        this.log('已取消选择 APK 文件。');
      });
    } catch (e) {
      this.log('当前环境不支持文件选择器，请改用 URL 安装。');
      this.toast(this.L('toast_picker_na'));
    }
  }

  private async prepareAndPushLocal(uri: string, pkg: string): Promise<void> {
    this.log('已选择本地 APK，正在复制到应用缓存目录…');
    const src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    let dst: fs.File | null = null;
    let dstPath = '';
    let totalBytes = 0;
    try {
      const ctx = getContext(this) as Context;
      dstPath = ctx.cacheDir + '/tcast_push_' + Date.now().toString() + '.apk';
      dst = fs.openSync(dstPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      const st = fs.statSync(src.fd);
      totalBytes = st.size;
      const buf = new ArrayBuffer(65536);
      while (true) {
        const n = fs.readSync(src.fd, buf, { offset: 0, length: 65536 });
        if (n <= 0) {
          break;
        }
        // Write exact bytes read: writeSync with length option
        const sliceBuf = new ArrayBuffer(n);
        new Uint8Array(sliceBuf).set(new Uint8Array(buf).subarray(0, n), 0);
        fs.writeSync(dst.fd, sliceBuf, { length: n });
      }
    } finally {
      try { fs.closeSync(src); } catch (e) {}
      if (dst !== null) {
        try { fs.closeSync(dst); } catch (e) {}
      }
    }

    if (this.cancelInstallFlag) {
      this.installing = false;
      return;
    }

    this.serverCachePath = dstPath;
    const localIp = await this.client.getLocalIp();
    this.apkServer.start(dstPath, localIp).then((url: string) => {
      this.log(`局域网传输服务已就绪：${url}（${(totalBytes / 1048576).toFixed(2)} MB）`);
      this.startInstallMonitor(pkg);
      this.client.sendInstallRequest(url, pkg, 'App', (totalBytes / 1048576).toFixed(2)).catch((e: Error) => {
        this.failInstall(this.L('install_fail_prefix') + (e.message ? e.message : ''));
      });
    }).catch((e: Error) => {
      this.failInstall(this.L('install_fail_prefix') + (e.message ? e.message : ''));
    });
  }

  private startInstallMonitor(pkg: string): void {
    this.lastPctLogged = -1;
    this.client.setExtraListener((msg: string) => {
      if (!this.installing) {
        return;
      }
      const st: InstallStatus | null = parseInstallStatus(msg, pkg);
      if (st === null) {
        return;
      }
      if (st.kind === 'INSTALL' && st.code === 'denied') {
        this.failInstall(this.L('install_denied'));
        return;
      }
      if (st.kind !== 'PROGRESS') {
        return;
      }
      const segs = st.code.split(':');
      const code = segs[0];
      if (code === '1') {
        if (segs.length > 1) {
          const pct = parseInt(segs[1], 10);
          if (!isNaN(pct) && pct >= 0 && pct <= 100) {
            this.progressPct = pct;
            this.installStatus = this.i18nObj.tf('install_dl_pct', pct.toString());
            if (pct - this.lastPctLogged >= 10 || pct === 100) {
              this.lastPctLogged = pct;
              this.log(`电视下载进度：${pct}%`);
            }
          }
        }
      } else if (code === '3') {
        this.progressPct = 100;
        this.installStatus = this.L('install_tv_installing');
        this.log('电视开始安装。若电视屏幕出现确认提示，请用电视遥控器确认。');
      } else if (code === '5') {
        this.finishInstallOk(pkg);
      } else if (code === '2') {
        this.failInstall(this.L('install_fail_dl'));
      } else if (code === '4') {
        this.failInstall(this.L('install_fail_pkg'));
      } else if (st.code.toLowerCase().includes('confirm')) {
        this.installStatus = this.L('install_wait_confirm');
      }
    });

    this.installTimeoutId = setTimeout(() => {
      if (this.installing) {
        this.failInstall(this.L('install_timeout'));
      }
    }, 300000);
  }

  private stopInstallMonitor(): void {
    this.client.setExtraListener(null);
    if (this.installTimeoutId !== -1) {
      clearTimeout(this.installTimeoutId);
      this.installTimeoutId = -1;
    }
    this.apkServer.stop().catch(() => {});
    if (this.serverCachePath.length > 0) {
      try {
        fs.unlinkSync(this.serverCachePath);
      } catch (e) {}
      this.serverCachePath = '';
    }
  }

  private finishInstallOk(pkg: string): void {
    if (!this.installing) {
      return;
    }
    this.stopInstallMonitor();
    this.installing = false;
    this.progressPct = 100;
    this.installStatus = this.L('install_ok');
    this.log(`APK 安装成功完成（包名 ${pkg}）！`);
    this.toast(this.L('toast_install_done'));
  }

  private failInstall(msg: string): void {
    if (!this.installing) {
      return;
    }
    this.stopInstallMonitor();
    this.installing = false;
    this.installStatus = msg;
    this.log('安装未完成：' + msg);
  }

  private cancelInstall(): void {
    if (!this.installing) {
      return;
    }
    this.cancelInstallFlag = true;
    this.stopInstallMonitor();
    this.installing = false;
    this.installStatus = this.L('install_cancelled');
    this.log('用户手动取消安装（若电视已在安装阶段，请留意电视屏幕提示）。');
  }

  // MARK: - Long-press repeat

  private startHoldKey(key: string): void {
    this.stopHoldTimers();
    this.doKey(key);
    this.holdDelayId = setTimeout(() => {
      this.holdTimerId = setInterval(() => {
        this.doKey(key);
      }, 120);
    }, 380);
  }

  private stopHoldTimers(): void {
    if (this.holdDelayId !== -1) {
      clearTimeout(this.holdDelayId);
      this.holdDelayId = -1;
    }
    if (this.holdTimerId !== -1) {
      clearInterval(this.holdTimerId);
      this.holdTimerId = -1;
    }
  }

  private runSelfTest(): void {
    this.selfTestText = '正在运行协议自测…';
    runProtocolSelfTest().then((r) => {
      this.selfTestText = `协议自测：通过 ${r.passed} 项 / 失败 ${r.failed} 项`;
      this.log(`协议自测完成：PASS=${r.passed}, FAIL=${r.failed}`);
      for (let i = 0; i < r.lines.length; i++) {
        this.log('  ' + r.lines[i]);
      }
      this.toast(this.selfTestText);
    }).catch(() => {
      this.selfTestText = '协议自测执行异常';
    });
  }


  // MARK: - Build

  build() {
    Stack() {
      this.AuroraBg()

      if (this.gateKind === GateKind.ALLOWED) {
        this.MainContent()
      } else {
        this.GatePage()
      }

      if (this.splashVisible) {
        this.SplashOverlay()
      }

      if (this.showLangMenu) {
        this.LangMenuOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.dark ? '#070D1B' : '#EDF3FC')
    .onAreaChange((oldVal: Area, newVal: Area) => {
      const w = Number(newVal.width);
      if (!isNaN(w) && w > 0 && Math.abs(w - this.winW) > 1) {
        this.winW = w;
      }
    })
  }

  private textColor(): string {
    return this.dark ? '#F2F5FC' : '#141D2E';
  }

  private subTextColor(): string {
    return this.dark ? '#93A2C0' : '#5C6B88';
  }

  private glassBg(): string {
    return this.dark ? 'rgba(255,255,255,0.07)' : 'rgba(255,255,255,0.65)';
  }

  private glassStrongBg(): string {
    return this.dark ? 'rgba(23,34,60,0.92)' : 'rgba(255,255,255,0.94)';
  }

  private glassBorder(): string {
    return this.dark ? 'rgba(255,255,255,0.15)' : 'rgba(255,255,255,0.95)';
  }

  private inputBg(): string {
    return this.dark ? 'rgba(8,14,28,0.42)' : 'rgba(20,32,60,0.045)';
  }

  private cardTopColor(): string {
    return this.dark ? 'rgba(255,255,255,0.09)' : 'rgba(255,255,255,0.58)';
  }

  private cardBottomColor(): string {
    return this.dark ? 'rgba(255,255,255,0.035)' : 'rgba(255,255,255,0.36)';
  }

  private blurOpts(): BackgroundBlurStyleOptions {
    return {
      colorMode: this.dark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT,
      adaptiveColor: AdaptiveColor.DEFAULT,
      scale: 1.0
    };
  }

  private statusDotColor(): string {
    return this.isConnected ? '#2CE67A' : (this.isBusy ? '#FFB020' : '#6E7C99');
  }

  private langShort(): string {
    const mode = this.langMode;
    if (mode < 0) {
      return 'EN';
    }
    return this.i18nObj.curBadge();
  }

  private formLabelKey(): string {
    if (this.formCode === 'fold') {
      return 'form_fold';
    }
    if (this.formCode === 'trifold') {
      return 'form_trifold';
    }
    if (this.formCode === 'tablet') {
      return 'form_tablet';
    }
    if (this.formCode === 'pc') {
      return 'form_pc';
    }
    return 'form_slab';
  }

  private sourceLabelKey(): string {
    if (this.formSource === 'local') {
      return 'src_local';
    }
    if (this.formSource === 'web') {
      return 'src_web';
    }
    if (this.formSource === 'phys') {
      return 'src_phys';
    }
    if (this.formSource === 'preview') {
      return 'src_preview';
    }
    return 'src_sys';
  }

  @Builder
  AuroraBg() {
    Stack() {
      Circle()
        .width(560)
        .height(560)
        .radialGradient({
          center: [280, 280],
          radius: 280,
          colors: this.dark
            ? [['rgba(26,132,255,0.34)', 0.0], ['rgba(26,132,255,0.10)', 0.5], ['rgba(26,132,255,0.0)', 1.0]]
            : [['rgba(26,132,255,0.22)', 0.0], ['rgba(26,132,255,0.06)', 0.5], ['rgba(26,132,255,0.0)', 1.0]]
        })
        .position({ x: '-8%', y: '-12%' })
      Circle()
        .width(540)
        .height(540)
        .radialGradient({
          center: [270, 270],
          radius: 270,
          colors: this.dark
            ? [['rgba(128,76,255,0.28)', 0.0], ['rgba(128,76,255,0.08)', 0.5], ['rgba(128,76,255,0.0)', 1.0]]
            : [['rgba(128,76,255,0.16)', 0.0], ['rgba(128,76,255,0.04)', 0.5], ['rgba(128,76,255,0.0)', 1.0]]
        })
        .position({ x: '62%', y: '-6%' })
      Circle()
        .width(620)
        .height(620)
        .radialGradient({
          center: [310, 310],
          radius: 310,
          colors: this.dark
            ? [['rgba(20,196,186,0.20)', 0.0], ['rgba(20,196,186,0.06)', 0.5], ['rgba(20,196,186,0.0)', 1.0]]
            : [['rgba(20,196,186,0.14)', 0.0], ['rgba(20,196,186,0.04)', 0.5], ['rgba(20,196,186,0.0)', 1.0]]
        })
        .position({ x: '30%', y: '46%' })
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      angle: 145,
      colors: this.dark
        ? [['#060B18', 0.0], ['#0D1931', 0.52], ['#081224', 1.0]]
        : [['#EAF2FF', 0.0], ['#F4F8FF', 0.55], ['#E5F3FA', 1.0]]
    })
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  MainContent() {
    Column() {
      this.TopBar()

      if (this.winW >= 1020) {
        Row({ space: 14 }) {
          Column() { this.RemoteCard() }.layoutWeight(3).height('100%')
          Column() { this.AppsCard() }.layoutWeight(4).height('100%')
          Column() { this.ConnCard() }.layoutWeight(3).height('100%')
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 18, right: 18, bottom: 16 })
      } else if (this.winW >= 680) {
        Row({ space: 14 }) {
          Column() { this.RemoteCard() }.layoutWeight(1).height('100%')
          Column({ space: 10 }) {
            this.SegmentedTabs(1)
            if (this.narrowTab === 2) {
              Column() { this.ConnCard() }.width('100%').layoutWeight(1)
            } else {
              Column() { this.AppsCard() }.width('100%').layoutWeight(1)
            }
          }
          .layoutWeight(1)
          .height('100%')
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 18, right: 18, bottom: 16 })
      } else {
        Column({ space: 12 }) {
          this.SegmentedTabs(0)
          if (this.narrowTab === 1) {
            Column() { this.AppsCard() }.width('100%').layoutWeight(1)
          } else if (this.narrowTab === 2) {
            Column() { this.ConnCard() }.width('100%').layoutWeight(1)
          } else {
            Column() { this.RemoteCard() }.width('100%').layoutWeight(1)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, bottom: 14 })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  SegmentedTabs(mode: number) {
    Row({ space: 4 }) {
      this.SegBtn(this.L('tab_remote'), 0)
      this.SegBtn(this.L('tab_apps'), 1)
      this.SegBtn(this.L('tab_conn'), 2)
    }
    .padding(4)
    .borderRadius(16)
    .backgroundBlurStyle(BlurStyle.Thin, this.blurOpts())
    .backgroundColor(this.glassBg())
    .border({ width: 1, color: this.glassBorder() })
    .width(mode === 0 ? '100%' : 'auto')
  }

  @Builder
  SegBtn(label: string, idx: number) {
    Text(label)
      .fontSize(12)
      .fontWeight(this.narrowTab === idx || (this.winW >= 680 && idx !== 0 && this.narrowTab === idx) ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.narrowTab === idx ? Color.White : this.textColor())
      .textAlign(TextAlign.Center)
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .layoutWeight(1)
      .borderRadius(12)
      .backgroundColor(this.narrowTab === idx ? '#1A82FF' : 'rgba(0,0,0,0)')
      .onClick(() => {
        this.narrowTab = idx;
      })
  }

  @Builder
  TopBar() {
    Row({ space: 12 }) {
      Stack() {
        Text('T')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
      }
      .width(40)
      .height(40)
      .borderRadius(13)
      .linearGradient({ angle: 135, colors: [['#3BC0FF', 0.0], ['#0864FF', 1.0]] })
      .shadow({ radius: 16, color: 'rgba(20,130,255,0.35)', offsetX: 0, offsetY: 6 })

      Column({ space: 2 }) {
        Text(this.L('app_title'))
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.textColor())
          .maxLines(1)
        Text(this.tvInfoText.length > 0 ? this.tvInfoText : this.L('top_sub'))
          .fontSize(11)
          .fontColor(this.subTextColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.PREVIEW_MODE) {
        Text(DeviceGate.PREVIEW_TEXT)
          .fontSize(10)
          .fontColor(Color.White)
          .backgroundColor('rgba(228,72,62,0.85)')
          .borderRadius(10)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .maxLines(1)
      }

      if (this.winW >= 780) {
        Row({ space: 7 }) {
          Circle()
            .width(8)
            .height(8)
            .fill(this.statusDotColor())
          Text(this.statusLabel())
            .fontSize(12)
            .fontColor(this.textColor())
            .maxLines(1)
        }
        .padding({ left: 12, right: 12, top: 7, bottom: 7 })
        .backgroundColor(this.glassBg())
        .borderRadius(18)
        .border({ width: 1, color: this.glassBorder() })
      }

      this.LangButton()

      Button(this.dark ? this.L('theme_light') : this.L('theme_dark'))
        .fontSize(11)
        .height(34)
        .borderRadius(17)
        .backgroundColor(this.glassBg())
        .fontColor(this.textColor())
        .border({ width: 1, color: this.glassBorder() })
        .onClick(() => {
          this.dark = !this.dark;
        })
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 12, bottom: 10 })
  }

  @Builder
  GlobeIcon() {
    Stack({ alignContent: Alignment.Center }) {
      Circle()
        .width(15)
        .height(15)
        .fill('rgba(0,0,0,0)')
        .border({ width: 1.4, color: '#2B8CFF' })
      Ellipse()
        .width(7)
        .height(15)
        .fill('rgba(0,0,0,0)')
        .stroke('#2B8CFF')
        .strokeWidth(1.1)
      Row()
        .width(13)
        .height(1.2)
        .backgroundColor('#2B8CFF')
    }
    .width(18)
    .height(18)
  }

  @Builder
  LangButton() {
    Row({ space: 6 }) {
      Text(this.langShort())
        .fontSize(12)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.textColor())
      Text('▾')
        .fontSize(10)
        .fontColor(this.subTextColor())
    }
    .height(32)
    .padding({ left: 12, right: 11 })
    .borderRadius(16)
    .backgroundColor(this.showLangMenu ? 'rgba(43,140,255,0.14)' : this.glassBg())
    .border({ width: 1, color: this.glassBorder() })
    .onClick(() => {
      this.showLangMenu = !this.showLangMenu;
    })
  }

  @Builder
  LangMenuOverlay() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('rgba(3,8,20,0.26)')
        .onClick(() => {
          this.showLangMenu = false;
        })

      Column({ space: 2 }) {
        Row() {
          Text(this.L('lang_auto'))
            .fontSize(13)
            .fontWeight(this.langMode === LangMode.AUTO ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.dark ? '#F5F5F7' : '#1D1D1F')
          Blank()
          if (this.langMode === LangMode.AUTO) {
            Text('✓')
              .fontSize(11)
              .fontColor(this.subTextColor())
          }
        }
        .width('100%')
        .constraintSize({ minHeight: 42 })
        .padding({ left: 11, right: 11, top: 8, bottom: 8 })
        .borderRadius(9)
        .backgroundColor(this.langMode === LangMode.AUTO ? (this.dark ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.06)') : 'rgba(0,0,0,0)')
        .onClick(() => {
          this.setLang(LangMode.AUTO);
          this.showLangMenu = false;
        })

        Divider()
          .color(this.glassBorder())
          .strokeWidth(1)
          .margin({ top: 2, bottom: 2 })

        Scroll() {
          Column({ space: 2 }) {
            ForEach(SITE_LANGS, (it: LangItem) => {
              Row() {
                Text(it.nativeName)
                  .fontSize(13)
                  .fontWeight(this.langMode === it.mode ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(this.dark ? '#F5F5F7' : '#1D1D1F')
                  .maxLines(1)
                  .layoutWeight(1)
                Text(it.tag)
                  .fontSize(10)
                  .fontFamily('monospace')
                  .fontColor(this.subTextColor())
                  .margin({ right: this.langMode === it.mode ? 8 : 0 })
                if (this.langMode === it.mode) {
                  Text('✓')
                    .fontSize(11)
                    .fontColor(this.subTextColor())
                }
              }
              .width('100%')
              .constraintSize({ minHeight: 44 })
              .padding({ left: 11, right: 11, top: 8, bottom: 8 })
              .borderRadius(9)
              .backgroundColor(this.langMode === it.mode ? (this.dark ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.06)') : 'rgba(0,0,0,0)')
              .onClick(() => {
                this.setLang(it.mode);
                this.showLangMenu = false;
              })
            }, (it: LangItem) => it.mode.toString())
          }
          .width('100%')
        }
        .scrollBar(BarState.Auto)
        .constraintSize({ maxHeight: 372 })
      }
      .width(256)
      .padding(6)
      .borderRadius(14)
      .backgroundBlurStyle(BlurStyle.Thick, this.blurOpts())
      .linearGradient({
        angle: 180,
        colors: this.dark
          ? [['rgba(28,28,34,0.95)', 0.0], ['rgba(28,28,34,0.95)', 1.0]]
          : [['rgba(255,255,255,0.93)', 0.0], ['rgba(255,255,255,0.93)', 1.0]]
      })
      .border({ width: 1, color: this.dark ? 'rgba(255,255,255,0.12)' : 'rgba(0,0,0,0.08)' })
      .shadow({
        radius: 44,
        color: this.dark ? 'rgba(0,0,0,0.85)' : 'rgba(0,0,0,0.22)',
        offsetX: 0,
        offsetY: 18
      })
      .margin({ top: 54, right: 18 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  IconBadge(kind: string) {
    Stack({ alignContent: Alignment.Center }) {
      if (kind === 'remote') {
        Column({ space: 3 }) {
          Row({ space: 3 }) {
            Circle().width(4).height(4).fill(Color.White)
            Circle().width(4).height(4).fill(Color.White)
          }
          Row({ space: 3 }) {
            Circle().width(4).height(4).fill(Color.White)
            Circle().width(4).height(4).fill(Color.White)
          }
        }
      } else if (kind === 'apps') {
        Column({ space: 3 }) {
          Row({ space: 3 }) {
            Row().width(5).height(5).borderRadius(1.5).backgroundColor(Color.White)
            Row().width(5).height(5).borderRadius(1.5).backgroundColor(Color.White)
          }
          Row({ space: 3 }) {
            Row().width(5).height(5).borderRadius(1.5).backgroundColor(Color.White)
            Row().width(5).height(5).borderRadius(1.5).backgroundColor(Color.White)
          }
        }
      } else {
        Circle()
          .width(15)
          .height(15)
          .fill('rgba(0,0,0,0)')
          .border({ width: 1.6, color: Color.White })
        Circle().width(5).height(5).fill(Color.White)
      }
    }
    .width(36)
    .height(36)
    .borderRadius(12)
    .linearGradient({ angle: 135, colors: [['#38B6FF', 0.0], ['#0864FF', 1.0]] })
    .shadow({ radius: 12, color: 'rgba(20,130,255,0.25)', offsetX: 0, offsetY: 4 })
  }

  @Builder
  FuncBtn(label: string, iconChar: string, keyName: string, holdRepeat: boolean, isDanger: boolean) {
    Column({ space: 3 }) {
      Text(iconChar)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(isDanger ? '#FF645C' : this.textColor())
      Text(label)
        .fontSize(10)
        .fontColor(this.subTextColor())
        .maxLines(1)
    }
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .height(50)
    .width('100%')
    .linearGradient({
      angle: 160,
      colors: this.dark
        ? [['rgba(255,255,255,0.10)', 0.0], ['rgba(255,255,255,0.04)', 1.0]]
        : [['rgba(255,255,255,0.9)', 0.0], ['rgba(240,246,255,0.7)', 1.0]]
    })
    .borderRadius(14)
    .border({ width: 1, color: this.glassBorder() })
    .onTouch((ev: TouchEvent) => {
      if (ev.type === TouchType.Down) {
        if (holdRepeat) {
          this.startHoldKey(keyName);
        } else {
          this.doKey(keyName);
        }
      } else if (ev.type === TouchType.Up || ev.type === TouchType.Cancel) {
        this.stopHoldTimers();
      }
    })
  }

  @Builder
  DirKey(sym: string, keyName: string) {
    Text(sym)
      .fontSize(21)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.textColor())
      .textAlign(TextAlign.Center)
      .width(50)
      .height(50)
      .borderRadius(25)
      .backgroundColor(this.dark ? 'rgba(255,255,255,0.05)' : 'rgba(0,0,0,0.025)')
      .onClick(() => this.doKey(keyName))
  }

  @Builder
  RemoteCard() {
    Column({ space: 12 }) {
      Row({ space: 11 }) {
        this.IconBadge('remote')
        Column({ space: 2 }) {
          Text(this.L('remote'))
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.textColor())
          Text(this.L('remote_sub'))
            .fontSize(10)
            .fontColor(this.subTextColor())
        }
        .alignItems(HorizontalAlign.Start)
        Blank()
      }
      .width('100%')

      Stack() {
        Circle()
          .width(174)
          .height(174)
          .linearGradient({
            angle: 145,
            colors: this.dark
              ? [['rgba(255,255,255,0.10)', 0.0], ['rgba(255,255,255,0.03)', 1.0]]
              : [['rgba(255,255,255,0.95)', 0.0], ['rgba(230,238,252,0.85)', 1.0]]
          })
          .border({ width: 1, color: this.glassBorder() })
          .shadow({ radius: 18, color: 'rgba(0,0,0,0.22)', offsetX: 0, offsetY: 8 })

        Column() { this.DirKey('↑', 'up') }.position({ x: 62, y: 8 }).width(50).height(50)
        Column() { this.DirKey('↓', 'down') }.position({ x: 62, y: 116 }).width(50).height(50)
        Column() { this.DirKey('←', 'left') }.position({ x: 8, y: 62 }).width(50).height(50)
        Column() { this.DirKey('→', 'right') }.position({ x: 116, y: 62 }).width(50).height(50)

        Button('OK')
          .width(54)
          .height(54)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .borderRadius(27)
          .linearGradient({ angle: 135, colors: [['#3BC0FF', 0.0], ['#0864FF', 1.0]] })
          .shadow({ radius: 16, color: 'rgba(20,130,255,0.45)', offsetX: 0, offsetY: 4 })
          .position({ x: 60, y: 60 })
          .onClick(() => this.doKey('ok'))
      }
      .width(174)
      .height(174)
      .alignSelf(ItemAlign.Center)

      Text(this.L('remote_hint'))
        .fontSize(10)
        .fontColor(this.subTextColor())

      Column({ space: 7 }) {
        Row({ space: 7 }) {
          Column() { this.FuncBtn(this.L('key_back'), '↩', 'back', false, false) }.layoutWeight(1)
          Column() { this.FuncBtn(this.L('key_home'), '⌂', 'home', false, false) }.layoutWeight(1)
          Column() { this.FuncBtn(this.L('key_menu'), '≡', 'menu', false, false) }.layoutWeight(1)
        }.width('100%')

        Row({ space: 7 }) {
          Column() { this.FuncBtn(this.L('key_volup'), '+', 'volup', true, false) }.layoutWeight(1)
          Column() { this.FuncBtn(this.L('key_power'), '⏻', 'power', false, true) }.layoutWeight(1)
          Column() { this.FuncBtn(this.L('key_voldown'), '−', 'voldown', true, false) }.layoutWeight(1)
        }.width('100%')

        Row({ space: 7 }) {
          Column() { this.FuncBtn(this.L('key_chup'), 'CH', 'chup', true, false) }.layoutWeight(1)
          Column() { this.FuncBtn(this.L('key_mute'), '♪', 'mute', false, false) }.layoutWeight(1)
          Column() { this.FuncBtn(this.L('key_chdown'), 'CH', 'chdown', true, false) }.layoutWeight(1)
        }.width('100%')
      }
      .width('100%')

      Button(this.L('self_test_btn'))
        .fontSize(10)
        .height(30)
        .width('100%')
        .borderRadius(15)
        .backgroundColor(this.glassBg())
        .fontColor(this.subTextColor())
        .onClick(() => this.runSelfTest())

      if (this.selfTestText.length > 0) {
        Text(this.selfTestText)
          .fontSize(10)
          .fontColor(this.isSelfTestOk() ? '#2AD158' : '#FFB020')
      }
    }
    .padding(16)
    .width('100%')
    .height('100%')
    .backgroundBlurStyle(BlurStyle.Regular, this.blurOpts())
    .linearGradient({ angle: 160, colors: [[this.cardTopColor(), 0.0], [this.cardBottomColor(), 1.0]] })
    .borderRadius(26)
    .border({ width: 1, color: this.glassBorder() })
    .shadow({ radius: 30, color: 'rgba(0,0,0,0.30)', offsetX: 0, offsetY: 12 })
  }

  private isSelfTestOk(): boolean {
    return this.selfTestText.includes('失败 0') || this.selfTestText.includes('FAIL=0');
  }

  @Builder
  AppsCard() {
    Column({ space: 9 }) {
      Row({ space: 10 }) {
        this.IconBadge('apps')
        Column({ space: 2 }) {
          Row({ space: 4 }) {
            Text(this.L('apps_title'))
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.textColor())
            Text(`(${this.apps.length})`)
              .fontSize(11)
              .fontColor('#2B8CFF')
          }
          Text(this.L('apps_sub'))
            .fontSize(10)
            .fontColor(this.subTextColor())
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Button(this.isBusy ? this.L('busy') : this.L('refresh'))
          .fontSize(11)
          .height(30)
          .borderRadius(15)
          .backgroundColor(this.glassBg())
          .fontColor(this.textColor())
          .border({ width: 1, color: this.glassBorder() })
          .onClick(() => {
            this.refreshAppsInner();
          })
      }
      .width('100%')

      TextInput({ placeholder: this.L('search_pkg_hint'), text: this.searchText })
        .height(35)
        .fontSize(12)
        .borderRadius(11)
        .backgroundColor(this.inputBg())
        .fontColor(this.textColor())
        .placeholderColor(this.subTextColor())
        .border({ width: 1, color: this.glassBorder() })
        .onChange((val: string) => {
          this.searchText = val;
        })

      List({ space: 4 }) {
        ForEach(this.filteredApps(), (pkg: string) => {
          ListItem() {
            Row({ space: 6 }) {
              Text(pkg)
                .fontSize(11)
                .fontFamily('monospace')
                .fontColor(this.textColor())
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)

              Button(this.L('fill'))
                .fontSize(10)
                .height(26)
                .borderRadius(13)
                .backgroundColor(this.glassBg())
                .fontColor(this.textColor())
                .onClick(() => {
                  this.pkgInput = pkg;
                })

              Button(this.L('launch'))
                .fontSize(10)
                .height(26)
                .borderRadius(13)
                .backgroundColor('#1A82FF')
                .fontColor(Color.White)
                .onClick(() => this.launchApp(pkg))
            }
            .width('100%')
            .padding({ left: 10, right: 8, top: 5, bottom: 5 })
            .backgroundColor(this.dark ? 'rgba(255,255,255,0.04)' : 'rgba(255,255,255,0.6)')
            .borderRadius(11)
          }
        }, (pkg: string) => pkg)
      }
      .layoutWeight(1)
      .width('100%')

      Row({ space: 6 }) {
        Circle().width(6).height(6).fill('#2B8CFF')
        Text(this.L('push_title'))
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
      }
      .width('100%')

      TextInput({ placeholder: this.L('pkg_hint'), text: this.pkgInput })
        .height(35)
        .fontSize(11)
        .borderRadius(11)
        .backgroundColor(this.inputBg())
        .fontColor(this.textColor())
        .placeholderColor(this.subTextColor())
        .border({ width: 1, color: this.glassBorder() })
        .onChange((val: string) => {
          this.pkgInput = val;
        })

      Row({ space: 8 }) {
        Button(this.L('pick_apk'))
          .fontSize(11)
          .height(35)
          .borderRadius(11)
          .layoutWeight(1)
          .backgroundColor(this.canInstall() ? '#1A82FF' : '#3A4B68')
          .fontColor(Color.White)
          .onClick(() => this.pickAndPushApk())

        Button(this.L('cancel'))
          .fontSize(11)
          .height(35)
          .borderRadius(11)
          .width(68)
          .backgroundColor(this.installing ? '#E0483E' : '#3A4B68')
          .fontColor(Color.White)
          .onClick(() => this.cancelInstall())
      }
      .width('100%')

      Row({ space: 8 }) {
        TextInput({ placeholder: this.L('url_hint'), text: this.urlInput })
          .height(35)
          .fontSize(11)
          .borderRadius(11)
          .layoutWeight(1)
          .backgroundColor(this.inputBg())
          .fontColor(this.textColor())
          .placeholderColor(this.subTextColor())
          .border({ width: 1, color: this.glassBorder() })
          .onChange((val: string) => {
            this.urlInput = val;
          })

        Button(this.L('url_install'))
          .fontSize(11)
          .height(35)
          .borderRadius(11)
          .width(88)
          .backgroundColor(this.canInstall() ? '#1A82FF' : '#3A4B68')
          .fontColor(Color.White)
          .onClick(() => this.installFromUrl())
      }
      .width('100%')

      Progress({ value: this.progressPct, total: 100, type: ProgressType.Linear })
        .width('100%')
        .height(4)
        .color('#2B8CFF')

      Text(this.installStatus.length > 0 ? this.installStatus : this.L('install_status_default'))
        .fontSize(10)
        .fontColor(this.subTextColor())
        .maxLines(2)
        .width('100%')
    }
    .padding(16)
    .width('100%')
    .height('100%')
    .backgroundBlurStyle(BlurStyle.Regular, this.blurOpts())
    .linearGradient({ angle: 160, colors: [[this.cardTopColor(), 0.0], [this.cardBottomColor(), 1.0]] })
    .borderRadius(26)
    .border({ width: 1, color: this.glassBorder() })
    .shadow({ radius: 30, color: 'rgba(0,0,0,0.30)', offsetX: 0, offsetY: 12 })
  }

  @Builder
  ConnCard() {
    Column({ space: 9 }) {
      Row({ space: 10 }) {
        this.IconBadge('conn')
        Column({ space: 2 }) {
          Text(this.L('conn_title'))
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.textColor())
          Text(this.L('conn_sub'))
            .fontSize(10)
            .fontColor(this.subTextColor())
        }
        .alignItems(HorizontalAlign.Start)
        Blank()
        Circle().width(9).height(9).fill(this.statusDotColor())
      }
      .width('100%')

      Row({ space: 7 }) {
        TextInput({ placeholder: this.L('tv_ip'), text: this.ip })
          .height(35)
          .fontSize(12)
          .borderRadius(11)
          .layoutWeight(3)
          .backgroundColor(this.inputBg())
          .fontColor(this.textColor())
          .placeholderColor(this.subTextColor())
          .border({ width: 1, color: this.glassBorder() })
          .onChange((val: string) => {
            this.ip = val;
          })
        TextInput({ placeholder: this.L('port'), text: this.portText })
          .height(35)
          .fontSize(12)
          .borderRadius(11)
          .layoutWeight(1)
          .backgroundColor(this.inputBg())
          .fontColor(this.textColor())
          .placeholderColor(this.subTextColor())
          .border({ width: 1, color: this.glassBorder() })
          .onChange((val: string) => {
            this.portText = val;
          })
      }
      .width('100%')

      if (this.foundLabels.length > 0) {
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.foundLabels, (label: string, idx: number) => {
              Text(label)
                .fontSize(10)
                .fontColor('#2B8CFF')
                .backgroundColor('rgba(43,140,255,0.13)')
                .borderRadius(11)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(() => {
                  if (idx < this.foundDevices.length) {
                    this.ip = this.foundDevices[idx].ip;
                    if (this.foundDevices[idx].mac.length > 0) {
                      this.macText = this.foundDevices[idx].mac;
                    }
                  }
                })
            }, (label: string, idx: number) => idx.toString() + label)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
      }

      Row({ space: 7 }) {
        Button(this.L('mode_label') + this.modeName())
          .fontSize(10)
          .height(32)
          .borderRadius(16)
          .layoutWeight(1)
          .backgroundColor(this.glassBg())
          .fontColor(this.textColor())
          .border({ width: 1, color: this.glassBorder() })
          .onClick(() => {
            this.modeIndex = (this.modeIndex + 1) % 3;
          })

        Button(this.isDiscovering ? this.L('searching') : this.L('search'))
          .fontSize(11)
          .height(32)
          .borderRadius(16)
          .layoutWeight(1)
          .backgroundColor(this.glassBg())
          .fontColor(this.textColor())
          .border({ width: 1, color: this.glassBorder() })
          .onClick(() => this.doDiscover())
      }
      .width('100%')

      Button(this.isConnected ? this.L('disconnect') : (this.isBusy ? this.L('status_connecting') : this.L('connect_tv')))
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .height(38)
        .width('100%')
        .borderRadius(13)
        .linearGradient({
          angle: 90,
          colors: this.isConnected
            ? [['#E05248', 0.0], ['#C9332A', 1.0]]
            : [['#32B4FF', 0.0], ['#0864FF', 1.0]]
        })
        .fontColor(Color.White)
        .shadow({
          radius: 14,
          color: this.isConnected ? 'rgba(224,82,72,0.25)' : 'rgba(20,130,255,0.32)',
          offsetX: 0,
          offsetY: 5
        })
        .onClick(() => {
          if (this.isConnected) {
            this.doDisconnect();
          } else {
            this.doConnect();
          }
        })

      Row({ space: 7 }) {
        TextInput({ placeholder: this.L('mac_hint'), text: this.macText })
          .height(35)
          .fontSize(11)
          .borderRadius(11)
          .layoutWeight(1)
          .backgroundColor(this.inputBg())
          .fontColor(this.textColor())
          .placeholderColor(this.subTextColor())
          .border({ width: 1, color: this.glassBorder() })
          .onChange((val: string) => {
            this.macText = val;
          })

        Button(this.L('wol'))
          .fontSize(11)
          .height(35)
          .borderRadius(11)
          .width(64)
          .backgroundColor(this.glassBg())
          .fontColor(this.textColor())
          .border({ width: 1, color: this.glassBorder() })
          .onClick(() => this.doWol())
      }
      .width('100%')

      Text(this.wolNote.length > 0 ? this.wolNote : this.L('wol_note_default'))
        .fontSize(10)
        .fontColor(this.subTextColor())
        .maxLines(2)
        .width('100%')

      Row() {
        Text(this.L('logs_title'))
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
        Blank()
        Text(this.L('copy'))
          .fontSize(11)
          .fontColor('#2B8CFF')
          .margin({ right: 12 })
          .onClick(() => {
            this.copyLog();
          })
        Text(this.L('clear'))
          .fontSize(11)
          .fontColor(this.subTextColor())
          .onClick(() => {
            this.logs = [];
          })
      }
      .width('100%')

      Scroll() {
        Column({ space: 2 }) {
          ForEach(this.logs, (line: string, idx: number) => {
            Text(line)
              .fontSize(10)
              .fontFamily('monospace')
              .fontColor(this.dark ? '#B9D0F5' : '#2B3A55')
              .width('100%')
              .textAlign(TextAlign.Start)
          }, (line: string, idx: number) => idx.toString() + line)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .width('100%')
      .padding(10)
      .backgroundColor(this.dark ? 'rgba(4,9,20,0.52)' : 'rgba(12,24,48,0.04)')
      .borderRadius(14)
      .border({ width: 1, color: this.glassBorder() })
    }
    .padding(16)
    .width('100%')
    .height('100%')
    .backgroundBlurStyle(BlurStyle.Regular, this.blurOpts())
    .linearGradient({ angle: 160, colors: [[this.cardTopColor(), 0.0], [this.cardBottomColor(), 1.0]] })
    .borderRadius(26)
    .border({ width: 1, color: this.glassBorder() })
    .shadow({ radius: 30, color: 'rgba(0,0,0,0.30)', offsetX: 0, offsetY: 12 })
  }

  private copyLog(): void {
    try {
      const pb = pasteboard.getSystemPasteboard();
      pb.setDataSync(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.logs.join('\n')));
      this.toast(this.L('toast_copied'));
    } catch (e) {
      this.toast(this.L('toast_copy_fail'));
    }
  }

  // MARK: - Gate Pages & Animations

  @Builder
  SplashOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {
        Stack({ alignContent: Alignment.Center }) {
          Circle()
            .width(150)
            .height(150)
            .fill('rgba(0,0,0,0)')
            .stroke('#2B8CFF')
            .strokeWidth(2)
            .scale({ x: this.spRingScale, y: this.spRingScale })
            .opacity(this.spRingOp)
          Stack({ alignContent: Alignment.Center }) {
            Text('T')
              .fontSize(46)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
          }
          .width(92)
          .height(92)
          .borderRadius(26)
          .linearGradient({ angle: 135, colors: [['#3BC0FF', 0.0], ['#6A3BFF', 1.0]] })
          .shadow({ radius: 32, color: 'rgba(30,130,255,0.48)', offsetX: 0, offsetY: 10 })
          .scale({ x: this.spIconScale, y: this.spIconScale })
        }
        .width(160)
        .height(160)

        Text('T-Cast')
          .fontSize(34)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.textColor())
          .opacity(this.spTextOp)
          .margin({ top: 18 })

        Text(this.L('splash_sub'))
          .fontSize(14)
          .fontColor(this.subTextColor())
          .opacity(this.spTextOp)
          .margin({ top: 8 })

        Stack({ alignContent: Alignment.Start }) {
          Row()
            .width(this.spBarW)
            .height(4)
            .borderRadius(2)
            .linearGradient({ angle: 90, colors: [['#3BC0FF', 0.0], ['#6A3BFF', 1.0]] })
        }
        .width(180)
        .height(4)
        .borderRadius(2)
        .backgroundColor('rgba(120,150,220,0.16)')
        .clip(true)
        .margin({ top: 34 })
      }
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      angle: 145,
      colors: this.dark
        ? [['#070D1B', 0.0], ['#0E1C38', 0.5], ['#070F1F', 1.0]]
        : [['#EAF2FF', 0.0], ['#F6FAFF', 0.5], ['#E5F3FA', 1.0]]
    })
    .opacity(this.spRootOp)
  }

  @Builder
  FoldPanelPiece(w: number, h: number, accentColor: string) {
    Column({ space: 8 }) {
      Row()
        .width(w - 24)
        .height(4)
        .borderRadius(2)
        .backgroundColor('rgba(255,255,255,0.45)')
      Row()
        .width(w - 38)
        .height(3)
        .borderRadius(2)
        .backgroundColor('rgba(255,255,255,0.25)')
    }
    .justifyContent(FlexAlign.End)
    .padding({ bottom: 16 })
    .width(w)
    .height(h)
    .linearGradient({ angle: 150, colors: [['#39A7FF', 0.0], ['#6A3BFF', 1.0]] })
    .borderRadius(12)
    .border({ width: 1.5, color: 'rgba(255,255,255,0.55)' })
  }

  @Builder
  FoldAnimBox() {
    Column({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle()
          .width(210)
          .height(210)
          .radialGradient({
            center: [105, 105],
            radius: 105,
            colors: [['rgba(43,140,255,0.24)', 0.0], ['rgba(43,140,255,0.0)', 1.0]]
          })
        if (this.isTriFold) {
          Row({ space: 2 }) {
            Column() { this.FoldPanelPiece(72, 112, '#39A7FF') }
              .rotate({ x: 0, y: 1, z: 0, angle: -this.foldAngle, centerX: '100%' })
              .shadow({ radius: 10, color: 'rgba(0,0,0,0.35)', offsetX: 4, offsetY: 4 })
            this.FoldPanelPiece(72, 112, '#6A3BFF')
            Column() { this.FoldPanelPiece(72, 112, '#39A7FF') }
              .rotate({ x: 0, y: 1, z: 0, angle: this.foldAngle, centerX: 0 })
              .shadow({ radius: 10, color: 'rgba(0,0,0,0.35)', offsetX: -4, offsetY: 4 })
          }
        } else {
          Row({ space: 2 }) {
            Column() { this.FoldPanelPiece(88, 118, '#39A7FF') }
              .rotate({ x: 0, y: 1, z: 0, angle: -this.foldAngle, centerX: '100%' })
              .shadow({ radius: 10, color: 'rgba(0,0,0,0.35)', offsetX: 4, offsetY: 4 })
            Column() { this.FoldPanelPiece(88, 118, '#39A7FF') }
              .rotate({ x: 0, y: 1, z: 0, angle: this.foldAngle, centerX: 0 })
              .shadow({ radius: 10, color: 'rgba(0,0,0,0.35)', offsetX: -4, offsetY: 4 })
          }
        }
      }
      .width(250)
      .height(140)
    }
    .alignItems(HorizontalAlign.Center)
    .justifyContent(FlexAlign.Center)
    .width('100%')
  }

  @Builder
  SlabArt() {
    Stack({ alignContent: Alignment.Center }) {
      Circle()
        .width(150)
        .height(150)
        .radialGradient({
          center: [75, 75],
          radius: 75,
          colors: [['rgba(255,107,94,0.16)', 0.0], ['rgba(255,107,94,0.0)', 1.0]]
        })
      Column()
        .width(58)
        .height(104)
        .borderRadius(13)
        .linearGradient({ angle: 160, colors: [[this.cardTopColor(), 0.0], [this.cardBottomColor(), 1.0]] })
        .border({ width: 2, color: this.subTextColor() })
      Line()
        .startPoint([0, 0])
        .endPoint([74, 74])
        .stroke('#FF6B5E')
        .strokeWidth(4)
        .strokeLineCap(LineCapStyle.Round)
        .width(74)
        .height(74)
        .rotate({ angle: -32 })
    }
    .width(140)
    .height(126)
  }

  @Builder
  GatePage() {
    Stack() {
      Column() {
        Column({ space: 16 }) {
          Row({ space: 9 }) {
            Stack({ alignContent: Alignment.Center }) {
              Text('T').fontSize(17).fontWeight(FontWeight.Bold).fontColor(Color.White)
            }
            .width(30)
            .height(30)
            .borderRadius(9)
            .linearGradient({ angle: 135, colors: [['#3BC0FF', 0.0], ['#0864FF', 1.0]] })
            Text('T-Cast')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.textColor())
          }

          if (this.gateKind === GateKind.UNSUPPORTED_SLAB) {
            this.SlabArt()
            Text(this.L('slab_title'))
              .fontSize(24)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.textColor())
              .textAlign(TextAlign.Center)
              .maxLines(3)
            Text(this.L('slab_sub'))
              .fontSize(13)
              .fontColor(this.subTextColor())
              .textAlign(TextAlign.Center)
          } else if (this.gateKind === GateKind.SPOOF_BLOCKED) {
            Text('!')
              .fontSize(32)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFB020')
            Text(this.L('spoof_title'))
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFB020')
              .textAlign(TextAlign.Center)
            Text(this.gateDetail)
              .fontSize(12)
              .fontColor(this.subTextColor())
              .textAlign(TextAlign.Center)
          } else {
            this.FoldAnimBox()
            Text(this.L('fold_need_open'))
              .fontSize(24)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.textColor())
              .textAlign(TextAlign.Center)
            Text(this.L('fold_need_open_sub'))
              .fontSize(13)
              .fontColor(this.subTextColor())
              .textAlign(TextAlign.Center)
          }

          Button(this.L('recheck'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .height(40)
            .width(156)
            .borderRadius(20)
            .linearGradient({ angle: 90, colors: [['#32B4FF', 0.0], ['#0864FF', 1.0]] })
            .fontColor(Color.White)
            .margin({ top: 4 })
            .onClick(() => {
              this.evaluateGateNow();
            })

          Divider()
            .color(this.glassBorder())
            .strokeWidth(1)
            .width('88%')

          Column({ space: 4 }) {
            Text(this.L('form_prefix') + this.L(this.formLabelKey()) + '  ·  ' + this.L('source_prefix') + this.L(this.sourceLabelKey()))
              .fontSize(11)
              .fontColor(this.subTextColor())
              .textAlign(TextAlign.Center)
            Text(this.modelSummary)
              .fontSize(10)
              .fontFamily('monospace')
              .fontColor(this.subTextColor())
              .textAlign(TextAlign.Center)
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
        }
        .padding({ left: 24, right: 24, top: 24, bottom: 20 })
        .width('88%')
        .constraintSize({ maxWidth: 520 })
        .backgroundBlurStyle(BlurStyle.Regular, this.blurOpts())
        .linearGradient({ angle: 155, colors: [[this.cardTopColor(), 0.0], [this.cardBottomColor(), 1.0]] })
        .borderRadius(30)
        .border({ width: 1, color: this.glassBorder() })
        .shadow({ radius: 36, color: 'rgba(0,0,0,0.35)', offsetX: 0, offsetY: 16 })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)

      // Language selector pinned top-right on gate pages too (slab users can switch language as well)
      Column() {
        this.LangButton()
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.End)
      .justifyContent(FlexAlign.Start)
      .padding({ top: 16, right: 16 })
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
  }

}

function extractPkgs(raw: string[]): string[] {
  const text = raw.join('\n');
  const re = new RegExp('[a-zA-Z][a-zA-Z0-9_]*(?:\\.[a-zA-Z][a-zA-Z0-9_]*)+', 'g');
  const out: string[] = [];
  const matches = text.match(re);
  if (matches !== null) {
    for (let i = 0; i < matches.length; i++) {
      const p = matches[i];
      if (p.startsWith('android.intent') || p.startsWith('android.category') || p.includes('MagiConnect')) {
        continue;
      }
      if (!out.includes(p)) {
        out.push(p);
      }
    }
  }
  out.sort();
  return out;
}
