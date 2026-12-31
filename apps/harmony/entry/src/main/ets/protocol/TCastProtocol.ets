import util from '@ohos.util';
import cryptoFramework from '@ohos.security.cryptoFramework';

export class InstallStatus {
  kind: string;
  code: string;

  constructor(kind: string, code: string) {
    this.kind = kind;
    this.code = code;
  }
}

export class DiscoveredDevice {
  ip: string = '';
  name: string = '';
  mac: string = '';
  functionCode: string = '';
  kind: number = 0;
  protocolVersion: string = '';
}

export class TCastException extends Error {
  constructor(msg: string) {
    super(msg);
    this.name = 'TCastException';
  }
}

const KEY_CODES: Map<string, number> = buildKeyMap();

function buildKeyMap(): Map<string, number> {
  const m = new Map<string, number>();
  m.set('up', 11);
  m.set('down', 12);
  m.set('left', 13);
  m.set('right', 14);
  m.set('ok', 15);
  m.set('center', 15);
  m.set('back', 16);
  m.set('menu', 18);
  m.set('home', 19);
  m.set('power', 20);
  m.set('volup', 21);
  m.set('voldown', 22);
  m.set('mute', 23);
  m.set('chup', 27);
  m.set('chdown', 28);
  m.set('enter', 68);
  return m;
}

const AES_KEY_STR: string = 'tnscreentnscreen';

export function utf8Encode(text: string): Uint8Array {
  const enc: util.TextEncoder = new util.TextEncoder('utf-8');
  return enc.encodeInto(text);
}

export function utf8Decode(bytes: Uint8Array): string {
  const dec: util.TextDecoder = new util.TextDecoder('utf-8');
  return dec.decode(bytes);
}

export function bytesToHex(bytes: Uint8Array): string {
  const chars: string[] = [];
  for (let i = 0; i < bytes.length; i++) {
    chars.push(bytes[i].toString(16).padStart(2, '0'));
  }
  return chars.join('');
}

export function hexToBytes(hex: string): Uint8Array {
  const clean = hex.trim();
  if (clean.length % 2 !== 0) {
    return new Uint8Array(0);
  }
  const out = new Uint8Array(clean.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(clean.substring(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export function concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

export function sliceExactBuffer(bytes: Uint8Array): ArrayBuffer {
  const copy = new Uint8Array(bytes.length);
  copy.set(bytes, 0);
  return copy.buffer;
}

function getKeyBytes(): Uint8Array {
  return utf8Encode(AES_KEY_STR);
}

function getIvBytes(): Uint8Array {
  const iv = new Uint8Array(16);
  const hex = '1234567890abcdef';
  for (let i = 0; i < 16; i++) {
    iv[i] = parseInt(hex.charAt(i), 16);
  }
  return iv;
}

async function convertAesKey(): Promise<cryptoFramework.SymKey> {
  const gen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES128');
  const blob: cryptoFramework.DataBlob = { data: getKeyBytes() };
  return await gen.convertKey(blob);
}

export async function aesEncryptAsync(plain: Uint8Array): Promise<Uint8Array> {
  const key: cryptoFramework.SymKey = await convertAesKey();
  const ivSpec: cryptoFramework.IvParamsSpec = {
    algName: 'IvParamsSpec',
    iv: { data: getIvBytes() }
  };
  const modes: string[] = ['AES128|CBC|PKCS7', 'AES128|CBC|PKCS5'];
  for (let i = 0; i < modes.length; i++) {
    try {
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher(modes[i]);
      await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, key, ivSpec);
      const blob: cryptoFramework.DataBlob = { data: plain };
      const res: cryptoFramework.DataBlob = await cipher.doFinal(blob);
      return res.data;
    } catch (e) {
      if (i === modes.length - 1) {
        throw e as Error;
      }
    }
  }
  throw new TCastException('AES encrypt failed');
}

export async function aesDecryptAsync(data: Uint8Array): Promise<Uint8Array> {
  const key: cryptoFramework.SymKey = await convertAesKey();
  const ivSpec: cryptoFramework.IvParamsSpec = {
    algName: 'IvParamsSpec',
    iv: { data: getIvBytes() }
  };
  const modes: string[] = ['AES128|CBC|PKCS7', 'AES128|CBC|PKCS5'];
  for (let i = 0; i < modes.length; i++) {
    try {
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher(modes[i]);
      await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, key, ivSpec);
      const blob: cryptoFramework.DataBlob = { data: data };
      const res: cryptoFramework.DataBlob = await cipher.doFinal(blob);
      return res.data;
    } catch (e) {
      if (i === modes.length - 1) {
        throw e as Error;
      }
    }
  }
  throw new TCastException('AES decrypt failed');
}

export function md5Hex(text: string): string {
  const md: cryptoFramework.Md = cryptoFramework.createMd('MD5');
  const blob: cryptoFramework.DataBlob = { data: utf8Encode(text) };
  md.updateSync(blob);
  const out: cryptoFramework.DataBlob = md.digestSync();
  return bytesToHex(out.data);
}

export function frame(payload: Uint8Array): Uint8Array {
  const out = new Uint8Array(4 + payload.length);
  const n: number = payload.length;
  out[0] = (n >>> 24) & 0xFF;
  out[1] = (n >>> 16) & 0xFF;
  out[2] = (n >>> 8) & 0xFF;
  out[3] = n & 0xFF;
  out.set(payload, 4);
  return out;
}

export function isProtocolText(text: string): boolean {
  if (text.length === 0) {
    return false;
  }
  for (let i = 0; i < text.length; i++) {
    const v = text.charCodeAt(i);
    const ok = (v === 9 || v === 10 || v === 13 || (v >= 32 && v !== 127));
    if (!ok) {
      return false;
    }
  }
  const t = text.trim();
  if (t.length === 0) {
    return false;
  }
  if (t.startsWith('{')) {
    return true;
  }
  const segs = t.split('>>');
  const head = segs[0].trim();
  if (head.length === 0) {
    return false;
  }
  const n = Number(head);
  return !isNaN(n) && head.length > 0 && (head[0] === '-' ? head.length > 1 : true);
}

function isDigitsRemovingFirstDot(s: string): boolean {
  if (s.length === 0) {
    return false;
  }
  let dotSeen = false;
  let digits = 0;
  for (let i = 0; i < s.length; i++) {
    const c = s.charAt(i);
    if (c === '.') {
      if (dotSeen) {
        return false;
      }
      dotSeen = true;
    } else if (c >= '0' && c <= '9') {
      digits++;
    } else {
      return false;
    }
  }
  return digits > 0;
}

export function parseInstallStatus(msg: string, pkg: string): InstallStatus | null {
  const parts = msg.split('>>');
  if (parts.length < 3 || parts[0] !== '223') {
    return null;
  }
  const p3: string | undefined = parts.length > 3 ? parts[3] : undefined;
  if (!(pkg === parts[2] || (p3 !== undefined && pkg === p3))) {
    return null;
  }
  if (parts[1] !== 'INSTALL' && parts[1] !== 'PROGRESS') {
    return null;
  }
  if (parts.length > 4) {
    for (let i = 4; i < parts.length; i++) {
      const tok = parts[i].trim();
      const low = tok.toLowerCase();
      if (tok === '1' || tok === '2' || tok === '3' || tok === '4' || tok === '5' ||
        low === 'denied' || low === 'confirm_pending' || low.includes('confirm')) {
        const nxt = (i + 1 < parts.length) ? parts[i + 1].trim() : '';
        const extra = (tok === '1' && nxt.length > 0 && isDigitsRemovingFirstDot(nxt)) ? (':' + nxt) : '';
        return new InstallStatus(parts[1], tok + extra);
      }
    }
  }
  return new InstallStatus(parts[1], '');
}

export function parseDiscoveryReply(text: string): DiscoveredDevice | null {
  const parts = text.split(':');
  if (parts.length < 6 || parts[3] !== 'TV') {
    return null;
  }
  const kind = Number(parts[4]);
  if (isNaN(kind)) {
    return null;
  }
  const tail = parts.slice(5).join(':').replace(new RegExp('\u0000', 'g'), '');
  const ep = tail.split(':');
  const fc = ep.length > 1 ? ep[1] : '';
  const macRaw = ep.length > 3 ? ep[3] : '';
  const mac = macRaw.replace(new RegExp('&#058', 'g'), ':');
  const name = parts[2].replace(new RegExp('&#058', 'g'), ':');
  const d = new DiscoveredDevice();
  d.name = name;
  d.mac = mac;
  d.functionCode = fc;
  d.kind = kind;
  d.protocolVersion = parts[0];
  return d;
}

export function parseMac(mac: string): Uint8Array | null {
  const hex = mac.replace(new RegExp('[:-]', 'g'), '').replace(new RegExp(' ', 'g'), '').trim();
  if (hex.length !== 12) {
    return null;
  }
  const out = new Uint8Array(6);
  for (let i = 0; i < 6; i++) {
    const sub = hex.substring(i * 2, i * 2 + 2);
    const v = parseInt(sub, 16);
    if (isNaN(v) || v < 0 || v > 255) {
      return null;
    }
    out[i] = v;
  }
  return out;
}

export function buildMagicPacket(macBytes: Uint8Array): Uint8Array {
  const pkt = new Uint8Array(102);
  for (let i = 0; i < 6; i++) {
    pkt[i] = 0xFF;
  }
  for (let i = 0; i < 16; i++) {
    for (let j = 0; j < 6; j++) {
      pkt[6 + i * 6 + j] = macBytes[j];
    }
  }
  return pkt;
}

export function jsonEsc(s: string): string {
  let out = '';
  for (let i = 0; i < s.length; i++) {
    const c = s.charAt(i);
    if (c === '"') {
      out += '\\"';
    } else if (c === '\\') {
      out += '\\\\';
    } else if (c === '\n') {
      out += '\\n';
    } else if (c === '\r') {
      out += '\\r';
    } else if (c === '\t') {
      out += '\\t';
    } else {
      const code = s.charCodeAt(i);
      if (code < 32) {
        out += '\\u' + code.toString(16).padStart(4, '0');
      } else {
        out += c;
      }
    }
  }
  return out;
}

export function resolveKeyCode(key: string, functionCode: string): number {
  const k = key.trim().toLowerCase();
  let code: number = -1;
  if (KEY_CODES.has(k)) {
    const v = KEY_CODES.get(k);
    if (v !== undefined) {
      code = v;
    }
  } else {
    const n = Number(k);
    if (!isNaN(n)) {
      code = Math.floor(n);
    }
  }
  if (code < 0) {
    throw new TCastException('Unknown key: ' + key);
  }
  if (k === 'home' && functionCode.length > 15 && functionCode.charAt(15) === '1') {
    code = 45;
  }
  return code;
}

export function extractPackages(rawMsgs: string[]): string[] {
  const raw = rawMsgs.join('\n');
  const re = new RegExp('[a-zA-Z][a-zA-Z0-9_]*(?:\\.[a-zA-Z][a-zA-Z0-9_]*)+', 'g');
  const pkgs: string[] = [];
  const matches = raw.match(re);
  if (matches !== null) {
    for (let i = 0; i < matches.length; i++) {
      const p = matches[i];
      if (p.startsWith('android.intent') || p.startsWith('android.category') || p.includes('MagiConnect')) {
        continue;
      }
      if (!pkgs.includes(p)) {
        pkgs.push(p);
      }
    }
  }
  pkgs.sort();
  return pkgs;
}
