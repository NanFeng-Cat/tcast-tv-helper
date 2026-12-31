package com.yufenglab.tcast;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.InterfaceAddress;
import java.net.NetworkInterface;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * Pure-Java T-Cast / MagiConnect protocol implementation.
 * Zero Android dependencies so the exact same source runs on JVM (selftest) and Android ART.
 */
public class TCastProtocol {
    public static final int DEFAULT_PORT = 6553;
    public static final int MAX_FRAME = 16 * 1024 * 1024;
    private static final byte[] AES_KEY = "tnscreentnscreen".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] AES_IV = new byte[] {
            0x12, 0x34, 0x56, 0x78, (byte) 0x90, (byte) 0xab, (byte) 0xcd, (byte) 0xef,
            0x12, 0x34, 0x56, 0x78, (byte) 0x90, (byte) 0xab, (byte) 0xcd, (byte) 0xef
    };

    public static final Map<String, Integer> KEYCODES = new LinkedHashMap<String, Integer>();
    static {
        KEYCODES.put("up", 11);
        KEYCODES.put("down", 12);
        KEYCODES.put("left", 13);
        KEYCODES.put("right", 14);
        KEYCODES.put("ok", 15);
        KEYCODES.put("center", 15);
        KEYCODES.put("back", 16);
        KEYCODES.put("menu", 18);
        KEYCODES.put("home", 19);
        KEYCODES.put("power", 20);
        KEYCODES.put("volup", 21);
        KEYCODES.put("voldown", 22);
        KEYCODES.put("mute", 23);
        KEYCODES.put("chup", 27);
        KEYCODES.put("chdown", 28);
        KEYCODES.put("enter", 68);
    }

    public static class TCastException extends Exception {
        public TCastException(String msg) { super(msg); }
        public TCastException(String msg, Throwable cause) { super(msg, cause); }
    }

    public static class DiscoveredDevice {
        public String ip = "";
        public String name = "";
        public String mac = "";
        public String functionCode = "";
        public int kind;
        public String protocolVersion = "";
    }

    // ---------------- Crypto & framing (pure static, testable) ----------------

    public static byte[] aesEncrypt(byte[] plain) throws Exception {
        Cipher c = Cipher.getInstance("AES/CBC/PKCS5Padding");
        c.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(AES_KEY, "AES"), new IvParameterSpec(AES_IV));
        return c.doFinal(plain);
    }

    public static byte[] aesDecrypt(byte[] enc) throws Exception {
        Cipher c = Cipher.getInstance("AES/CBC/PKCS5Padding");
        c.init(Cipher.DECRYPT_MODE, new SecretKeySpec(AES_KEY, "AES"), new IvParameterSpec(AES_IV));
        return c.doFinal(enc);
    }

    public static byte[] frame(byte[] payload) {
        byte[] out = new byte[4 + payload.length];
        int n = payload.length;
        out[0] = (byte) ((n >>> 24) & 0xFF);
        out[1] = (byte) ((n >>> 16) & 0xFF);
        out[2] = (byte) ((n >>> 8) & 0xFF);
        out[3] = (byte) (n & 0xFF);
        System.arraycopy(payload, 0, out, 4, payload.length);
        return out;
    }

    /** Extract complete raw frames from buffer, keeping partial remainder in place. */
    public static List<byte[]> extractRawFrames(List<Byte> buffer) throws TCastException {
        List<byte[]> output = new ArrayList<byte[]>();
        int offset = 0;
        while (buffer.size() - offset >= 4) {
            long n = ((long) (buffer.get(offset) & 0xFF) << 24)
                    | ((long) (buffer.get(offset + 1) & 0xFF) << 16)
                    | ((long) (buffer.get(offset + 2) & 0xFF) << 8)
                    | (long) (buffer.get(offset + 3) & 0xFF);
            if (n == 0 || n > MAX_FRAME) {
                throw new TCastException("Invalid frame length: " + n);
            }
            if (buffer.size() - offset < 4 + (int) n) break;
            byte[] payload = new byte[(int) n];
            for (int i = 0; i < (int) n; i++) payload[i] = buffer.get(offset + 4 + i);
            output.add(payload);
            offset += 4 + (int) n;
        }
        for (int i = 0; i < offset; i++) buffer.remove(0);
        return output;
    }

    public static boolean isProtocolText(String text) {
        if (text == null || text.length() == 0) return false;
        for (int i = 0; i < text.length(); i++) {
            int ch = text.charAt(i);
            boolean ok = (ch == 9 || ch == 10 || ch == 13 || (ch >= 32 && ch != 127));
            if (!ok) return false;
        }
        String t = text.trim();
        if (t.length() == 0) return false;
        if (t.startsWith("{")) return true;
        int idx = t.indexOf(">>");
        String head = (idx >= 0 ? t.substring(0, idx) : t).trim();
        if (head.length() == 0) return false;
        try {
            Integer.parseInt(head);
            return true;
        } catch (NumberFormatException e) {
            return false;
        }
    }

    private static boolean isDigitsRemovingFirstDot(String s) {
        boolean dotSeen = false;
        int digits = 0;
        for (int i = 0; i < s.length(); i++) {
            char ch = s.charAt(i);
            if (ch == '.') {
                if (dotSeen) return false;
                dotSeen = true;
            } else if (ch >= '0' && ch <= '9') {
                digits++;
            } else {
                return false;
            }
        }
        return digits > 0;
    }

    /** Returns "KIND|code[:extra]" or null, matching Python parse_install_status. */
    public static String parseInstallStatus(String msg, String pkg) {
        if (msg == null) return null;
        String[] parts = msg.split(">>", -1);
        if (parts.length < 3 || !"223".equals(parts[0])) return null;
        String p3 = parts.length > 3 ? parts[3] : null;
        if (!(pkg.equals(parts[2]) || (p3 != null && pkg.equals(p3)))) return null;
        if (!("INSTALL".equals(parts[1]) || "PROGRESS".equals(parts[1]))) return null;
        for (int i = 4; i < parts.length; i++) {
            String tok = parts[i].trim();
            String low = tok.toLowerCase(Locale.US);
            if ("1".equals(tok) || "2".equals(tok) || "3".equals(tok) || "4".equals(tok) || "5".equals(tok)
                    || "denied".equals(low) || "confirm_pending".equals(low) || low.contains("confirm")) {
                String nxt = (i + 1 < parts.length) ? parts[i + 1].trim() : "";
                String extra = ("1".equals(tok) && nxt.length() > 0 && isDigitsRemovingFirstDot(nxt)) ? (":" + nxt) : "";
                return parts[1] + "|" + tok + extra;
            }
        }
        return parts[1] + "|";
    }

    public static DiscoveredDevice parseDiscoveryReply(String text) {
        if (text == null) return null;
        String[] parts = text.split(":", -1);
        if (parts.length < 6 || !"TV".equals(parts[3])) return null;
        int kind;
        try {
            kind = Integer.parseInt(parts[4]);
        } catch (NumberFormatException e) {
            return null;
        }
        StringBuilder exSb = new StringBuilder();
        for (int i = 5; i < parts.length; i++) {
            if (i > 5) exSb.append(':');
            exSb.append(parts[i]);
        }
        String extra = exSb.toString().replace("\u0000", "");
        String[] ep = extra.split(":", -1);
        String fc = ep.length > 1 ? ep[1] : "";
        String mac = (ep.length > 3 ? ep[3] : "").replace("&#058", ":");
        String name = parts[2].replace("&#058", ":");
        DiscoveredDevice d = new DiscoveredDevice();
        d.name = name;
        d.mac = mac;
        d.functionCode = fc;
        d.kind = kind;
        d.protocolVersion = parts[0];
        return d;
    }

    public static byte[] parseMac(String mac) throws TCastException {
        String hex = mac.replace("-", "").replace(":", "").replace(" ", "").trim();
        if (hex.length() != 12) throw new TCastException("MAC must be 12 hex digits");
        byte[] out = new byte[6];
        try {
            for (int i = 0; i < 6; i++) out[i] = (byte) Integer.parseInt(hex.substring(i * 2, i * 2 + 2), 16);
        } catch (NumberFormatException e) {
            throw new TCastException("Invalid MAC hex");
        }
        return out;
    }

    public static String md5Hex(String s) throws Exception {
        MessageDigest md = MessageDigest.getInstance("MD5");
        byte[] d = md.digest(s.getBytes(StandardCharsets.UTF_8));
        StringBuilder sb = new StringBuilder();
        for (byte b : d) sb.append(String.format(Locale.US, "%02x", b & 0xFF));
        return sb.toString();
    }

    public static byte[] buildMagicPacket(byte[] mac6) {
        byte[] pkt = new byte[102];
        Arrays.fill(pkt, 0, 6, (byte) 0xFF);
        for (int i = 0; i < 16; i++) System.arraycopy(mac6, 0, pkt, 6 + i * 6, 6);
        return pkt;
    }

    public static String jsonEsc(String s) {
        if (s == null) return "";
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            switch (c) {
                case '"': sb.append("\\\""); break;
                case '\\': sb.append("\\\\"); break;
                case '\b': sb.append("\\b"); break;
                case '\f': sb.append("\\f"); break;
                case '\n': sb.append("\\n"); break;
                case '\r': sb.append("\\r"); break;
                case '\t': sb.append("\\t"); break;
                default:
                    if (c < 32) sb.append(String.format(Locale.US, "\\u%04x", (int) c));
                    else sb.append(c);
            }
        }
        return sb.toString();
    }

    // ---------------- Stateful client (single worker thread usage) ----------------

    public String host = "";
    public int port = DEFAULT_PORT;
    public String mode = "auto"; // auto | plaintext | encrypted
    public boolean encrypted = false;
    public String functionCode = "";
    public String tvType = "";
    public String softwareVersion = "";
    public final Map<String, String> tvInfoSafe = new LinkedHashMap<String, String>();

    private Socket sock;
    private InputStream in;
    private OutputStream out;
    private final List<Byte> buf = new ArrayList<Byte>();
    private final String clientName = "T-Cast-Android";
    private String clientId = "tcastandroid000001";

    public synchronized boolean isConnected() {
        return sock != null && sock.isConnected() && !sock.isClosed();
    }

    private void openSocket() throws Exception {
        close();
        sock = new Socket();
        sock.connect(new InetSocketAddress(host, port), 5000);
        sock.setTcpNoDelay(true);
        sock.setSoTimeout(400);
        in = sock.getInputStream();
        out = sock.getOutputStream();
        buf.clear();
    }

    public synchronized void close() {
        try { if (sock != null) sock.close(); } catch (Exception ignored) { }
        sock = null;
        in = null;
        out = null;
        buf.clear();
        encrypted = false;
    }

    public void sendText(String text) throws Exception {
        byte[] raw = text.getBytes(StandardCharsets.UTF_8);
        byte[] body = encrypted ? aesEncrypt(raw) : raw;
        byte[] fr = frame(body);
        out.write(fr);
        out.flush();
    }

    private String decodeFrame(byte[] rf) {
        try {
            String s = new String(rf, StandardCharsets.UTF_8);
            if (isProtocolText(s)) {
                applyIdentityState(Collections.singletonList(s), "auto".equals(mode));
                return s;
            }
        } catch (Exception ignored) { }
        if (rf.length > 0 && rf.length % 16 == 0) {
            try {
                String plain = new String(aesDecrypt(rf), StandardCharsets.UTF_8);
                if (isProtocolText(plain)) {
                    encrypted = true;
                    applyIdentityState(Collections.singletonList(plain), "auto".equals(mode));
                    return plain;
                }
            } catch (Exception ignored) { }
        }
        if (!encrypted) return new String(rf, StandardCharsets.UTF_8);
        return null;
    }

    private void parseIdentity(String text) {
        String[] parts = text.trim().split(">>", -1);
        if (parts.length == 0 || !"159".equals(parts[0])) return;
        int[][] map = { {1,0},{2,0},{3,0},{4,0},{5,0},{7,0},{8,1},{9,0},{10,2},{11,0},{13,0},{14,0} };
        String[] keys = { "client_type", "app_version", "software_version", "device_num", "mac", "bluetooth_mac", "tv_type", "tv_store", "function_code", "tv_language", "client_code", "country_code" };
        for (int i = 0; i < map.length; i++) {
            int idx = map[i][0];
            if (parts.length > idx && parts[idx].length() > 0) {
                tvInfoSafe.put(keys[i], parts[idx]);
            }
        }
        if (parts.length > 10) functionCode = parts[10];
        if (parts.length > 8) tvType = parts[8];
        if (parts.length > 3) softwareVersion = parts[3];
        // Never read/store parts[12] (SN) into public map
    }

    private void applyIdentityState(List<String> msgs, boolean allowSwitch) {
        for (String m : msgs) {
            String[] parts = m.trim().split(">>", -1);
            if (parts.length == 0 || !"159".equals(parts[0])) continue;
            parseIdentity(m);
            if (allowSwitch && parts.length > 6) {
                String tok = parts[6].trim();
                if (tok.length() == 0) encrypted = false;
                else {
                    try {
                        encrypted = Integer.parseInt(tok) == 1;
                    } catch (NumberFormatException ignored) { }
                }
            }
        }
    }

    /** Read available messages within waitSec; stop early when predicate is satisfied. */
    public interface StopPredicate { boolean shouldStop(List<String> msgs); }

    public synchronized List<String> readAvailable(double waitSec, StopPredicate stopWhen) {
        List<String> collected = new ArrayList<String>();
        long deadline = System.currentTimeMillis() + (long) (waitSec * 1000);
        long lastBeat = System.currentTimeMillis();
        byte[] tmp = new byte[16384];
        while (System.currentTimeMillis() < deadline) {
            if (!isConnected()) break;
            long remain = Math.max(1, Math.min(200, deadline - System.currentTimeMillis()));
            try {
                sock.setSoTimeout((int) remain);
                int n = in.read(tmp);
                if (n < 0) break;
                if (n > 0) {
                    for (int i = 0; i < n; i++) buf.add(tmp[i]);
                    List<byte[]> frames;
                    try {
                        frames = extractRawFrames(buf);
                    } catch (TCastException e) {
                        buf.clear();
                        break;
                    }
                    for (byte[] f : frames) {
                        String s = decodeFrame(f);
                        if (s != null) collected.add(s);
                    }
                }
            } catch (SocketTimeoutException ste) {
                // timeout slice elapsed, continue checking predicate/deadline
            } catch (IOException ioe) {
                break;
            }
            if (stopWhen != null && stopWhen.shouldStop(collected)) {
                // drain tiny tail briefly like official predicate loop? stop immediately
                break;
            }
            // Keepalive during long waits (not during initial handshake wait < 1.5s)
            if (waitSec > 3.0 && System.currentTimeMillis() - lastBeat > 2000 && encrypted) {
                try { sendText("150>>"); } catch (Exception ignored) { }
                lastBeat = System.currentTimeMillis();
            }
        }
        return collected;
    }

    public synchronized void connect(String h, int p, String m, String androidId) throws Exception {
        close();
        host = h;
        port = p;
        mode = m;
        encrypted = false;
        tvInfoSafe.clear();
        functionCode = "";
        if (androidId != null && androidId.length() >= 8) clientId = androidId;

        openSocket();
        if ("plaintext".equals(mode)) {
            sendText("159>>1>>0");
            readAvailable(0.8, new StopPredicate() {
                public boolean shouldStop(List<String> ms) { return anyStartsWith(ms, "159"); }
            });
            return;
        }
        if ("encrypted".equals(mode)) {
            sendText("159>>" + clientName + ">>1>>" + clientId + ">>1>>1");
            List<String> msgs = readAvailable(1.0, new StopPredicate() {
                public boolean shouldStop(List<String> ms) { return anyStartsWith(ms, "159"); }
            });
            if (msgs.isEmpty()) {
                sendText("159>>1>>0");
                readAvailable(0.6, null);
            }
            applyIdentityState(msgs, false);
            encrypted = true;
            return;
        }
        // auto: legacy plaintext first
        sendText("159>>1>>0");
        List<String> msgs = readAvailable(0.9, new StopPredicate() {
            public boolean shouldStop(List<String> ms) { return anyStartsWith(ms, "159"); }
        });
        applyIdentityState(msgs, true);
        if (encrypted || !msgs.isEmpty()) return;

        // reconnect & official 6-field identity hello (always plaintext)
        openSocket();
        sendText("159>>" + clientName + ">>1>>" + clientId + ">>1>>1");
        msgs = readAvailable(1.0, new StopPredicate() {
            public boolean shouldStop(List<String> ms) { return anyStartsWith(ms, "159"); }
        });
        applyIdentityState(msgs, true);
    }

    private static boolean anyStartsWith(List<String> ms, final String prefix) {
        for (String s : ms) if (s.startsWith(prefix)) return true;
        return false;
    }

    public synchronized void heartbeat() throws Exception {
        sendText("150>>");
    }

    public synchronized String ping() throws Exception {
        readAvailable(0.2, null);
        sendText("150>>");
        List<String> msgs = readAvailable(2.0, new StopPredicate() {
            public boolean shouldStop(List<String> ms) {
                for (String m : ms) if (isProtocolText(m)) return true;
                return false;
            }
        });
        for (String m : msgs) if (m.contains("YES")) return m;
        if (!msgs.isEmpty()) return msgs.get(0);
        sendText("234>>");
        List<String> m2 = readAvailable(1.5, new StopPredicate() {
            public boolean shouldStop(List<String> ms) {
                for (String m : ms) if (isProtocolText(m)) return true;
                return false;
            }
        });
        if (!m2.isEmpty()) return m2.get(0);
        throw new TCastException("心跳无回复");
    }

    public int resolveKeyCode(String key) throws TCastException {
        String k = (key == null ? "" : key.trim().toLowerCase(Locale.US));
        Integer code = KEYCODES.get(k);
        if (code == null) {
            try {
                code = Integer.parseInt(k);
            } catch (NumberFormatException e) {
                throw new TCastException("未知按键 " + key);
            }
        }
        if (code < 0) throw new TCastException("按键码不能为负");
        int c = code;
        if ("home".equals(k) && functionCode != null && functionCode.length() > 15 && functionCode.charAt(15) == '1') c = 45;
        return c;
    }

    public synchronized void sendKeyFast(String key) throws Exception {
        int code = resolveKeyCode(key);
        sendText("149>>" + code);
    }

    public synchronized List<String> sendKey(String key) throws Exception {
        sendKeyFast(key);
        return readAvailable(0.3, null);
    }

    public synchronized List<String> listAppsRaw() throws Exception {
        readAvailable(0.2, null);
        sendText("223>>GET");
        return readAvailable(4.0, new StopPredicate() {
            public boolean shouldStop(List<String> ms) {
                int n = 0;
                for (String s : ms) n += s.length();
                return n > 40;
            }
        });
    }

    public static List<String> extractPackages(List<String> rawMsgs) {
        StringBuilder sb = new StringBuilder();
        for (String s : rawMsgs) sb.append('\n').append(s);
        String raw = sb.toString();
        java.util.regex.Pattern p = java.util.regex.Pattern.compile("[a-zA-Z][a-zA-Z0-9_]*(?:\\.[a-zA-Z][a-zA-Z0-9_]*)+");
        java.util.regex.Matcher m = p.matcher(raw);
        List<String> pkgs = new ArrayList<String>();
        while (m.find()) {
            String pkg = m.group();
            if (pkg.startsWith("android.intent") || pkg.startsWith("android.category") || pkg.contains("MagiConnect")) continue;
            if (!pkgs.contains(pkg)) pkgs.add(pkg);
        }
        Collections.sort(pkgs);
        return pkgs;
    }

    public synchronized List<String> launch(String pkg) throws Exception {
        String json = "{\"action\":\"android.intent.action.MAIN\",\"component\":{\"pkg\":\"" + jsonEsc(pkg)
                + "\"},\"category\":\"android.intent.category.LEANBACK_LAUNCHER\"}";
        readAvailable(0.2, null);
        sendText("263>>1>>" + json);
        return readAvailable(2.0, new StopPredicate() {
            public boolean shouldStop(List<String> ms) { return anyStartsWith(ms, "263>>"); }
        });
    }

    public synchronized void sendInstallRequest(String url, String pkg, String label, String versionCode, String sizeMb) throws Exception {
        if (!url.startsWith("http://") && !url.startsWith("https://")) throw new TCastException("安装链接必须以 http:// 或 https:// 开头");
        String pathMd5 = md5Hex(url);
        String[] fields = { "223", "INSTALL", pkg, label, url, "2", versionCode, sizeMb, "", "", "", pathMd5 };
        StringBuilder joined = new StringBuilder();
        for (int i = 0; i < fields.length; i++) {
            if (i > 0) joined.append(">>");
            joined.append(fields[i]);
        }
        readAvailable(0.2, null);
        sendText(joined.toString());
    }

    // ---------------- UDP discovery & WOL ----------------

    public static List<InetAddress> getBroadcastAddrs() {
        List<InetAddress> list = new ArrayList<InetAddress>();
        try { list.add(InetAddress.getByName("255.255.255.255")); } catch (Exception ignored) { }
        try {
            for (NetworkInterface ni : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                if (!ni.isUp() || ni.isLoopback()) continue;
                for (InterfaceAddress ia : ni.getInterfaceAddresses()) {
                    InetAddress addr = ia.getAddress();
                    if (addr instanceof Inet4Address) {
                        InetAddress bc = ia.getBroadcast();
                        if (bc != null && !list.contains(bc)) list.add(bc);
                    }
                }
            }
        } catch (Exception ignored) { }
        return list;
    }

    public static List<DiscoveredDevice> discover(String deviceName, double timeoutSec, DiscoveryCallback cb, MulticastLockHolder lockHolder) {
        final Map<String, DiscoveredDevice> found = new LinkedHashMap<String, DiscoveredDevice>();
        String safe = (deviceName == null || deviceName.length() == 0 ? "T-Cast" : deviceName).replace(":", " ").replace("&#058", " ");
        String cid = Long.toHexString(System.currentTimeMillis());
        DatagramSocket ds = null;
        try {
            for (int p = 6537; p <= 6557; p++) {
                try {
                    ds = new DatagramSocket(null);
                    ds.setReuseAddress(true);
                    ds.bind(new InetSocketAddress(p));
                    break;
                } catch (Exception e) {
                    try { if (ds != null) ds.close(); } catch (Exception ignored) { }
                    ds = null;
                }
            }
            if (ds == null) {
                ds = new DatagramSocket();
            }
            ds.setBroadcast(true);
            ds.setSoTimeout(300);

            String base = "1:" + System.currentTimeMillis() + ":" + safe + ":PHONE:1:" + safe + ":" + cid + ":0:0\u0000";
            byte[] pkt = base.getBytes(StandardCharsets.UTF_8);
            for (InetAddress ba : getBroadcastAddrs()) {
                try { ds.send(new DatagramPacket(pkt, pkt.length, new InetSocketAddress(ba, 6537))); } catch (Exception ignored) { }
            }

            long deadline = System.currentTimeMillis() + (long) (timeoutSec * 1000);
            byte[] buf = new byte[8192];
            while (System.currentTimeMillis() < deadline) {
                DatagramPacket dp = new DatagramPacket(buf, buf.length);
                try {
                    ds.receive(dp);
                    String txt = new String(dp.getData(), dp.getOffset(), dp.getLength(), StandardCharsets.UTF_8);
                    DiscoveredDevice d = parseDiscoveryReply(txt);
                    if (d == null) continue;
                    d.ip = dp.getAddress().getHostAddress();
                    if (d.kind == 1) {
                        try {
                            String ack = "1:" + System.currentTimeMillis() + ":" + safe + ":PHONE:3:" + safe + ":" + cid + ":0:0\u0000";
                            byte[] ab = ack.getBytes(StandardCharsets.UTF_8);
                            ds.send(new DatagramPacket(ab, ab.length, new InetSocketAddress(dp.getAddress(), dp.getPort())));
                        } catch (Exception ignored) { }
                    }
                    if (d.kind == 1 || d.kind == 3 || d.kind == 4) {
                        if (!found.containsKey(d.ip)) {
                            found.put(d.ip, d);
                            if (cb != null) cb.onFound(d);
                        }
                    }
                } catch (SocketTimeoutException ignored) {
                } catch (Exception ignored) { }
            }
        } catch (Exception ignored) {
        } finally {
            if (ds != null) try { ds.close(); } catch (Exception ignored) { }
            if (lockHolder != null) lockHolder.release();
        }
        return new ArrayList<DiscoveredDevice>(found.values());
    }

    public interface DiscoveryCallback { void onFound(DiscoveredDevice d); }

    /** Optional wrapper so TCastProtocol stays pure Java (Android passes a releasable Runnable). */
    public static class MulticastLockHolder {
        private final Object lockObj;
        private final java.lang.reflect.Method releaseMethod;
        public MulticastLockHolder(Object lockObj, java.lang.reflect.Method releaseMethod) {
            this.lockObj = lockObj;
            this.releaseMethod = releaseMethod;
        }
        public void release() {
            try { if (lockObj != null && releaseMethod != null) releaseMethod.invoke(lockObj); } catch (Exception ignored) { }
        }
    }

    public static void sendWol(String mac, InetAddress broadcastAddr) throws Exception {
        byte[] m = parseMac(mac);
        byte[] pkt = buildMagicPacket(m);
        DatagramSocket ds = new DatagramSocket();
        try {
            ds.setBroadcast(true);
            for (int i = 0; i < 5; i++) {
                ds.send(new DatagramPacket(pkt, pkt.length, new InetSocketAddress(broadcastAddr, 7778)));
                if (i == 0) {
                    try { ds.send(new DatagramPacket(pkt, pkt.length, new InetSocketAddress(broadcastAddr, 9))); } catch (Exception ignored) { }
                }
                Thread.sleep(1000);
            }
        } finally {
            try { ds.close(); } catch (Exception ignored) { }
        }
    }
}
