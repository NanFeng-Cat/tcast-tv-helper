import display from '@ohos.display';
import deviceInfo from '@ohos.deviceInfo';
import http from '@ohos.net.http';

export enum GateKind {
  CHECKING = 0,
  ALLOWED = 1,
  HINGE_NEEDS_OPEN = 2,
  UNSUPPORTED_SLAB = 3,
  SPOOF_BLOCKED = 4
}

export class GateResult {
  kind: number = GateKind.CHECKING;
  detail: string = '';
  formCode: string = 'slab'; // slab | fold | trifold | tablet | pc | spoof
  sourceCode: string = 'sys'; // local | web | sys | phys | preview
  isTriFold: boolean = false;
  foldStatus: number = 0;

  constructor(kind: number, detail: string, formCode: string, sourceCode: string, isTriFold: boolean, foldStatus: number) {
    this.kind = kind;
    this.detail = detail;
    this.formCode = formCode;
    this.sourceCode = sourceCode;
    this.isTriFold = isTriFold;
    this.foldStatus = foldStatus;
  }
}

interface WikiItem {
  title?: string;
  snippet?: string;
}

interface WikiQuery {
  search?: WikiItem[];
}

interface WikiResp {
  query?: WikiQuery;
}

export class DeviceGate {
  public static readonly PREVIEW_TEXT: string = '内部预览模式 · 仅供界面查看 · 不外发';

  // Verified model codes (Huawei official support list + retail specs; never invented).
  private static readonly TRIFOLD_CODES: string[] = ['GRL-AL10', 'GRL-AL20'];
  private static readonly FOLD_CODES: string[] = [
    'ALT-AL10', 'ICL-AL10', 'ICL-AL20', 'DEL-AL10', 'DEL-AL20',
    'VDE-AL00', 'VDE-AL10', 'HOP-AL00', 'HOP-AL10'
  ];
  private static readonly TABLET_CODES: string[] = ['iPA2575'];

  // Session cache of verified online lookups: modelUpper -> formCode ('slab'|'fold'|'trifold'|'tablet') or 'none'.
  private static webFormCache: Map<string, string> = new Map<string, string>();
  private static webQueried: Set<string> = new Set<string>();

  private previewMode: boolean;
  private everFoldable: boolean = false;
  private foldCbRegistered: boolean = false;
  public onFormResolved: (() => void) | null = null;

  constructor(previewMode: boolean) {
    this.previewMode = previewMode;
  }

  public modelSummary(): string {
    return `dt=${this.safeStr('dt')}  model=${this.safeStr('pm')}  brand=${this.safeStr('mk')}  os=${this.safeStr('os')}`;
  }

  private safeStr(field: string): string {
    try {
      if (field === 'dt') {
        return String(deviceInfo.deviceType);
      }
      if (field === 'pm') {
        return String(deviceInfo.productModel);
      }
      if (field === 'mk') {
        return String(deviceInfo.marketName);
      }
      if (field === 'hw') {
        return String(deviceInfo.hardwareModel);
      }
      if (field === 'br') {
        return String(deviceInfo.brand);
      }
      if (field === 'os') {
        return String(deviceInfo.osFullName);
      }
    } catch (e) {}
    return '';
  }

  private spoofReason(): string {
    const pm = this.safeStr('pm');
    const mk = this.safeStr('mk');
    const low = (pm + ' ' + mk).toLowerCase();
    const badTokens: string[] = ['emulator', 'simulator', 'sdk_gphone', 'sdk_phone', 'goldfish', 'ranchu'];
    for (let i = 0; i < badTokens.length; i++) {
      if (low.includes(badTokens[i])) {
        return `emulator token matched: ${pm}`;
      }
    }
    return '';
  }

  private safeModelLabel(): string {
    const pm = this.safeStr('pm');
    if (pm.length > 0) {
      return pm;
    }
    const mk = this.safeStr('mk');
    return mk.length > 0 ? mk : 'unknown';
  }

  private matchAny(list: string[], value: string): boolean {
    for (let i = 0; i < list.length; i++) {
      if (list[i] === value) {
        return true;
      }
    }
    return false;
  }

  // Offline local lookup on model code + market name. Returns 'trifold' | 'fold' | 'tablet' | 'unknown'.
  private localModelForm(pm: string, mk: string): string {
    const pu = pm.trim().toUpperCase();
    const low = (pm + ' ' + mk).toLowerCase();

    if (this.matchAny(DeviceGate.TRIFOLD_CODES, pu)) {
      return 'trifold';
    }
    if (low.includes('mate xt') || low.includes('三折叠')) {
      return 'trifold';
    }

    if (this.matchAny(DeviceGate.FOLD_CODES, pu)) {
      return 'fold';
    }
    if (pu.startsWith('SM-F') && pu.length >= 6) {
      return 'fold';
    }
    const foldWords: string[] = [
      'mate x2', 'mate x3', 'mate x5', 'mate x6', 'mate x7', 'mate xs',
      'pura x', 'pocket', 'magic v', 'mix fold', 'mix flip', 'find n',
      'x fold', 'x flip', 'z fold', 'z flip', 'galaxy fold', 'galaxy z', 'razr'
    ];
    for (let i = 0; i < foldWords.length; i++) {
      if (low.includes(foldWords[i])) {
        return 'fold';
      }
    }

    if (this.matchAny(DeviceGate.TABLET_CODES, pm.trim()) || this.matchAny(DeviceGate.TABLET_CODES, pu)) {
      return 'tablet';
    }
    if (pu.startsWith('SM-X') || pu.startsWith('SM-T')) {
      return 'tablet';
    }
    const padWords: string[] = [
      'matepad', 'ipad', 'tablet', '平板', 'pad5', 'pad 5', 'pad pro', 'pad air', 'pad mini',
      'vivo pad', 'iqoo pad', 'oppo pad', '小米平板', '荣耀平板', 'galaxy tab', 'tab s9', 'tab s10', 'xiaoxin pad'
    ];
    for (let i = 0; i < padWords.length; i++) {
      if (low.includes(padWords[i])) {
        return 'tablet';
      }
    }

    return 'unknown';
  }

  public evaluate(): GateResult {
    const summary = this.modelSummary();
    if (this.previewMode) {
      return new GateResult(GateKind.ALLOWED, summary, 'tablet', 'preview', false, -1);
    }

    const spoof = this.spoofReason();
    if (spoof.length > 0) {
      return new GateResult(GateKind.SPOOF_BLOCKED, spoof + ' | ' + summary, 'spoof', 'sys', false, 0);
    }

    const dt = this.safeStr('dt');
    if (dt === 'tablet') {
      return new GateResult(GateKind.ALLOWED, summary, 'tablet', 'sys', false, -1);
    }
    if (dt === '2in1') {
      return new GateResult(GateKind.ALLOWED, summary, 'pc', 'sys', false, -1);
    }

    const pm = this.safeStr('pm');
    const mk = this.safeStr('mk');
    let form = this.localModelForm(pm, mk);
    let source = 'local';
    const modelKey = (pm.trim().length > 0 ? pm.trim() : mk.trim()).toUpperCase();

    if (form === 'unknown') {
      const cached = modelKey.length > 0 ? DeviceGate.webFormCache.get(modelKey) : undefined;
      if (cached !== undefined && cached !== 'none') {
        if (cached === 'fold' || cached === 'trifold') {
          form = cached;
          source = 'web';
        } else if (cached === 'tablet' && dt !== 'phone') {
          // Only trust tablet classification for non-phone reporting systems (e.g. OpenHarmony "default").
          return new GateResult(GateKind.ALLOWED, summary, 'tablet', 'web', false, -1);
        } else {
          form = 'slab';
          source = cached === 'slab' ? 'web' : 'sys';
        }
      }

      if (form === 'unknown') {
        // Fall back to physical hinge hardware + system deviceType.
        let foldableHw = this.everFoldable;
        try {
          if (display.isFoldable()) {
            foldableHw = true;
            this.everFoldable = true;
          }
        } catch (e) {}
        if (foldableHw) {
          form = 'fold';
          source = 'phys';
        } else {
          form = 'slab';
          source = 'sys';
        }

        // Kick off asynchronous online model lookup to verify what this model actually is.
        if (modelKey.length > 0) {
          this.kickOffWebLookup(pm.trim(), mk.trim(), modelKey);
        }
      }
    } else if (form === 'tablet' && dt === 'phone') {
      // Anti-spoof guard: a slab device reporting phone does not pass as tablet merely by market-name string alone
      // unless local verified code table matched. Re-verify via web lookup asynchronously.
      const exactCodeHit = this.matchAny(DeviceGate.TABLET_CODES, pm.trim()) || this.matchAny(DeviceGate.TABLET_CODES, pm.trim().toUpperCase());
      if (!exactCodeHit) {
        if (modelKey.length > 0) {
          this.kickOffWebLookup(pm.trim(), mk.trim(), modelKey);
        }
        form = 'slab';
        source = 'sys';
      }
    }

    if (form === 'tablet') {
      return new GateResult(GateKind.ALLOWED, summary, 'tablet', source, false, -1);
    }
    if (form === 'slab') {
      return new GateResult(GateKind.UNSUPPORTED_SLAB, summary, 'slab', source, false, 0);
    }

    // Foldable or tri-fold: ONLY physical fold/hinge state decides full expansion (never slab screen ratio).
    let st: number = -999;
    try {
      st = Number(display.getFoldStatus());
    } catch (e) {
      st = -999;
    }

    let expanded = false;
    if (st === 1) {
      // FOLD_STATUS_EXPANDED = 1 (for tri-fold, fully unfolded inner display reports EXPANDED).
      expanded = true;
    } else if (st < 0) {
      // API unavailable (e.g. non-OH runtime): only for KNOWN foldable models, use display width as soft fallback.
      expanded = this.foldedFallbackWideDisplay();
      st = -1;
    }

    if (expanded) {
      return new GateResult(GateKind.ALLOWED, summary, form, source, form === 'trifold', st);
    }
    return new GateResult(GateKind.HINGE_NEEDS_OPEN, summary, form, source, form === 'trifold', st);
  }

  private foldedFallbackWideDisplay(): boolean {
    try {
      const d = display.getDefaultDisplaySync();
      const dp = Number(d.densityPixels);
      if (dp > 0) {
        return (Number(d.width) / dp) >= 640;
      }
    } catch (e) {}
    return false;
  }

  public registerFoldListener(onChange: () => void): void {
    if (this.foldCbRegistered) {
      return;
    }
    try {
      display.on('foldStatusChange', (status: display.FoldStatus) => {
        if (status !== display.FoldStatus.FOLD_STATUS_UNKNOWN) {
          this.everFoldable = true;
        }
        onChange();
      });
      this.foldCbRegistered = true;
    } catch (e) {}
  }

  public unregisterFoldListener(): void {
    try {
      display.off('foldStatusChange');
    } catch (e) {}
    this.foldCbRegistered = false;
  }

  // MARK: - Online model lookup (Wikipedia exact-phrase search, strict model-token verification)

  private kickOffWebLookup(pm: string, mk: string, modelKey: string): void {
    if (DeviceGate.webQueried.has(modelKey)) {
      return;
    }
    DeviceGate.webQueried.add(modelKey);
    this.runWebLookup(pm.length > 0 ? pm : mk, modelKey);
  }

  private async runWebLookup(queryModel: string, modelKey: string): Promise<void> {
    let form = 'unknown';
    try {
      form = await this.fetchWikiForm(queryModel, true);
    } catch (e) {
      form = 'unknown';
    }
    if (form === 'unknown') {
      try {
        form = await this.fetchWikiForm(queryModel, false);
      } catch (e) {
        form = 'unknown';
      }
    }
    DeviceGate.webFormCache.set(modelKey, form !== 'unknown' ? form : 'none');
    if (this.onFormResolved !== null) {
      try {
        this.onFormResolved();
      } catch (e) {}
    }
  }

  private fetchWikiForm(model: string, zh: boolean): Promise<string> {
    return new Promise<string>((resolve: (v: string) => void) => {
      const host = zh ? 'zh.wikipedia.org' : 'en.wikipedia.org';
      const term = encodeURIComponent('"' + model + '"');
      const url = `https://${host}/w/api.php?action=query&list=search&srlimit=3&format=json&srsearch=${term}`;
      let req: http.HttpRequest | null = null;
      let finished = false;
      const done = (val: string): void => {
        if (finished) {
          return;
        }
        finished = true;
        try {
          if (req !== null) {
            req.destroy();
          }
        } catch (e) {}
        resolve(val);
      };
      try {
        req = http.createHttp();
        req.request(url, {
          method: http.RequestMethod.GET,
          header: { 'User-Agent': 'TCastModelCheck/1.2 (https://github.com/NanFeng-Cat/tcast-tv-helper)' },
          connectTimeout: 3000,
          readTimeout: 3500,
          expectDataType: http.HttpDataType.STRING
        }).then((resp: http.HttpResponse) => {
          try {
            const code = Number(resp.responseCode);
            if (code !== 200) {
              done('unknown');
              return;
            }
            const raw = typeof resp.result === 'string' ? resp.result as string : '';
            done(this.classifyWikiPayload(raw, model, zh));
          } catch (e) {
            done('unknown');
          }
        }).catch(() => {
          done('unknown');
        });
      } catch (e) {
        done('unknown');
      }
    });
  }

  private stripTags(s: string): string {
    let out = s;
    try {
      out = s.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ');
    } catch (e) {}
    return out;
  }

  private classifyWikiPayload(raw: string, model: string, zh: boolean): string {
    if (raw.length === 0 || raw.length > 400000) {
      return 'unknown';
    }
    try {
      const obj = JSON.parse(raw) as WikiResp;
      const items = obj && obj.query && obj.query.search ? obj.query.search : undefined;
      if (items === undefined || items.length === 0) {
        return 'unknown';
      }
      const ml = model.toLowerCase();
      for (let i = 0; i < items.length; i++) {
        const title = this.stripTags(items[i].title || '');
        const snip = this.stripTags(items[i].snippet || '');
        const combined = title + ' | ' + snip;
        const low = combined.toLowerCase();
        if (!low.includes(ml)) {
          // Model code itself must appear literally to avoid token-split false positives (e.g. ICl, ships named Hoa-01).
          continue;
        }
        // Take local context around the literal model code (prevents list pages mixing adjacent devices).
        const idx = low.indexOf(ml);
        const ctxStart = idx >= 0 ? Math.max(0, idx - 40) : 0;
        const ctxEnd = idx >= 0 ? Math.min(low.length, idx + ml.length + 25) : Math.min(low.length, 200);
        const ctx = (title + ' ' + low.substring(ctxStart, ctxEnd)).toLowerCase();

        const devWords: string[] = ['手机', '手機', 'smartphone', 'phone', '平板', 'tablet', '折叠', '摺疊', 'foldable', 'model', '型号', '型號', 'series', '系列'];
        let looksDevice = false;
        for (let j = 0; j < devWords.length; j++) {
          if (ctx.includes(devWords[j]) || title.toLowerCase().includes(devWords[j])) {
            looksDevice = true;
            break;
          }
        }
        if (!looksDevice) {
          continue;
        }

        const triWords: string[] = ['三折叠', '三折屏', '三折疊', 'tri-fold', 'trifold', 'triple-fold', 'mate xt'];
        for (let j = 0; j < triWords.length; j++) {
          if (ctx.includes(triWords[j])) {
            return 'trifold';
          }
        }
        const foldWords: string[] = [
          '折叠屏', '折叠手', '摺疊', '可折叠', 'foldable', 'fold phone', 'flip phone',
          'z fold', 'z flip', 'pura x', 'pocket 2', 'pocket s', 'mix fold', 'find n', 'magic v'
        ];
        for (let j = 0; j < foldWords.length; j++) {
          if (ctx.includes(foldWords[j])) {
            return 'fold';
          }
        }
        const padWords: string[] = ['平板电脑', '平板電腦', 'tablet', 'matepad', 'ipad', '平板'];
        for (let j = 0; j < padWords.length; j++) {
          if (ctx.includes(padWords[j])) {
            return 'tablet';
          }
        }
        const slabWords: string[] = ['智能手机', '智慧型手機', 'smartphone', '手机', '手機'];
        for (let j = 0; j < slabWords.length; j++) {
          if (ctx.includes(slabWords[j])) {
            return 'slab';
          }
        }
      }
    } catch (e) {
      return 'unknown';
    }
    return 'unknown';
  }
}
