import socket from '@ohos.net.socket';
import connection from '@ohos.net.connection';
import {
  aesDecryptAsync,
  aesEncryptAsync,
  concatBytes,
  frame,
  isProtocolText,
  jsonEsc,
  md5Hex,
  resolveKeyCode,
  sliceExactBuffer,
  TCastException,
  utf8Decode,
  utf8Encode
} from './TCastProtocol';

type MsgListener = (msg: string) => void;

class MsgCollector {
  msgs: string[] = [];
  stopped: boolean = false;
  stopFn: () => void;

  constructor(stopFn: () => void) {
    this.stopFn = stopFn;
  }
}

export class TCastTcpClient {
  public host: string = '';
  public port: number = 6553;
  public mode: string = 'auto'; // auto | plaintext | encrypted
  public encrypted: boolean = false;
  public functionCode: string = '';
  public tvType: string = '';
  public softwareVersion: string = '';
  public macAddress: string = '';
  public isOpen: boolean = false;

  private tcp: socket.TCPSocket | null = null;
  private rxChunks: Uint8Array[] = [];
  private rxLength: number = 0;
  private decodeChain: Promise<void> = Promise.resolve();
  private sendChain: Promise<void> = Promise.resolve();
  private listeners: MsgListener[] = [];
  private collectors: MsgCollector[] = [];
  private onDisconnect: (() => void) | null = null;

  public setDisconnectHandler(cb: (() => void) | null): void {
    this.onDisconnect = cb;
  }

  public setExtraListener(cb: MsgListener | null): void {
    this.listeners = [];
    if (cb !== null) {
      this.listeners.push(cb);
    }
  }

  public async connect(host: string, port: number, mode: string, clientName: string): Promise<void> {
    this.host = host;
    this.port = port;
    this.mode = mode;
    this.encrypted = false;
    this.functionCode = '';
    this.tvType = '';
    this.softwareVersion = '';
    this.macAddress = '';

    await this.openNewSocket();

    if (mode === 'plaintext') {
      await this.sendText('159>>1>>0');
      await this.collectFor(800, (ms: string[]): boolean => this.hasPrefix(ms, '159'));
      this.isOpen = true;
      return;
    }

    const secureHello = `159>>${clientName}>>1>>tcastapple${Math.floor(Date.now() % 100000000)}>>1>>1`;
    if (mode === 'encrypted') {
      await this.sendText(secureHello);
      const msgs = await this.collectFor(1000, (ms: string[]): boolean => this.hasPrefix(ms, '159'));
      if (msgs.length === 0) {
        try {
          await this.sendText('159>>1>>0');
          await this.collectFor(600, (ms: string[]): boolean => false);
        } catch (e) {}
      }
      this.applyIdentityState(msgs, false);
      this.encrypted = true;
      this.isOpen = true;
      return;
    }

    // auto: legacy plaintext first
    await this.sendText('159>>1>>0');
    const msgs = await this.collectFor(900, (ms: string[]): boolean => this.hasPrefix(ms, '159'));
    this.applyIdentityState(msgs, true);
    if (this.encrypted || msgs.length > 0) {
      this.isOpen = true;
      return;
    }

    // Reconnect and try official 6-field identity hello
    await this.openNewSocket();
    await this.sendText(secureHello);
    const msgs2 = await this.collectFor(1000, (ms: string[]): boolean => this.hasPrefix(ms, '159'));
    this.applyIdentityState(msgs2, true);
    if (!msgs2.length && !this.encrypted) {
      await this.sendText('159>>1>>0');
      await this.collectFor(400, (ms: string[]): boolean => false);
    }
    this.isOpen = true;
  }

  private async openNewSocket(): Promise<void> {
    this.closeInternal();
    const tcp = socket.constructTCPSocketInstance();
    this.tcp = tcp;
    this.rxChunks = [];
    this.rxLength = 0;
    this.decodeChain = Promise.resolve();

    const extra: socket.TCPExtraOptions = {
      TCPNoDelay: true,
      keepAlive: true,
      socketTimeout: 6000
    };
    try {
      await tcp.setExtraOptions(extra);
    } catch (e) {}

    tcp.on('message', (info: socket.SocketMessageInfo) => {
      this.feedBytes(new Uint8Array(info.message));
    });
    tcp.on('close', () => {
      const wasOpen = this.isOpen;
      this.isOpen = false;
      if (wasOpen && this.onDisconnect !== null) {
        this.onDisconnect();
      }
    });
    tcp.on('error', () => {
      // Error details arrive via close or timeout of pending operations.
    });

    const na: connection.NetAddress = { address: this.host, port: this.port, family: 1 };
    const opts: socket.TCPConnectOptions = { address: na, timeout: 5000 };
    try {
      await tcp.connect(opts);
    } catch (e) {
      try {
        await tcp.close();
      } catch (e2) {}
      this.tcp = null;
      throw new TCastException(`连接 ${this.host}:${this.port} 失败`);
    }
  }

  private feedBytes(chunk: Uint8Array): void {
    this.rxChunks.push(chunk);
    this.rxLength += chunk.length;

    if (this.rxLength < 4) {
      return;
    }

    const merged = new Uint8Array(this.rxLength);
    let offset = 0;
    for (let i = 0; i < this.rxChunks.length; i++) {
      merged.set(this.rxChunks[i], offset);
      offset += this.rxChunks[i].length;
    }
    this.rxChunks = [];
    this.rxLength = 0;

    let pos = 0;
    const completeFrames: Uint8Array[] = [];
    while (merged.length - pos >= 4) {
      const n = (merged[pos] << 24) | (merged[pos + 1] << 16) | (merged[pos + 2] << 8) | merged[pos + 3];
      if (n <= 0 || n > 16 * 1024 * 1024) {
        pos = merged.length;
        this.rxChunks = [];
        this.rxLength = 0;
        return;
      }
      if (merged.length - pos < 4 + n) {
        break;
      }
      const f = new Uint8Array(n);
      f.set(merged.subarray(pos + 4, pos + 4 + n), 0);
      completeFrames.push(f);
      pos += 4 + n;
    }

    if (pos < merged.length) {
      const rem = new Uint8Array(merged.length - pos);
      rem.set(merged.subarray(pos), 0);
      this.rxChunks.push(rem);
      this.rxLength = rem.length;
    }

    if (completeFrames.length > 0) {
      this.decodeChain = this.decodeChain.then(async () => {
        for (let i = 0; i < completeFrames.length; i++) {
          await this.decodeOneFrame(completeFrames[i]);
        }
      }).catch(() => {});
    }
  }

  private async decodeOneFrame(raw: Uint8Array): Promise<void> {
    // Fast path: plaintext
    try {
      const s = utf8Decode(raw);
      if (isProtocolText(s)) {
        this.applyIdentityState([s], this.mode === 'auto');
        this.dispatchMessage(s);
        return;
      }
    } catch (e) {}

    if (raw.length > 0 && raw.length % 16 === 0) {
      try {
        const plain = await aesDecryptAsync(raw);
        const s2 = utf8Decode(plain);
        if (isProtocolText(s2)) {
          this.encrypted = true;
          this.applyIdentityState([s2], this.mode === 'auto');
          this.dispatchMessage(s2);
          return;
        }
      } catch (e) {}
    }

    if (!this.encrypted) {
      try {
        this.dispatchMessage(utf8Decode(raw));
      } catch (e) {}
    }
  }

  private dispatchMessage(msg: string): void {
    // Snapshot copies for iteration safety
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i](msg);
    }
    for (let i = 0; i < this.collectors.length; i++) {
      const c = this.collectors[i];
      if (!c.stopped) {
        c.msgs.push(msg);
      }
    }
  }

  private applyIdentityState(msgs: string[], allowSwitch: boolean): void {
    for (let i = 0; i < msgs.length; i++) {
      const parts = msgs[i].trim().split('>>');
      if (parts.length === 0 || parts[0] !== '159') {
        continue;
      }
      if (parts.length > 8) {
        this.tvType = parts[8];
      }
      if (parts.length > 3) {
        this.softwareVersion = parts[3];
      }
      if (parts.length > 10) {
        this.functionCode = parts[10];
      }
      if (parts.length > 5 && parts[5].length > 0) {
        this.macAddress = parts[5];
      }
      if (allowSwitch && parts.length > 6) {
        const tok = parts[6].trim();
        if (tok.length === 0) {
          this.encrypted = false;
        } else {
          const v = Number(tok);
          if (!isNaN(v)) {
            this.encrypted = (v === 1);
          }
        }
      }
    }
  }

  public async sendText(text: string): Promise<void> {
    const t = this.tcp;
    if (t === null) {
      throw new TCastException('尚未连接电视');
    }
    this.sendChain = this.sendChain.then(async () => {
      const raw = utf8Encode(text);
      // 159 identity frames are ALWAYS plaintext even when AES active
      let body: Uint8Array = raw;
      if (this.encrypted && !text.startsWith('159')) {
        body = await aesEncryptAsync(raw);
      }
      const framed = frame(body);
      const opts: socket.TCPSendOptions = { data: sliceExactBuffer(framed) };
      await t.send(opts);
    });
    return await this.sendChain;
  }

  public async collectFor(ms: number, earlyStop: (msgs: string[]) => boolean): Promise<string[]> {
    if (ms <= 0) {
      return [];
    }
    return await new Promise<string[]>((resolve) => {
      let timerId: number = -1;
      let pollId: number = -1;
      const col = new MsgCollector(() => {
        if (timerId !== -1) {
          clearTimeout(timerId);
          timerId = -1;
        }
        if (pollId !== -1) {
          clearInterval(pollId);
          pollId = -1;
        }
      });
      this.collectors.push(col);

      const finish = (): void => {
        if (col.stopped) {
          return;
        }
        col.stopped = true;
        col.stopFn();
        const idx = this.collectors.indexOf(col);
        if (idx >= 0) {
          this.collectors.splice(idx, 1);
        }
        resolve(col.msgs.slice());
      };

      timerId = setTimeout(finish, ms);
      pollId = setInterval(() => {
        if (earlyStop(col.msgs)) {
          finish();
        }
      }, 50);
    });
  }

  private hasPrefix(ms: string[], p: string): boolean {
    for (let i = 0; i < ms.length; i++) {
      if (ms[i].startsWith(p)) {
        return true;
      }
    }
    return false;
  }

  public async ping(): Promise<string> {
    await this.collectFor(200, (ms: string[]): boolean => false);
    await this.sendText('150>>');
    const ms = await this.collectFor(2000, (xs: string[]): boolean => {
      for (let i = 0; i < xs.length; i++) {
        if (isProtocolText(xs[i])) {
          return true;
        }
      }
      return false;
    });
    for (let i = 0; i < ms.length; i++) {
      if (ms[i].includes('YES')) {
        return ms[i];
      }
    }
    if (ms.length > 0) {
      return ms[0];
    }
    await this.sendText('234>>');
    const ms2 = await this.collectFor(1500, (xs: string[]): boolean => {
      for (let i = 0; i < xs.length; i++) {
        if (isProtocolText(xs[i])) {
          return true;
        }
      }
      return false;
    });
    if (ms2.length > 0) {
      return ms2[0];
    }
    throw new TCastException('心跳无响应');
  }

  public async sendKeyFast(key: string): Promise<void> {
    const code = resolveKeyCode(key, this.functionCode);
    await this.sendText(`149>>${code}`);
  }

  public async listAppsRaw(): Promise<string[]> {
    await this.collectFor(200, (ms: string[]): boolean => false);
    await this.sendText('223>>GET');
    return await this.collectFor(4000, (ms: string[]): boolean => ms.join('').length > 40);
  }

  public async launch(pkg: string): Promise<void> {
    const json = `{"action":"android.intent.action.MAIN","component":{"pkg":"${jsonEsc(pkg)}"},"category":"android.intent.category.LEANBACK_LAUNCHER"}`;
    await this.collectFor(200, (ms: string[]): boolean => false);
    await this.sendText(`263>>1>>${json}`);
    await this.collectFor(2000, (ms: string[]): boolean => this.hasPrefix(ms, '263>>'));
  }

  public async sendInstallRequest(url: string, pkg: string, label: string, sizeMb: string): Promise<void> {
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      throw new TCastException('安装链接必须以 http:// 或 https:// 开头');
    }
    const md5 = md5Hex(url);
    const fields: string[] = ['223', 'INSTALL', pkg, label, url, '2', '1', sizeMb, '', '', '', md5];
    await this.collectFor(200, (ms: string[]): boolean => false);
    await this.sendText(fields.join('>>'));
  }

  public async getLocalIp(): Promise<string> {
    const t = this.tcp;
    if (t !== null) {
      try {
        const la = await t.getLocalAddress();
        if (la.address && la.address.length > 0) {
          return la.address;
        }
      } catch (e) {}
    }
    return '';
  }

  public async close(): Promise<void> {
    this.closeInternal();
  }

  private closeInternal(): void {
    this.isOpen = false;
    for (let i = 0; i < this.collectors.length; i++) {
      this.collectors[i].stopped = true;
      this.collectors[i].stopFn();
    }
    this.collectors = [];
    const t = this.tcp;
    this.tcp = null;
    if (t !== null) {
      try {
        t.off('message');
        t.off('close');
        t.off('error');
      } catch (e) {}
      try {
        t.close();
      } catch (e) {}
    }
  }
}
