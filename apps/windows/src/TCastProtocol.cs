using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace TCastGui
{
    public sealed class TCastException : Exception
    {
        public TCastException(string msg) : base(msg) { }
        public TCastException(string msg, Exception inner) : base(msg, inner) { }
    }

    public sealed class DiscoveredDevice
    {
        public string Ip = "";
        public string Name = "";
        public string Mac = "";
        public string FunctionCode = "";
        public string ProtocolVersion = "";
        public int Kind;
        public override string ToString()
        {
            return string.IsNullOrEmpty(Name) ? Ip : (Name + "  (" + Ip + ")");
        }
    }

    public sealed class TCastClient : IDisposable
    {
        public const int DefaultPort = 6553;
        public const int MaxFrame = 16 * 1024 * 1024;
        public const int DiscoveryPort = 6537;
        public const int WolOfficialPort = 7778;

        public static readonly byte[] TclAesKey = Encoding.ASCII.GetBytes("tnscreentnscreen");
        public static readonly byte[] TclAesIv = new byte[] { 0x12, 0x34, 0x56, 0x78, 0x90, 0xab, 0xcd, 0xef, 0x12, 0x34, 0x56, 0x78, 0x90, 0xab, 0xcd, 0xef };

        public static readonly Dictionary<string, int> KeyCodes = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase)
        {
            {"up",11}, {"down",12}, {"left",13}, {"right",14},
            {"ok",15}, {"center",15}, {"back",16}, {"menu",18},
            {"home",19}, {"power",20},
            {"volup",21}, {"volume_up",21}, {"vol_up",21},
            {"voldown",22}, {"volume_down",22}, {"vol_down",22},
            {"mute",23}, {"chup",27}, {"channel_up",27}, {"chdown",28}, {"channel_down",28},
            {"enter",68}
        };

        private static readonly Dictionary<string, string> StateLabels = new Dictionary<string, string>
        {
            {"1","downloading"}, {"2","failed"}, {"3","installing"}, {"4","refused"}, {"5","installed"}
        };

        private readonly object sync = new object();
        private TcpClient client;
        private NetworkStream stream;
        private List<byte> buf = new List<byte>();

        public string Host { get; private set; }
        public int Port { get; private set; }
        public string Mode { get; private set; } // "auto", "plaintext", "encrypted"
        public string ClientName { get; private set; }
        public string ClientId { get; private set; }
        public bool Encrypted { get; private set; }
        public string FunctionCode { get; private set; }
        public Dictionary<string, string> TvInfo { get; private set; }
        public bool IsConnected { get { lock (sync) { return client != null && stream != null; } } }

        public TCastClient(string host, int port = DefaultPort, string mode = "auto", string clientName = "T-Cast")
        {
            if (mode != "auto" && mode != "plaintext" && mode != "encrypted")
                throw new ArgumentException("mode must be auto, plaintext or encrypted");
            Host = host;
            Port = port;
            Mode = mode;
            string clean = Regex.Replace(clientName ?? "", @"[\x00-\x1f>]", "");
            ClientName = string.IsNullOrEmpty(clean) ? "T-Cast" : clean;
            ClientId = Guid.NewGuid().ToString("N").Substring(0, 16);
            TvInfo = new Dictionary<string, string>();
            FunctionCode = "";
        }

        // ---------------- Crypto ----------------
        public static byte[] AesEncrypt(byte[] data)
        {
            using (var aes = new AesManaged())
            {
                aes.Mode = CipherMode.CBC;
                aes.Padding = PaddingMode.PKCS7;
                aes.KeySize = 128;
                aes.Key = TclAesKey;
                aes.IV = TclAesIv;
                using (var enc = aes.CreateEncryptor())
                    return enc.TransformFinalBlock(data, 0, data.Length);
            }
        }

        public static byte[] AesDecrypt(byte[] data)
        {
            if (data == null || data.Length == 0 || data.Length % 16 != 0)
                throw new TCastException("Invalid AES block length");
            using (var aes = new AesManaged())
            {
                aes.Mode = CipherMode.CBC;
                aes.Padding = PaddingMode.PKCS7;
                aes.KeySize = 128;
                aes.Key = TclAesKey;
                aes.IV = TclAesIv;
                using (var dec = aes.CreateDecryptor())
                    return dec.TransformFinalBlock(data, 0, data.Length);
            }
        }

        // ---------------- Framing ----------------
        public static byte[] Frame(byte[] payload)
        {
            int n = payload.Length;
            byte[] res = new byte[4 + n];
            res[0] = (byte)((n >> 24) & 0xFF);
            res[1] = (byte)((n >> 16) & 0xFF);
            res[2] = (byte)((n >> 8) & 0xFF);
            res[3] = (byte)(n & 0xFF);
            Buffer.BlockCopy(payload, 0, res, 4, n);
            return res;
        }

        public static List<byte[]> ExtractRawFrames(List<byte> buffer)
        {
            var output = new List<byte[]>();
            int offset = 0;
            while (buffer.Count - offset >= 4)
            {
                uint n = ((uint)buffer[offset] << 24) | ((uint)buffer[offset + 1] << 16) | ((uint)buffer[offset + 2] << 8) | buffer[offset + 3];
                if (n == 0 || n > MaxFrame)
                    throw new TCastException("Invalid frame length: " + n);
                if (buffer.Count - offset < 4 + n)
                    break;
                byte[] payload = new byte[n];
                buffer.CopyTo(offset + 4, payload, 0, (int)n);
                output.Add(payload);
                offset += 4 + (int)n;
            }
            if (offset > 0)
                buffer.RemoveRange(0, offset);
            return output;
        }

        public static bool IsProtocolText(string text)
        {
            if (string.IsNullOrEmpty(text)) return false;
            foreach (char ch in text)
            {
                int c = (int)ch;
                if (!(c == 9 || c == 10 || c == 13 || (c >= 32 && c != 127))) return false;
            }
            string t = text.Trim();
            if (t.Length == 0) return false;
            if (t.StartsWith("{")) return true;
            int idx = t.IndexOf(">>", StringComparison.Ordinal);
            string head = (idx >= 0 ? t.Substring(0, idx) : t).Trim();
            if (head.Length == 0) return false;
            int iv;
            return int.TryParse(head, NumberStyles.Integer, CultureInfo.InvariantCulture, out iv);
        }

        public static string ParseInstallStatus(string msg, string pkg)
        {
            if (msg == null) return null;
            string[] parts = msg.Split(new string[] { ">>" }, StringSplitOptions.None);
            if (parts.Length < 3 || parts[0] != "223") return null;
            string p3 = parts.Length > 3 ? parts[3] : null;
            if (!(pkg == parts[2] || (p3 != null && pkg == p3))) return null;
            if (parts[1] != "INSTALL" && parts[1] != "PROGRESS") return null;
            for (int i = 4; i < parts.Length; i++)
            {
                string tok = parts[i].Trim();
                string low = tok.ToLowerInvariant();
                if (tok == "1" || tok == "2" || tok == "3" || tok == "4" || tok == "5" ||
                    low == "denied" || low == "confirm_pending" || low.Contains("confirm"))
                {
                    string nxt = (i + 1 < parts.Length) ? parts[i + 1].Trim() : "";
                    string extra = (tok == "1" && nxt.Length > 0 && IsDigitsRemovingFirstDot(nxt)) ? (":" + nxt) : "";
                    return parts[1] + "|" + tok + extra;
                }
            }
            return parts[1] + "|";
        }

        private static bool IsDigitsRemovingFirstDot(string s)
        {
            bool dotSeen = false;
            int digits = 0;
            foreach (char c in s)
            {
                if (c == '.')
                {
                    if (dotSeen) return false;
                    dotSeen = true;
                }
                else if (c >= '0' && c <= '9')
                {
                    digits++;
                }
                else
                {
                    return false;
                }
            }
            return digits > 0;
        }

        private static bool HandshakeWantsAes(IEnumerable<string> msgs)
        {
            foreach (var m in msgs)
            {
                string[] parts = m.Trim().Split(new string[] { ">>" }, StringSplitOptions.None);
                if (parts.Length > 6 && parts[0] == "159")
                {
                    string tok = parts[6].Trim();
                    if (tok == "") continue;
                    int v;
                    if (int.TryParse(tok, NumberStyles.Integer, CultureInfo.InvariantCulture, out v) && v == 1)
                        return true;
                }
            }
            return false;
        }

        public string SecureHello()
        {
            return "159>>" + ClientName + ">>1>>" + ClientId + ">>1>>1";
        }

        // ---------------- Connection lifecycle ----------------
        private void OpenSocket()
        {
            client = new TcpClient();
            client.NoDelay = true;
            try
            {
                var ar = client.BeginConnect(Host, Port, null, null);
                if (!ar.AsyncWaitHandle.WaitOne(TimeSpan.FromSeconds(5.0)))
                    throw new TCastException("Connection timed out: " + Host + ":" + Port);
                client.EndConnect(ar);
            }
            catch (TCastException)
            {
                try { client.Close(); } catch { }
                client = null;
                throw;
            }
            catch (Exception ex)
            {
                try { client.Close(); } catch { }
                client = null;
                throw new TCastException("Cannot connect to " + Host + ":" + Port + " — " + ex.Message, ex);
            }
            client.ReceiveTimeout = 200;
            client.SendTimeout = 5000;
            stream = client.GetStream();
            buf = new List<byte>();
        }

        public void Connect()
        {
            lock (sync)
            {
                Close();
                Encrypted = false;
                TvInfo = new Dictionary<string, string>();
                FunctionCode = "";
                OpenSocket();

                if (Mode == "plaintext")
                {
                    SendText("159>>1>>0");
                    ReadAvailable(0.8, delegate(List<string> ms) { return ms.Any(delegate(string m) { return m.StartsWith("159"); }); });
                    return;
                }

                if (Mode == "encrypted")
                {
                    SendText(SecureHello());
                    var msgs = ReadAvailable(1.0, delegate(List<string> ms) { return ms.Any(delegate(string m) { return m.StartsWith("159"); }); });
                    if (msgs.Count == 0)
                    {
                        SendText("159>>1>>0");
                        ReadAvailable(0.6, null);
                    }
                    ApplyIdentityState(msgs, true);
                    Encrypted = true;
                    return;
                }

                // auto
                SendText("159>>1>>0");
                var am = ReadAvailable(0.9, delegate(List<string> ms) { return ms.Any(delegate(string m) { return m.StartsWith("159"); }); });
                ApplyIdentityState(am, true);
                if (Encrypted || am.Count > 0) return;

                Close();
                Encrypted = false;
                OpenSocket();
                SendText(SecureHello());
                var sm = ReadAvailable(1.2, delegate(List<string> ms) { return ms.Any(delegate(string m) { return m.StartsWith("159"); }); });
                ApplyIdentityState(sm, true);
                if (sm.Count > 0 || Encrypted) return;

                SendText("159>>1>>0");
                ReadAvailable(0.4, null);
            }
        }

        private void ParseIdentity(string text)
        {
            string[] parts = text.Trim().Split(new string[] { ">>" }, StringSplitOptions.None);
            if (parts.Length == 0 || parts[0] != "159") return;
            TvInfo["raw"] = text;
            int[,] keys = new int[,] {
                {1,0},{2,1},{3,2},{4,3},{5,4},{7,5},{8,6},{9,7},{10,8},{11,9},{12,10},{13,11},{14,12}
            };
            string[] names = { "client_type", "app_version", "software_version", "device_num", "mac",
                "bluetooth_mac", "tv_type", "tv_store", "function_code", "tv_language", "sn_code", "client_code", "country_code" };
            for (int i = 0; i < names.Length; i++)
            {
                int idx = keys[i, 0];
                if (parts.Length > idx && parts[idx] != "")
                    TvInfo[names[i]] = parts[idx];
            }
            if (parts.Length > 10) FunctionCode = parts[10];
            if (parts.Length > 6)
            {
                string tok = parts[6].Trim();
                if (tok == "") TvInfo["encrypt_type"] = "-1";
                else
                {
                    int v;
                    if (int.TryParse(tok, NumberStyles.Integer, CultureInfo.InvariantCulture, out v))
                        TvInfo["encrypt_type"] = v.ToString();
                }
            }
        }

        private void ApplyIdentityState(IEnumerable<string> msgs, bool allowSwitch)
        {
            foreach (var m in msgs)
            {
                string[] parts = m.Trim().Split(new string[] { ">>" }, StringSplitOptions.None);
                if (parts.Length == 0 || parts[0] != "159") continue;
                ParseIdentity(m);
                if (allowSwitch && parts.Length > 6)
                {
                    string tok = parts[6].Trim();
                    if (tok == "") Encrypted = false;
                    else
                    {
                        int v;
                        if (int.TryParse(tok, NumberStyles.Integer, CultureInfo.InvariantCulture, out v))
                            Encrypted = (v == 1);
                    }
                }
            }
        }

        public void Close()
        {
            lock (sync)
            {
                if (stream != null) { try { stream.Close(); } catch { } stream = null; }
                if (client != null) { try { client.Close(); } catch { } client = null; }
                buf = new List<byte>();
            }
        }

        public void Dispose() { Close(); }

        public void SendText(string text)
        {
            lock (sync)
            {
                if (client == null || stream == null) throw new TCastException("Client is not connected");
                byte[] payload = Encoding.UTF8.GetBytes(text);
                string trimmed = text.Trim();
                int idx = trimmed.IndexOf(">>", StringComparison.Ordinal);
                string head = (idx >= 0 ? trimmed.Substring(0, idx) : trimmed).Trim();
                byte[] frame;
                if (Encrypted && head != "159") frame = Frame(AesEncrypt(payload));
                else frame = Frame(payload);
                try
                {
                    stream.Write(frame, 0, frame.Length);
                    stream.Flush();
                }
                catch (Exception ex)
                {
                    throw new TCastException("Socket write failed: " + ex.Message, ex);
                }
            }
        }

        public void Heartbeat() { SendText("150>>"); }

        private string DecodeFrame(byte[] rf)
        {
            try
            {
                string s = new UTF8Encoding(false, true).GetString(rf);
                if (IsProtocolText(s))
                {
                    ApplyIdentityState(new string[] { s }, Mode == "auto");
                    return s;
                }
            }
            catch { }

            if (rf.Length > 0 && rf.Length % 16 == 0)
            {
                try
                {
                    string plain = Encoding.UTF8.GetString(AesDecrypt(rf));
                    if (IsProtocolText(plain))
                    {
                        Encrypted = true;
                        ApplyIdentityState(new string[] { plain }, true);
                        return plain;
                    }
                }
                catch { }
            }

            if (!Encrypted) return Encoding.UTF8.GetString(rf);
            return null;
        }

        public List<string> ReadAvailable(double waitSec, Func<List<string>, bool> predicate)
        {
            lock (sync)
            {
                if (client == null || stream == null) throw new TCastException("Client is not connected");
                DateTime deadline = DateTime.UtcNow.AddSeconds(waitSec);
                DateTime lastBeat = DateTime.UtcNow;
                List<string> collected = new List<string>();
                byte[] tmp = new byte[65536];

                while (DateTime.UtcNow < deadline)
                {
                    try
                    {
                        if (stream.DataAvailable || client.Available > 0)
                        {
                            int n = stream.Read(tmp, 0, tmp.Length);
                            if (n == 0) break;
                            for (int i = 0; i < n; i++) buf.Add(tmp[i]);
                        }
                        else
                        {
                            Thread.Sleep(40);
                        }
                    }
                    catch (IOException)
                    {
                        Thread.Sleep(20);
                    }

                    var rawFrames = ExtractRawFrames(buf);
                    if (rawFrames.Count > 0)
                    {
                        List<string> msgs = new List<string>();
                        foreach (var rf in rawFrames)
                        {
                            string d = DecodeFrame(rf);
                            if (d != null) msgs.Add(d);
                        }
                        if (msgs.Count > 0)
                        {
                            collected.AddRange(msgs);
                            if (predicate != null && predicate(collected)) return collected;
                        }
                    }

                    if ((DateTime.UtcNow - lastBeat).TotalSeconds >= 3.0)
                    {
                        try { Heartbeat(); } catch { }
                        lastBeat = DateTime.UtcNow;
                    }
                }
                return collected;
            }
        }

        public string Ping()
        {
            lock (sync)
            {
                ReadAvailable(0.2, null);
                SendText("150>>");
                var msgs = ReadAvailable(2.0, delegate(List<string> ms) { return ms.Any(IsProtocolText); });
                foreach (var m in msgs) if (m.Contains("YES")) return m;
                if (msgs.Count > 0) return msgs[0];
                SendText("234>>");
                var m2 = ReadAvailable(1.5, delegate(List<string> ms) { return ms.Any(IsProtocolText); });
                if (m2.Count > 0) return m2[0];
                throw new TCastException("No heartbeat reply from " + Host + ":" + Port);
            }
        }

        public int ResolveKeyCode(string key)
        {
            int code;
            string k = (key ?? "").Trim().ToLowerInvariant();
            if (!KeyCodes.TryGetValue(k, out code))
            {
                if (!int.TryParse(k, NumberStyles.Integer, CultureInfo.InvariantCulture, out code))
                    throw new TCastException("Unknown key '" + key + "'");
            }
            if (code < 0) throw new TCastException("Key code must be >= 0");
            if (k == "home" && FunctionCode != null && FunctionCode.Length > 15 && FunctionCode[15] == '1') code = 45;
            return code;
        }

        /// <summary>Fire-and-forget key press for low-latency repeat; does not wait for replies.</summary>
        public void SendKeyFast(string key)
        {
            lock (sync)
            {
                int code = ResolveKeyCode(key);
                SendText("149>>" + code.ToString(CultureInfo.InvariantCulture));
            }
        }

        public List<string> SendKey(string key, int count = 1, double intervalSec = 0.12)
        {
            lock (sync)
            {
                int code = ResolveKeyCode(key);
                List<string> replies = new List<string>();
                for (int i = 0; i < count; i++)
                {
                    SendText("149>>" + code.ToString(CultureInfo.InvariantCulture));
                    if (i + 1 < count && intervalSec > 0) Thread.Sleep(TimeSpan.FromSeconds(intervalSec));
                }
                replies.AddRange(ReadAvailable(0.35, null));
                return replies;
            }
        }

        public List<string> ListApps()
        {
            lock (sync)
            {
                ReadAvailable(0.2, null);
                SendText("223>>GET");
                return ReadAvailable(4.0, delegate(List<string> ms) { return string.Concat(ms.ToArray()).Length > 40; });
            }
        }

        private static string JsonEsc(string s)
        {
            if (s == null) return "";
            StringBuilder sb = new StringBuilder();
            foreach (char c in s)
            {
                switch (c)
                {
                    case '"': sb.Append("\\\""); break;
                    case '\\': sb.Append("\\\\"); break;
                    case '\b': sb.Append("\\b"); break;
                    case '\f': sb.Append("\\f"); break;
                    case '\n': sb.Append("\\n"); break;
                    case '\r': sb.Append("\\r"); break;
                    case '\t': sb.Append("\\t"); break;
                    default:
                        if ((int)c < 32) sb.Append("\\u" + ((int)c).ToString("x4"));
                        else sb.Append(c);
                        break;
                }
            }
            return sb.ToString();
        }

        public List<string> LaunchApp(string pkg, string activity = null,
            string action = "android.intent.action.MAIN",
            string category = "android.intent.category.LEANBACK_LAUNCHER")
        {
            lock (sync)
            {
                string comp = "{\"pkg\":\"" + JsonEsc(pkg) + "\"";
                if (!string.IsNullOrEmpty(activity)) comp += ",\"cls\":\"" + JsonEsc(activity) + "\"";
                comp += "}";
                string intent = "{\"action\":\"" + JsonEsc(action) + "\",\"component\":" + comp;
                if (!string.IsNullOrEmpty(category)) intent += ",\"category\":\"" + JsonEsc(category) + "\"";
                intent += "}";
                string payload = "263>>1>>" + intent;
                ReadAvailable(0.2, null);
                SendText(payload);
                return ReadAvailable(2.0, delegate(List<string> ms) { return ms.Any(delegate(string m) { return m.StartsWith("263>>"); }); });
            }
        }

        public void InstallApk(string url, string pkg, string label, string versionCode, string sizeMb,
            double timeoutSec, Action<string, int> onProgress, CancellationToken token)
        {
            if (!(url.StartsWith("http://") || url.StartsWith("https://")))
                throw new TCastException("Install URL must start with http:// or https://");
            string pathMd5;
            using (var md5 = MD5.Create())
            {
                byte[] h = md5.ComputeHash(Encoding.UTF8.GetBytes(url));
                StringBuilder sb = new StringBuilder();
                foreach (byte b in h) sb.Append(b.ToString("x2"));
                pathMd5 = sb.ToString();
            }
            string[] fields = new string[] { "223", "INSTALL", pkg, label ?? "App", url, "2", versionCode ?? "1", sizeMb ?? "10", "", "", "", pathMd5 };
            ReadAvailable(0.2, null);
            SendText(string.Join(">>", fields));

            DateTime deadline = DateTime.UtcNow.AddSeconds(timeoutSec);
            int lastPct = -1;
            bool notedConfirm = false;
            while (DateTime.UtcNow < deadline)
            {
                token.ThrowIfCancellationRequested();
                double remain = Math.Max(0.1, Math.Min(2.0, (deadline - DateTime.UtcNow).TotalSeconds));
                var msgs = ReadAvailable(remain, null);
                foreach (var m in msgs)
                {
                    string parsed = ParseInstallStatus(m, pkg);
                    if (parsed == null) continue;
                    string[] kv = parsed.Split(new string[] { "|" }, StringSplitOptions.None);
                    string kind = kv[0];
                    string code = kv.Length > 1 ? kv[1] : "";
                    if (kind == "INSTALL" && code == "denied")
                        throw new TCastException("TV refused the install request (denied). Some packages are blocked by the TV.");
                    if (kind != "PROGRESS") continue;
                    string st = code.Contains(":") ? code.Substring(0, code.IndexOf(':')) : code;
                    if (st == "1")
                    {
                        int pct = -1;
                        if (code.Contains(":"))
                        {
                            double dv;
                            if (double.TryParse(code.Substring(code.IndexOf(':') + 1), NumberStyles.Float, CultureInfo.InvariantCulture, out dv))
                                pct = (int)dv;
                        }
                        if (onProgress != null && pct != lastPct && pct >= 0)
                            onProgress("downloading", pct);
                        lastPct = pct;
                    }
                    else if (st == "3")
                    {
                        if (onProgress != null) onProgress("installing", 100);
                        if (!notedConfirm)
                        {
                            onProgress("installing_confirm_hint", 100);
                            notedConfirm = true;
                        }
                    }
                    else if (st == "5")
                    {
                        if (onProgress != null) onProgress("installed", 100);
                        return;
                    }
                    else if (st == "2")
                        throw new TCastException("Download or install failed on TV (state 2). Check that the TV can reach the URL.");
                    else if (st == "4")
                        throw new TCastException("Refused by the TV package installer (state 4).");
                    else if (!notedConfirm && (code.ToLowerInvariant().Contains("confirm") || !StateLabels.ContainsKey(st)))
                    {
                        onProgress("status:" + code, -1);
                        notedConfirm = true;
                    }
                }
            }
            throw new TCastException("Timed out waiting for installation to finish (" + timeoutSec + "s)");
        }

        // ---------------- WOL & UDP Discovery ----------------
        public static byte[] ParseMac(string mac)
        {
            string s = Regex.Replace(mac ?? "", @"[:\-\s]", "");
            if (!Regex.IsMatch(s, "^[0-9a-fA-F]{12}$")) throw new TCastException("Invalid MAC address: " + mac);
            byte[] b = new byte[6];
            for (int i = 0; i < 6; i++) b[i] = Convert.ToByte(s.Substring(i * 2, 2), 16);
            return b;
        }

        public static int WakeOnLan(string mac, string broadcast = "255.255.255.255", int port = WolOfficialPort, int count = 5, CancellationToken token = default(CancellationToken))
        {
            byte[] mb = ParseMac(mac);
            byte[] magic = new byte[102];
            for (int i = 0; i < 6; i++) magic[i] = 0xFF;
            for (int r = 0; r < 16; r++) Buffer.BlockCopy(mb, 0, magic, 6 + r * 6, 6);

            int sent = 0;
            using (var udp = new UdpClient())
            {
                udp.EnableBroadcast = true;
                IPAddress baddr = IPAddress.Parse(broadcast);
                udp.Send(magic, magic.Length, new IPEndPoint(baddr, 9));
                sent++;
                int n = Math.Max(1, count);
                for (int i = 0; i < n; i++)
                {
                    token.ThrowIfCancellationRequested();
                    udp.Send(magic, magic.Length, new IPEndPoint(baddr, port));
                    sent++;
                    if (i + 1 < n) Thread.Sleep(1000);
                }
            }
            return sent;
        }

        public static DiscoveredDevice ParseDiscoveryReply(string text)
        {
            if (text == null) return null;
            string[] parts = text.Split(new char[] { ':' });
            if (parts.Length < 6 || parts[3] != "TV") return null;
            int kind;
            if (!int.TryParse(parts[4], NumberStyles.Integer, CultureInfo.InvariantCulture, out kind)) return null;
            string extra = string.Join(":", parts, 5, parts.Length - 5).Replace("\x00", "");
            string[] ep = extra.Split(new char[] { ':' });
            string fc = ep.Length > 1 ? ep[1] : "";
            string mac = (ep.Length > 3 ? ep[3] : "").Replace("&#058", ":");
            string name = parts[2].Replace("&#058", ":");
            return new DiscoveredDevice { Name = name, Mac = mac, FunctionCode = fc, Kind = kind, ProtocolVersion = parts[0] };
        }

        public static List<IPAddress> GetBroadcastAddrs()
        {
            var list = new List<IPAddress> { IPAddress.Broadcast };
            try
            {
                foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up) continue;
                    foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                    {
                        if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                        IPAddress ip = ua.Address;
                        string s = ip.ToString();
                        if (s.StartsWith("127.") || s.StartsWith("169.254.")) continue;
                        byte[] ipb = ip.GetAddressBytes();
                        byte[] mb = ua.IPv4Mask != null ? ua.IPv4Mask.GetAddressBytes() : new byte[] { 255, 255, 255, 0 };
                        byte[] bb = new byte[4];
                        for (int i = 0; i < 4; i++) bb[i] = (byte)((ipb[i] & mb[i]) | (~mb[i] & 0xFF));
                        IPAddress b = new IPAddress(bb);
                        if (!list.Contains(b)) list.Add(b);
                    }
                }
            }
            catch { }
            return list;
        }

        public static List<DiscoveredDevice> Discover(double timeoutSec = 4.0, string clientName = "PC", Action<DiscoveredDevice> onFound = null, CancellationToken token = default(CancellationToken))
        {
            string safe = Regex.Replace(clientName ?? "", @"[:\x00-\x1f>]", "");
            if (safe.Length == 0) safe = "PC";
            string cid = Guid.NewGuid().ToString();
            var targets = GetBroadcastAddrs();

            Socket rawSock = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            rawSock.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.Broadcast, true);
            bool bound = false;
            for (int p = DiscoveryPort; p < DiscoveryPort + 21; p++)
            {
                try { rawSock.Bind(new IPEndPoint(IPAddress.Any, p)); bound = true; break; }
                catch { }
            }
            if (!bound) rawSock.Bind(new IPEndPoint(IPAddress.Any, 0));
            rawSock.ReceiveTimeout = 250;
            rawSock.Blocking = true;

            var found = new Dictionary<string, DiscoveredDevice>();
            try
            {
                DateTime deadline = DateTime.UtcNow.AddSeconds(Math.Max(0.5, timeoutSec));
                DateTime nextBcast = DateTime.MinValue;
                byte[] buf = new byte[4096];
                while (DateTime.UtcNow < deadline)
                {
                    token.ThrowIfCancellationRequested();
                    DateTime now = DateTime.UtcNow;
                    if (now >= nextBcast)
                    {
                        byte[] pkt = Encoding.UTF8.GetBytes(BuildDiscPacket(1, safe, cid));
                        foreach (var baddr in targets)
                        {
                            try { rawSock.SendTo(pkt, new IPEndPoint(baddr, DiscoveryPort)); } catch { }
                        }
                        nextBcast = now.AddSeconds(1.8);
                    }
                    try
                    {
                        EndPoint from = new IPEndPoint(IPAddress.Any, 0);
                        int n = rawSock.ReceiveFrom(buf, 0, buf.Length, SocketFlags.None, ref from);
                        if (n <= 0) continue;
                        string txt = Encoding.UTF8.GetString(buf, 0, n);
                        var info = ParseDiscoveryReply(txt);
                        if (info == null) continue;
                        var ipEp = (IPEndPoint)from;
                        info.Ip = ipEp.Address.ToString();
                        if (info.Kind == 1)
                        {
                            try
                            {
                                byte[] ack = Encoding.UTF8.GetBytes(BuildDiscPacket(3, safe, cid));
                                rawSock.SendTo(ack, ipEp);
                            }
                            catch { }
                        }
                        if (info.Kind == 1 || info.Kind == 3 || info.Kind == 4)
                        {
                            found[info.Ip] = info;
                            if (onFound != null) onFound(info);
                        }
                    }
                    catch (SocketException) { }
                }
            }
            finally
            {
                try { rawSock.Close(); } catch { }
            }
            return found.OrderBy(k => k.Key).Select(k => k.Value).ToList();
        }

        private static string BuildDiscPacket(int kind, string safeName, string cid)
        {
            long ts = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            return "1:" + ts + ":" + safeName + ":PHONE:" + kind + ":" + safeName + ":" + cid + ":0:0\0";
        }
    }
}
