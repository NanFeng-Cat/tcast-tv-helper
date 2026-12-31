package com.yufenglab.tcast;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.Enumeration;

/**
 * Minimal local HTTP server to serve a local APK file to the TV over LAN (supports Range / 206).
 * Uses raw ServerSocket on an ephemeral port (no privileged ports, no extra permissions).
 */
public class LocalApkServer {
    private ServerSocket serverSocket;
    private Thread thread;
    private volatile boolean running;
    private final File apkFile;
    private final String downloadName;
    public volatile long bytesServed = 0;

    public LocalApkServer(File apkFile, String downloadName) {
        this.apkFile = apkFile;
        this.downloadName = downloadName;
    }

    public String start() throws IOException {
        if (running) stop();
        running = true;
        serverSocket = new ServerSocket();
        serverSocket.setReuseAddress(true);
        serverSocket.bind(new InetSocketAddress("0.0.0.0", 0));
        final int port = serverSocket.getLocalPort();
        thread = new Thread(new Runnable() {
            @Override
            public void run() {
                acceptLoop();
            }
        }, "LocalApkServer");
        thread.setDaemon(true);
        thread.start();

        String ip = findLocalIpv4();
        return "http://" + ip + ":" + port + "/" + java.net.URLEncoder.encode(downloadName, "UTF-8");
    }

    public void stop() {
        running = false;
        try { if (serverSocket != null) serverSocket.close(); } catch (IOException ignored) { }
        serverSocket = null;
    }

    private void acceptLoop() {
        while (running) {
            try {
                final Socket s = serverSocket.accept();
                s.setSoTimeout(20000);
                Thread t = new Thread(new Runnable() {
                    @Override
                    public void run() {
                        handleClient(s);
                    }
                });
                t.setDaemon(true);
                t.start();
            } catch (IOException e) {
                if (!running) break;
            }
        }
    }

    private void handleClient(Socket s) {
        try {
            BufferedReader br = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.ISO_8859_1));
            String line = br.readLine();
            if (line == null) { s.close(); return; }
            String[] parts = line.split(" ");
            if (parts.length < 2 || !parts[0].equalsIgnoreCase("GET")) {
                writeSimple(s, 405, "Method Not Allowed");
                return;
            }
            String rangeHeader = null;
            String l;
            while ((l = br.readLine()) != null && l.length() > 0) {
                if (l.toLowerCase(java.util.Locale.US).startsWith("range:")) {
                    rangeHeader = l.substring(6).trim();
                }
            }

            long fileLen = apkFile.length();
            long start = 0, end = fileLen - 1;
            boolean partial = false;

            if (rangeHeader != null && rangeHeader.startsWith("bytes=")) {
                try {
                    String spec = rangeHeader.substring(6).split(",")[0].trim();
                    int dash = spec.indexOf('-');
                    if (dash > 0) {
                        String a = spec.substring(0, dash).trim();
                        String b = spec.substring(dash + 1).trim();
                        if (a.length() > 0) {
                            start = Long.parseLong(a);
                            if (b.length() > 0) end = Long.parseLong(b);
                        } else if (b.length() > 0) {
                            long suffix = Long.parseLong(b);
                            start = Math.max(0, fileLen - suffix);
                        }
                        if (start < 0 || start >= fileLen) {
                            writeSimple(s, 416, "Requested Range Not Satisfiable");
                            return;
                        }
                        if (end > fileLen - 1) end = fileLen - 1;
                        partial = true;
                    }
                } catch (Exception ignored) { }
            }

            long count = end - start + 1;
            OutputStream os = s.getOutputStream();
            StringBuilder hdr = new StringBuilder();
            hdr.append("HTTP/1.1 ").append(partial ? "206 Partial Content" : "200 OK").append("\r\n");
            hdr.append("Content-Type: application/vnd.android.package-archive\r\n");
            hdr.append("Accept-Ranges: bytes\r\n");
            hdr.append("Content-Length: ").append(count).append("\r\n");
            if (partial) hdr.append("Content-Range: bytes ").append(start).append("-").append(end).append("/").append(fileLen).append("\r\n");
            hdr.append("Connection: close\r\n\r\n");
            os.write(hdr.toString().getBytes(StandardCharsets.ISO_8859_1));

            FileInputStream fis = new FileInputStream(apkFile);
            try {
                long skipped = 0;
                while (skipped < start) {
                    long n = fis.skip(start - skipped);
                    if (n <= 0) {
                        if (fis.read() == -1) break;
                        n = 1;
                    }
                    skipped += n;
                }
                byte[] buf = new byte[65536];
                long left = count;
                while (left > 0) {
                    int toRead = (int) Math.min(buf.length, left);
                    int r = fis.read(buf, 0, toRead);
                    if (r < 0) break;
                    os.write(buf, 0, r);
                    left -= r;
                    bytesServed += r;
                }
                os.flush();
            } finally {
                fis.close();
            }
        } catch (Exception ignored) {
        } finally {
            try { s.close(); } catch (IOException ignored) { }
        }
    }

    private static void writeSimple(Socket s, int code, String msg) throws IOException {
        byte[] body = msg.getBytes(StandardCharsets.UTF_8);
        OutputStream os = s.getOutputStream();
        String h = "HTTP/1.1 " + code + " " + msg + "\r\nContent-Length: " + body.length + "\r\nConnection: close\r\n\r\n";
        os.write(h.getBytes(StandardCharsets.ISO_8859_1));
        os.write(body);
        os.flush();
        s.close();
    }

    public static String findLocalIpv4() {
        try {
            for (Enumeration<NetworkInterface> en = NetworkInterface.getNetworkInterfaces(); en.hasMoreElements();) {
                NetworkInterface ni = en.nextElement();
                if (!ni.isUp() || ni.isLoopback()) continue;
                for (Enumeration<InetAddress> ia = ni.getInetAddresses(); ia.hasMoreElements();) {
                    InetAddress a = ia.nextElement();
                    if (a instanceof Inet4Address && !a.isLoopbackAddress()) {
                        String ip = a.getHostAddress();
                        if (ip != null && !ip.startsWith("169.254.")) return ip;
                    }
                }
            }
        } catch (Exception ignored) { }
        return "127.0.0.1";
    }
}
