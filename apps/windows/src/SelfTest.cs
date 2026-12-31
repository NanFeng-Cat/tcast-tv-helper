using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace TCastGui
{
    public static class SelfTest
    {
        public static int Run(out string report)
        {
            StringBuilder sb = new StringBuilder();
            int pass = 0, fail = 0;

            Action<bool, string> check = (ok, name) =>
            {
                if (ok) { pass++; sb.AppendLine("PASS " + name); }
                else { fail++; sb.AppendLine("FAIL " + name); }
            };

            // 1. AES vectors from Python CNG
            foreach (var c in GoldenVectors.AesCases)
            {
                byte[] plain = HexToBytes(c[0]);
                byte[] expected = HexToBytes(c[1]);
                byte[] got = TCastClient.AesEncrypt(plain);
                check(got.SequenceEqual(expected), "AES encrypt len=" + plain.Length);
                byte[] dec = TCastClient.AesDecrypt(expected);
                check(dec.SequenceEqual(plain), "AES decrypt len=" + plain.Length);
            }

            // 2. Install status parser vectors
            foreach (var c in GoldenVectors.StatusCases)
            {
                string got = TCastClient.ParseInstallStatus(c[0], c[1]);
                string expected = c[2] == "NULL" ? null : c[2];
                check(got == expected, "InstallStatus '" + c[0] + "' => '" + (got ?? "NULL") + "'");
            }

            // 3. Discovery parser vectors (raw datagram + Python expected fields)
            foreach (var c in GoldenVectors.DiscCases)
            {
                var info = TCastClient.ParseDiscoveryReply(c[0]);
                if (c[1] == "NULL")
                    check(info == null, "Discovery non-TV rejected");
                else
                    check(info != null && info.Name == c[1] && info.Mac == c[2] && info.FunctionCode == c[3] && info.Kind.ToString() == c[4],
                        "Discovery parsed fields match Python for name=" + (info != null ? info.Name : "null"));
            }

            // 4. Framing roundtrip + partial buffer retention + invalid length guard
            byte[] p1 = TCastClient.Frame(Encoding.UTF8.GetBytes("150>>"));
            byte[] p2 = TCastClient.Frame(new byte[] { 1, 2, 3, 4 });
            byte[] combined = p1.Concat(p2).Concat(new byte[] { 0, 0 }).ToArray();
            var lbuf = new List<byte>(combined);
            var frames = TCastClient.ExtractRawFrames(lbuf);
            check(frames.Count == 2 && lbuf.Count == 2, "ExtractRawFrames keeps partial remainder");

            bool threw = false;
            try
            {
                var bad = new List<byte>(new byte[] { 0xFF, 0xFF, 0xFF, 0xFF });
                TCastClient.ExtractRawFrames(bad);
            }
            catch (TCastException) { threw = true; }
            check(threw, "Invalid frame length throws");

            // 5. MAC parse & magic packet size via ParseMac
            check(TCastClient.ParseMac("AA-BB-CC:DD EE FF").SequenceEqual(new byte[] { 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF }), "ParseMac mixed separators");
            check(TCastClient.IsProtocolText("150>>YES") && TCastClient.IsProtocolText("{\"a\":1}") && !TCastClient.IsProtocolText("bad-text"), "IsProtocolText rules");

            report = sb.ToString();
            File.WriteAllText("selftest_result.txt", report, Encoding.UTF8);
            return fail == 0 ? 0 : 1;
        }

        private static byte[] HexToBytes(string hex)
        {
            byte[] b = new byte[hex.Length / 2];
            for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(hex.Substring(i * 2, 2), 16);
            return b;
        }
    }
}
