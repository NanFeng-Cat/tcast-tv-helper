package com.yufenglab.tcast;

import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Build;

import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.lang.reflect.Method;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Device gate:
 *  1) Anti-spoof / anti-emulator / anti-hook checks first.
 *  2) Form classification by model: local verified DB -> cached web lookup -> online Wikipedia lookup (async, non-blocking),
 *     with physical hinge evidence taking priority for foldables. Never classify by screen ratio alone.
 */
public final class DeviceGate {
    private DeviceGate() {}

    public static final String UNSUPPORTED_TEXT = "该机型不支持";

    public static final String FORM_SLAB = "slab";
    public static final String FORM_FOLD = "fold";
    public static final String FORM_TRIFOLD = "trifold";
    public static final String FORM_TABLET = "tablet";
    public static final String FORM_PC = "pc";

    private static final String PREF_CACHE = "tcast_gate_model_cache";
    private static final Set<String> sInFlight = ConcurrentHashMap.newKeySet();
    private static final Map<String, String> sMemCache = new ConcurrentHashMap<>();

    private static final Set<String> TRIFOLD_CODES = new HashSet<>(Arrays.asList(
            "GRL-AL10", "GRL-AL20"
    ));
    private static final Set<String> FOLD_CODES = new HashSet<>(Arrays.asList(
            "ALT-AL10", "ICL-AL10", "ICL-AL20", "DEL-AL10", "DEL-AL20",
            "VDE-AL00", "VDE-AL10", "HOP-AL00", "HOP-AL10"
    ));
    private static final Set<String> TABLET_CODES = new HashSet<>(Arrays.asList(
            "IPA2575"
    ));

    public interface LookupCallback {
        void onFormResolved(String form, String sourceCode, boolean isTriFold);
    }

    public static final class FormGuess {
        public final String form;
        public final String sourceCode; // local, web, sys, phys, cached
        public final boolean isTriFold;

        public FormGuess(String form, String sourceCode, boolean isTriFold) {
            this.form = form;
            this.sourceCode = sourceCode;
            this.isTriFold = isTriFold;
        }
    }

    public static class SpoofResult {
        public boolean spoofed = false;
        public String reason = "";
    }

    public static SpoofResult checkSpoof(Context ctx) {
        SpoofResult r = new SpoofResult();

        String model = safe(Build.MODEL);
        String device = safe(Build.DEVICE);
        String product = safe(Build.PRODUCT);
        String hardware = safe(Build.HARDWARE);
        String board = safe(Build.BOARD);
        String brand = safe(Build.BRAND);
        String fp = safe(Build.FINGERPRINT);
        String combined = (model + " " + device + " " + product + " " + hardware + " " + board + " " + brand + " " + fp).toLowerCase(Locale.US);

        String[] emuTokens = {
                "goldfish", "ranchu", "sdk_gphone", "sdk_google", "google_sdk", "emulator", "emulator64",
                "vbox86", "vboxguest", "genymotion", "bluestacks", "noxplayer", "bignox", "ldplayer", "leidian",
                "mumu", "droid4x", "windroy", "andyos", "tiantian", "microvirt"
        };
        for (String tok : emuTokens) {
            if (combined.contains(tok)) {
                r.spoofed = true;
                r.reason = "检测到模拟器环境（" + tok + "），仅限真实设备使用";
                return r;
            }
        }
        if (new File("/dev/socket/qemud").exists() || new File("/dev/qemu_pipe").exists()) {
            r.spoofed = true;
            r.reason = "检测到模拟器虚拟设备节点";
            return r;
        }
        if ("1".equals(getProp("ro.kernel.qemu"))) {
            r.spoofed = true;
            r.reason = "底层属性指示为模拟器环境";
            return r;
        }

        String sysDevice = getProp("ro.product.device");
        String sysProduct = getProp("ro.product.name");
        String sysBoard = getProp("ro.product.board");

        if (!sysDevice.isEmpty() && !sysDevice.equals(Build.DEVICE)) {
            r.spoofed = true;
            r.reason = "设备型号字段与底层硬件标识不一致（疑似机型伪装）";
            return r;
        }
        if (!sysProduct.isEmpty() && !sysProduct.equals(Build.PRODUCT)) {
            r.spoofed = true;
            r.reason = "产品型号字段与底层硬件标识不一致（疑似机型伪装）";
            return r;
        }
        if (!sysBoard.isEmpty() && !sysBoard.equals(Build.BOARD)) {
            r.spoofed = true;
            r.reason = "主板型号字段与底层硬件标识不一致（疑似机型伪装）";
            return r;
        }

        if (isHookFrameworkPresent(ctx)) {
            r.spoofed = true;
            r.reason = "检测到设备参数可能被外部框架动态修改，无法确认真实机型";
            return r;
        }

        return r;
    }

    private static String safe(String s) { return s == null ? "" : s; }

    private static String getProp(String key) {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            Method m = sp.getDeclaredMethod("get", String.class);
            m.setAccessible(true);
            Object v = m.invoke(null, key);
            return v instanceof String ? (String) v : "";
        } catch (Throwable t) {
            return "";
        }
    }

    private static boolean isHookFrameworkPresent(Context ctx) {
        try {
            Map<Thread, StackTraceElement[]> traces = Thread.getAllStackTraces();
            for (Map.Entry<Thread, StackTraceElement[]> e : traces.entrySet()) {
                StackTraceElement[] arr = e.getValue();
                if (arr == null) continue;
                for (StackTraceElement st : arr) {
                    String cn = st.getClassName();
                    if (cn != null) {
                        String low = cn.toLowerCase(Locale.US);
                        if (low.contains("xposedbridge") || low.startsWith("org.lsposed.") || low.contains("de.robv.android.xposed")) {
                            return true;
                        }
                    }
                }
            }
        } catch (Throwable ignored) { }

        String[] probes = {
                "de.robv.android.xposed.XposedBridge",
                "de.robv.android.xposed.XposedHelpers"
        };
        ClassLoader cl = ctx != null ? ctx.getClassLoader() : DeviceGate.class.getClassLoader();
        for (String name : probes) {
            try {
                Class.forName(name, false, cl);
                return true;
            } catch (Throwable ignored) { }
        }
        return false;
    }

    public static boolean hasTelephony(Context ctx) {
        try {
            return ctx.getPackageManager().hasSystemFeature(PackageManager.FEATURE_TELEPHONY);
        } catch (Throwable t) {
            return true;
        }
    }

    public static boolean isTabletShape(Context ctx) {
        FormGuess g = classifyLocal(ctx);
        return FORM_TABLET.equals(g.form) || FORM_PC.equals(g.form);
    }

    public static String safeDeviceSummary(Context ctx) {
        String m = safe(Build.MANUFACTURER) + " " + safe(Build.MODEL);
        return m.trim();
    }

    /** Pure model-code + marketing-name classification (JVM-testable, no Android runtime calls). */
    public static FormGuess classifyModelPure(String model, String marketOrCombined, int smallestWidthDp, boolean telephony, boolean pcFeature) {
        String m = safe(model).toUpperCase(Locale.US).trim();
        String all = (safe(model) + " " + safe(marketOrCombined)).toLowerCase(Locale.US);

        if (TRIFOLD_CODES.contains(m) || all.contains("mate xt") || all.contains("trifold") || all.contains("tri-fold") || all.contains("三折叠")) {
            return new FormGuess(FORM_TRIFOLD, "local", true);
        }
        if (FOLD_CODES.contains(m) || m.startsWith("SM-F")
                || all.contains("galaxy z fold") || all.contains("galaxy z flip") || all.contains("galaxy fold")
                || all.contains("mix fold") || all.contains("find n") || all.contains("magic v")
                || all.contains("x fold") || all.contains("x flip") || all.contains("pixel fold")
                || all.contains("pocket 2") || all.contains("pocket s") || all.contains("p50 pocket") || all.contains("nova flip")
                || all.contains("oneplus open") || all.contains("motorola razr") || all.contains("moto razr")
                || (all.contains("razr") && all.contains("motorola"))) {
            return new FormGuess(FORM_FOLD, "local", false);
        }
        if (TABLET_CODES.contains(m) || m.startsWith("SM-X") || m.startsWith("SM-T")) {
            return new FormGuess(FORM_TABLET, "local", false);
        }
        if (pcFeature) {
            return new FormGuess(FORM_PC, "sys", false);
        }
        if (m.startsWith("IPAD")) {
            return new FormGuess(FORM_TABLET, "local", false);
        }
        if (all.contains("matepad") || all.contains("galaxy tab") || all.contains("ipad") || all.contains("xiaomi pad")
                || all.contains("pad ") && !all.contains("pad5g")) {
            if (!telephony || smallestWidthDp >= 540) {
                return new FormGuess(FORM_TABLET, "local", false);
            }
        }
        // Non-telephony large display (sw >= 600dp) with no fold evidence counts as tablet.
        if (!telephony && smallestWidthDp >= 600) {
            return new FormGuess(FORM_TABLET, "sys", false);
        }
        if (!telephony && smallestWidthDp >= 540 && m.isEmpty()) {
            return new FormGuess(FORM_TABLET, "sys", false);
        }
        return new FormGuess(FORM_SLAB, "sys", false);
    }

    public static FormGuess classifyLocal(Context ctx) {
        int sw = 0;
        try { sw = ctx.getResources().getConfiguration().smallestScreenWidthDp; } catch (Throwable ignored) { }
        boolean tele = hasTelephony(ctx);
        boolean pc = false;
        try { pc = ctx.getPackageManager().hasSystemFeature("android.hardware.type.pc"); } catch (Throwable ignored) { }

        String model = safe(Build.MODEL);
        String combined = safe(Build.BRAND) + " " + safe(Build.MANUFACTURER) + " " + safe(Build.PRODUCT) + " " + safe(Build.DEVICE);

        FormGuess local = classifyModelPure(model, combined, sw, tele, pc);
        if ("local".equals(local.sourceCode) || FORM_PC.equals(local.form)) {
            return local;
        }

        // Check cached web result before falling back to system heuristic for unlisted models.
        String cached = readCachedWeb(ctx, model);
        if (cached != null) {
            boolean tri = FORM_TRIFOLD.equals(cached);
            return new FormGuess(cached, "web", tri);
        }

        // Unknown code (not in verified local DB and not in cache): report sys guess; caller may run web lookup to refine.
        return local;
    }

    private static String readCachedWeb(Context ctx, String model) {
        String key = safe(model).toUpperCase(Locale.US).trim();
        if (key.isEmpty() || ctx == null) return null;
        if (sMemCache.containsKey(key)) return sMemCache.get(key);
        try {
            SharedPreferences sp = ctx.getApplicationContext().getSharedPreferences(PREF_CACHE, Context.MODE_PRIVATE);
            String v = sp.getString(key, null);
            if (v != null) sMemCache.put(key, v);
            return v;
        } catch (Throwable t) {
            return null;
        }
    }

    private static void writeCachedWeb(Context ctx, String model, String form) {
        String key = safe(model).toUpperCase(Locale.US).trim();
        if (key.isEmpty() || form == null) return;
        sMemCache.put(key, form);
        try {
            if (ctx != null) {
                ctx.getApplicationContext().getSharedPreferences(PREF_CACHE, Context.MODE_PRIVATE)
                        .edit().putString(key, form).apply();
            }
        } catch (Throwable ignored) { }
    }

    /**
     * Async online model lookup (Wikipedia JSON search, quoted exact model code). Never blocks UI.
     * Runs for unknown codes and also verifies sys-heuristic results (e.g. an unlisted foldable model).
     */
    public static void lookupModelOnlineAsync(final Context ctx, final LookupCallback cb) {
        if (ctx == null) return;
        final String model = safe(Build.MODEL).toUpperCase(Locale.US).trim();
        if (model.length() < 3) return;
        if (sInFlight.contains(model)) return;
        sInFlight.add(model);

        Thread t = new Thread(new Runnable() {
            @Override
            public void run() {
                String form = null;
                try {
                    form = fetchWikipediaForm("zh.wikipedia.org", model);
                    if (form == null) form = fetchWikipediaForm("en.wikipedia.org", model);
                } catch (Throwable ignored) { }

                sInFlight.remove(model);
                if (form != null) {
                    writeCachedWeb(ctx, model, form);
                    if (cb != null) {
                        try {
                            cb.onFormResolved(form, "web", FORM_TRIFOLD.equals(form));
                        } catch (Throwable ignored) { }
                    }
                }
            }
        }, "TCastModelLookup");
        t.setDaemon(true);
        t.start();
    }

    private static String fetchWikipediaForm(String host, String modelCode) {
        HttpURLConnection conn = null;
        try {
            String q = URLEncoder.encode("\"" + modelCode + "\"", "UTF-8");
            String u = "https://" + host + "/w/api.php?action=query&list=search&srlimit=3&format=json&srsearch=" + q;
            conn = (HttpURLConnection) new URL(u).openConnection();
            conn.setConnectTimeout(3500);
            conn.setReadTimeout(3500);
            conn.setRequestMethod("GET");
            conn.setRequestProperty("User-Agent", "TCastModelCheck/1.2 (yufenglab.work; T-Cast)");
            conn.setRequestProperty("Accept", "application/json");
            if (conn.getResponseCode() != 200) return null;
            BufferedReader br = new BufferedReader(new InputStreamReader(conn.getInputStream(), StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder();
            String line;
            while ((line = br.readLine()) != null) {
                sb.append(line).append('\n');
                if (sb.length() > 262144) break;
            }
            br.close();
            return classifyWikiPayloadPure(sb.toString(), modelCode);
        } catch (Throwable t) {
            return null;
        } finally {
            if (conn != null) try { conn.disconnect(); } catch (Throwable ignored) { }
        }
    }

    private static String jsonUnescape(String s) {
        StringBuilder out = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c == '\\' && i + 1 < s.length()) {
                char n = s.charAt(++i);
                if (n == 'n') out.append(' ');
                else if (n == 't') out.append(' ');
                else if (n == 'u' && i + 4 < s.length()) {
                    try {
                        out.append((char) Integer.parseInt(s.substring(i + 1, i + 5), 16));
                        i += 4;
                    } catch (Throwable e) { out.append(n); }
                } else out.append(n);
            } else {
                out.append(c);
            }
        }
        return out.toString();
    }

    private static final Pattern DEV_WORDS_P = Pattern.compile(
            "(?i)(smartphone|phone|tablet|fold|flip|mate|galaxy|pura|pocket|pad|手机|手機|平板|折叠|摺疊|华为|華為|三星|小米|荣耀|榮耀|スマートフォン|タブレット|折りたたみ|смартфон|планшет|телефон|teléfono|móvil|movil|smartfon|telefon)");

    /** Strictly require literal model code with non-alphanumeric boundaries and nearby consumer-electronics words. */
    public static String classifyWikiPayloadPure(String json, String modelCode) {
        if (json == null || modelCode == null || modelCode.trim().length() < 3) return null;
        String code = modelCode.trim().toUpperCase(Locale.US);
        Pattern boundary = Pattern.compile("(?<![A-Z0-9])" + Pattern.quote(code) + "(?![A-Z0-9])", Pattern.CASE_INSENSITIVE);

        List<String> contexts = new ArrayList<>();
        // Parse title/snippet pairs independently to tolerate field order
        Pattern pairP = Pattern.compile("\"title\"\\s*:\\s*\"((?:\\\\.|[^\"\\\\])*)\".*?\"snippet\"\\s*:\\s*\"((?:\\\\.|[^\"\\\\])*)\"", Pattern.CASE_INSENSITIVE | Pattern.DOTALL);
        Matcher pm = pairP.matcher(json);
        while (pm.find()) {
            String title = jsonUnescape(pm.group(1)).replaceAll("<[^>]+>", " ");
            String snip = jsonUnescape(pm.group(2)).replaceAll("<[^>]+>", " ");
            contexts.add(title + " — " + snip);
        }
        if (contexts.isEmpty()) {
            Matcher tOnly = Pattern.compile("\"snippet\"\\s*:\\s*\"((?:\\\\.|[^\"\\\\])*)\"").matcher(json);
            while (tOnly.find()) {
                contexts.add(jsonUnescape(tOnly.group(1)).replaceAll("<[^>]+>", " "));
            }
        }

        for (String ctxText : contexts) {
            Matcher cm = boundary.matcher(ctxText);
            while (cm.find()) {
                int a = Math.max(0, cm.start() - 90);
                int b = Math.min(ctxText.length(), cm.end() + 90);
                String window = ctxText.substring(a, b);
                if (!DEV_WORDS_P.matcher(window).find()) continue;
                String wLow = window.toLowerCase(Locale.US);
                if (wLow.contains("tri-fold") || wLow.contains("trifold") || wLow.contains("三折") || wLow.contains("三摺") || wLow.contains("mate xt")) {
                    return FORM_TRIFOLD;
                }
                if (wLow.contains("foldable") || wLow.contains("fold") || wLow.contains("flip") || wLow.contains("折叠") || wLow.contains("摺疊")
                        || wLow.contains("折りたたみ") || wLow.contains("складн")) {
                    return FORM_FOLD;
                }
                if (wLow.contains("tablet") || wLow.contains("平板") || wLow.contains("ipad") || wLow.contains("タブレット") || wLow.contains("планшет")) {
                    return FORM_TABLET;
                }
                if (wLow.contains("smartphone") || wLow.contains("phone") || wLow.contains("手机") || wLow.contains("手機")
                        || wLow.contains("スマートフォン") || wLow.contains("смартфон") || wLow.contains("телефон") || wLow.contains("teléfono")) {
                    return FORM_SLAB;
                }
            }
        }
        return null;
    }
}
