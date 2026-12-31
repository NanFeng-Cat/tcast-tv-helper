import socket from '@ohos.net.socket';
import connection from '@ohos.net.connection';
import fs from '@ohos.file.fs';
import {
  aesEncryptAsync,
  buildMagicPacket,
  bytesToHex,
  concatBytes,
  DiscoveredDevice,
  frame,
  hexToBytes,
  parseDiscoveryReply,
  parseInstallStatus,
  parseMac,
  resolveKeyCode,
  sliceExactBuffer,
  utf8Decode,
  utf8Encode
} from './TCastProtocol';

export class SelfTestReport {
  passed: number = 0;
  failed: number = 0;
  lines: string[] = [];
}

export async function runProtocolSelfTest(): Promise<SelfTestReport> {
  const r = new SelfTestReport();

  const aesPlain = [
    '68656c6c6f',
    '3135303e3e',
    '7b22706b67223a22636f6d2e6578616d706c652e64656d6f22227d'
  ];
  const aesEnc = [
    'f15880612c7ffe885be4d8b1cdc9818e',
    'e10dc7374f2a0370f70b9c93759ae2cc'
  ];

  // Vector 1 & 2 verified from Python golden vectors (AesCases[0], AesCases[2])
  try {
    const p0 = hexToBytes('68656c6c6f');
    const e0 = await aesEncryptAsync(p0);
    const ok = bytesToHex(e0) === 'f15880612c7ffe885be4d8b1cdc9818e';
    if (ok) { r.passed++; } else { r.failed++; }
    r.lines.push((ok ? 'PASS ' : 'FAIL ') + `AES 加密向量 hello -> ${bytesToHex(e0)}`);
  } catch (e) {
    r.failed++;
    r.lines.push('FAIL AES 加密抛异常');
  }

  try {
    const p1 = hexToBytes('3135303e3e');
    const e1 = await aesEncryptAsync(p1);
    const ok = bytesToHex(e1) === 'e10dc7374f2a0370f70b9c93759ae2cc';
    if (ok) { r.passed++; } else { r.failed++; }
    r.lines.push((ok ? 'PASS ' : 'FAIL ') + 'AES 加密向量 150>>');
  } catch (e) {
    r.failed++;
    r.lines.push('FAIL AES 加密 150>> 抛异常');
  }

  // Framing & partial buffer
  try {
    const f1 = frame(utf8Encode('150>>'));
    const f2 = frame(utf8Encode('159>>1>>0'));
    const joined = concatBytes(f1, f2);
    const ok = joined.length === 4 + 5 + 4 + 10 && joined[3] === 5 && joined[4] === 0x31;
    if (ok) { r.passed++; } else { r.failed++; }
    r.lines.push((ok ? 'PASS ' : 'FAIL ') + '4 字节大端帧打包');
  } catch (e) {
    r.failed++;
  }

  // Install status
  const st1 = parseInstallStatus('223>>PROGRESS>>com.example.demo>>Demo>>host>>1>>45', 'com.example.demo');
  const okSt = st1 !== null && st1.kind === 'PROGRESS' && st1.code === '1:45';
  if (okSt) { r.passed++; } else { r.failed++; }
  r.lines.push((okSt ? 'PASS ' : 'FAIL ') + '223>>PROGRESS 进度解析 (1:45)');

  const st2 = parseInstallStatus('223>>PROGRESS>>com.other.app>>Other>>1>>20', 'com.example.demo');
  const okSt2 = st2 === null;
  if (okSt2) { r.passed++; } else { r.failed++; }
  r.lines.push((okSt2 ? 'PASS ' : 'FAIL ') + '不同包名安装进度过滤');

  // Discovery
  const d1 = parseDiscoveryReply('1:1710000000000:My&#058TV:TV:1:fc&#058x:abc:AA&#058BB&#058CC&#058DD&#058EE&#058FF:extra');
  const okD1 = d1 !== null && d1.name === 'My:TV' && d1.mac === 'extra' && d1.functionCode === 'abc';
  if (okD1) { r.passed++; } else { r.failed++; }
  r.lines.push((okD1 ? 'PASS ' : 'FAIL ') + 'UDP 发现报文冒号转义解析');

  // WOL magic packet
  const mac = parseMac('AA:BB:CC:DD:EE:FF');
  if (mac !== null) {
    const pkt = buildMagicPacket(mac);
    const ok = pkt.length === 102 && pkt[0] === 0xFF && pkt[6] === 0xAA && pkt[101] === 0xFF;
    if (ok) { r.passed++; } else { r.failed++; }
    r.lines.push((ok ? 'PASS ' : 'FAIL ') + 'WOL 102 字节魔术包');
  } else {
    r.failed++;
  }

  // Keycode home branch
  const c1 = resolveKeyCode('home', '');
  const c2 = resolveKeyCode('home', '0000000000000001');
  const okK = c1 === 19 && c2 === 45;
  if (okK) { r.passed++; } else { r.failed++; }
  r.lines.push((okK ? 'PASS ' : 'FAIL ') + 'home 键 functionCode 分支 (19/45)');

  // UTF8 roundtrip
  const sample = '电视遥控中文字符 223>>GET';
  const okU = utf8Decode(utf8Encode(sample)) === sample;
  if (okU) { r.passed++; } else { r.failed++; }
  r.lines.push((okU ? 'PASS ' : 'FAIL ') + 'UTF-8 中文编解码往返');

  return r;
}

export async function discoverTVs(timeoutMs: number, onFound: (d: DiscoveredDevice) => void): Promise<DiscoveredDevice[]> {
  const found: DiscoveredDevice[] = [];
  const udp = socket.constructUDPSocketInstance();
  const extra: socket.UDPExtraOptions = { reuseAddress: true };
  try {
    await udp.setExtraOptions(extra);
  } catch (e) {}

  // Try binding 6537..6557 then fallback to port 0
  let bound = false;
  for (let p = 6537; p <= 6557; p++) {
    try {
      const bindAddr: connection.NetAddress = { address: '0.0.0.0', port: p, family: 1 };
      await udp.bind(bindAddr);
      bound = true;
      break;
    } catch (e) {}
  }
  if (!bound) {
    try {
      const bind0: connection.NetAddress = { address: '0.0.0.0', port: 0, family: 1 };
      await udp.bind(bind0);
      bound = true;
    } catch (e) {}
  }

  udp.on('message', (info: socket.SocketMessageInfo) => {
    try {
      const text = utf8Decode(new Uint8Array(info.message));
      const d = parseDiscoveryReply(text);
      if (d !== null && (d.kind === 1 || d.kind === 3 || d.kind === 4)) {
        d.ip = info.remoteInfo.address;
        let dup = false;
        for (let i = 0; i < found.length; i++) {
          if (found[i].ip === d.ip) {
            dup = true;
            break;
          }
        }
        if (!dup) {
          found.push(d);
          onFound(d);
        }
      }
    } catch (e) {}
  });

  const sendProbe = async (): Promise<void> => {
    try {
      const pkt = `1:${Date.now()}:T-Cast-Phone:PHONE:1:T-Cast-Phone:tcast:0:0\u0000`;
      const dest: connection.NetAddress = { address: '255.255.255.255', port: 6537, family: 1 };
      const opt: socket.UDPSendOptions = { data: sliceExactBuffer(utf8Encode(pkt)), address: dest };
      await udp.send(opt);
    } catch (e) {}
  };

  await sendProbe();
  await new Promise<void>((resolve) => {
    setTimeout(resolve, Math.floor(timeoutMs / 2));
  });
  await sendProbe();
  await new Promise<void>((resolve) => {
    setTimeout(resolve, Math.floor(timeoutMs - Math.floor(timeoutMs / 2)));
  });

  try {
    udp.off('message');
  } catch (e) {}
  try {
    await udp.close();
  } catch (e) {}

  found.sort((a: DiscoveredDevice, b: DiscoveredDevice): number => a.ip.localeCompare(b.ip));
  return found;
}

export async function sendWakeOnLan(mac: string): Promise<void> {
  const m = parseMac(mac);
  if (m === null) {
    throw new Error('MAC 格式不正确，应为 AA:BB:CC:DD:EE:FF');
  }
  const pkt = buildMagicPacket(m);
  const udp = socket.constructUDPSocketInstance();
  const extra: socket.UDPExtraOptions = { reuseAddress: true };
  try {
    await udp.setExtraOptions(extra);
  } catch (e) {}
  const b0: connection.NetAddress = { address: '0.0.0.0', port: 0, family: 1 };
  await udp.bind(b0);

  for (let i = 0; i < 5; i++) {
    const a1: connection.NetAddress = { address: '255.255.255.255', port: 7778, family: 1 };
    await udp.send({ data: sliceExactBuffer(pkt), address: a1 });
    if (i === 0) {
      const a2: connection.NetAddress = { address: '255.255.255.255', port: 9, family: 1 };
      await udp.send({ data: sliceExactBuffer(pkt), address: a2 });
    }
    await new Promise<void>((resolve) => {
      setTimeout(resolve, 1000);
    });
  }

  try {
    await udp.close();
  } catch (e) {}
}

export class LocalApkServer {
  private srv: socket.TCPSocketServer | null = null;
  private data: Uint8Array | null = null;
  private fileName: string = 'app.apk';
  public port: number = 0;
  private running: boolean = false;

  public async start(filePath: string, localIp: string): Promise<string> {
    await this.stop();

    const file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    try {
      const st: fs.Stat = fs.statSync(file.fd);
      const total = st.size;
      if (total <= 0 || total > 256 * 1024 * 1024) {
        throw new Error('APK 文件为空或超过 256MB 内存分发上限');
      }
      const buf = new ArrayBuffer(total);
      fs.readSync(file.fd, buf);
      this.data = new Uint8Array(buf);
    } finally {
      try {
        fs.closeSync(file);
      } catch (e) {}
    }

    const s = socket.constructTCPSocketServerInstance();
    this.srv = s;
    const extra: socket.TCPExtraOptions = { reuseAddress: true, TCPNoDelay: true };
    try {
      await s.setExtraOptions(extra);
    } catch (e) {}

    const listenAddr: connection.NetAddress = { address: '0.0.0.0', port: 0, family: 1 };
    await s.listen(listenAddr);
    const la = await s.getLocalAddress();
    this.port = la.port !== undefined ? la.port : 0;
    this.running = true;

    s.on('connect', (client: socket.TCPSocketConnection) => {
      this.handleClient(client);
    });

    const ip = localIp.length > 0 ? localIp : '127.0.0.1';
    return `http://${ip}:${this.port}/app.apk`;
  }

  private handleClient(client: socket.TCPSocketConnection): void {
    let reqChunks: Uint8Array[] = [];
    let totalLen = 0;
    let responded = false;

    client.on('message', (info: socket.SocketMessageInfo) => {
      if (responded) {
        return;
      }
      const c = new Uint8Array(info.message);
      reqChunks.push(c);
      totalLen += c.length;
      if (totalLen > 32768) {
        responded = true;
        client.close();
        return;
      }

      const all = new Uint8Array(totalLen);
      let off = 0;
      for (let i = 0; i < reqChunks.length; i++) {
        all.set(reqChunks[i], off);
        off += reqChunks[i].length;
      }
      const req = utf8Decode(all);
      if (!req.includes('\r\n\r\n')) {
        return;
      }
      responded = true;
      this.serveRequest(client, req);
    });
  }

  private async serveRequest(client: socket.TCPSocketConnection, req: string): Promise<void> {
    const body = this.data;
    if (body === null || !this.running) {
      try {
        await client.close();
      } catch (e) {}
      return;
    }

    const lines = req.split('\r\n');
    let start: number = 0;
    let end: number = body.length - 1;
    let partial = false;

    for (let i = 1; i < lines.length; i++) {
      const line = lines[i];
      if (line.toLowerCase().startsWith('range:')) {
        const val = line.substring(6).trim();
        if (val.startsWith('bytes=')) {
          const spec = val.substring(6);
          const pieces = spec.split('-');
          if (pieces.length === 2) {
            const sPart = pieces[0].trim();
            const ePart = pieces[1].trim();
            if (sPart.length > 0) {
              const sv = Number(sPart);
              if (!isNaN(sv) && sv >= 0) {
                start = Math.floor(sv);
                if (ePart.length > 0) {
                  const ev = Number(ePart);
                  if (!isNaN(ev)) {
                    end = Math.min(Math.floor(ev), body.length - 1);
                  }
                }
              }
            } else if (ePart.length > 0) {
              const suffix = Number(ePart);
              if (!isNaN(suffix)) {
                start = suffix >= body.length ? 0 : body.length - Math.floor(suffix);
              }
            }
            if (start < body.length && start >= 0) {
              partial = true;
            }
          }
        }
      }
    }

    if (start > end || start < 0 || body.length === 0) {
      const h416 = utf8Encode('HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
      await client.send({ data: sliceExactBuffer(h416) });
      await client.close();
      return;
    }

    const count = end - start + 1;
    const status = partial ? '206 Partial Content' : '200 OK';
    let h = `HTTP/1.1 ${status}\r\nContent-Type: application/vnd.android.package-archive\r\nContent-Length: ${count}\r\nAccept-Ranges: bytes\r\nConnection: close\r\n`;
    if (partial) {
      h += `Content-Range: bytes ${start}-${end}/${body.length}\r\n`;
    }
    h += '\r\n';
    await client.send({ data: sliceExactBuffer(utf8Encode(h)) });

    const chunkSize = 65536;
    let pos = start;
    while (pos <= end) {
      const n = Math.min(chunkSize, end - pos + 1);
      const chunk = new Uint8Array(n);
      chunk.set(body.subarray(pos, pos + n), 0);
      await client.send({ data: sliceExactBuffer(chunk) });
      pos += n;
    }
    await client.close();
  }

  public async stop(): Promise<void> {
    this.running = false;
    this.data = null;
    const s = this.srv;
    this.srv = null;
    if (s !== null) {
      try {
        s.off('connect');
      } catch (e) {}
      try {
        await s.close();
      } catch (e) {}
    }
  }
}
