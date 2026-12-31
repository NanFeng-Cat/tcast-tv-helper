package com.yufenglab.tcast;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

public class ProtocolSelfTestMain {
    private static int pass = 0, fail = 0;

    private static void check(boolean ok, String name) {
        if (ok) { pass++; System.out.println("PASS " + name); }
        else { fail++; System.out.println("FAIL " + name); }
    }

    private static byte[] hex(String s) {
        byte[] b = new byte[s.length() / 2];
        for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(s.substring(i * 2, i * 2 + 2), 16);
        return b;
    }

    public static void main(String[] args) throws Exception {
        for (String[] c : GoldenVectors.AesCases) {
            byte[] plain = hex(c[0]);
            byte[] expected = hex(c[1]);
            byte[] got = TCastProtocol.aesEncrypt(plain);
            check(Arrays.equals(got, expected), "AES encrypt len=" + plain.length);
            byte[] dec = TCastProtocol.aesDecrypt(expected);
            check(Arrays.equals(dec, plain), "AES decrypt len=" + plain.length);
        }

        for (String[] c : GoldenVectors.StatusCases) {
            String got = TCastProtocol.parseInstallStatus(c[0], c[1]);
            String expected = "NULL".equals(c[2]) ? null : c[2];
            check((got == null && expected == null) || (got != null && got.equals(expected)), "InstallStatus '" + c[0] + "' => '" + got + "'");
        }

        for (String[] c : GoldenVectors.DiscCases) {
            TCastProtocol.DiscoveredDevice info = TCastProtocol.parseDiscoveryReply(c[0]);
            if ("NULL".equals(c[1])) {
                check(info == null, "Discovery non-TV rejected");
            } else {
                boolean ok = info != null && info.name.equals(c[1]) && info.mac.equals(c[2])
                        && info.functionCode.equals(c[3]) && String.valueOf(info.kind).equals(c[4]);
                check(ok, "Discovery fields match Python for " + (info != null ? info.name : "null"));
            }
        }

        byte[] f1 = TCastProtocol.frame("150>>".getBytes(StandardCharsets.UTF_8));
        byte[] f2 = TCastProtocol.frame(new byte[] {1, 2, 3, 4});
        List<Byte> lbuf = new ArrayList<Byte>();
        for (byte b : f1) lbuf.add(b);
        for (byte b : f2) lbuf.add(b);
        lbuf.add((byte) 0);
        lbuf.add((byte) 0);
        List<byte[]> frames = TCastProtocol.extractRawFrames(lbuf);
        check(frames.size() == 2 && lbuf.size() == 2, "extractRawFrames keeps partial remainder");

        boolean threw = false;
        try {
            List<Byte> bad = new ArrayList<Byte>(Arrays.asList((byte) 0xFF, (byte) 0xFF, (byte) 0xFF, (byte) 0xFF));
            TCastProtocol.extractRawFrames(bad);
        } catch (TCastProtocol.TCastException e) {
            threw = true;
        }
        check(threw, "Invalid frame length throws");

        check(Arrays.equals(TCastProtocol.parseMac("AA-BB-CC:DD EE FF"), new byte[] {(byte)0xAA,(byte)0xBB,(byte)0xCC,(byte)0xDD,(byte)0xEE,(byte)0xFF}), "parseMac mixed separators");
        check(TCastProtocol.buildMagicPacket(TCastProtocol.parseMac("001122334455")).length == 102, "WOL magic packet 102 bytes");

        TCastProtocol client = new TCastProtocol();
        client.functionCode = "0000000000000001";
        check(client.resolveKeyCode("home") == 45, "home resolves to 45 on functionCode[15]==1");
        client.functionCode = "0000000000000000";
        check(client.resolveKeyCode("home") == 19, "home resolves to 19 otherwise");

        System.out.println("SUMMARY pass=" + pass + " fail=" + fail);
        if (fail > 0) System.exit(1);
    }
}
