using System;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace TCastGui
{
    /// <summary>
    /// Serves one selected local APK file over LAN via raw TcpListener (no HttpListener URL-ACL/admin requirement).
    /// Supports HTTP Range requests so TV downloaders can resume.
    /// </summary>
    public sealed class LocalApkServer : IDisposable
    {
        private TcpListener listener;
        private string filePath;
        private string virtualName;
        private CancellationTokenSource cts;
        private Thread worker;

        public string Url { get; private set; }
        public Action<string> OnLog { get; set; }

        public void Start(string apkPath, string targetTvHost)
        {
            Stop();
            if (!File.Exists(apkPath)) throw new TCastException("APK file not found");
            filePath = apkPath;
            virtualName = Path.GetFileName(apkPath);
            if (string.IsNullOrEmpty(virtualName)) virtualName = "app.apk";
            virtualName = virtualName.Replace(" ", "_");

            string localIp = FindBestLocalIp(targetTvHost);
            listener = new TcpListener(IPAddress.Any, 0);
            listener.Start();
            int port = ((IPEndPoint)listener.LocalEndpoint).Port;
            Url = "http://" + localIp + ":" + port.ToString(CultureInfo.InvariantCulture) + "/" + Uri.EscapeDataString(virtualName);
            cts = new CancellationTokenSource();
            worker = new Thread(Loop) { IsBackground = true, Name = "T-Cast LAN APK HTTP" };
            worker.Start(cts.Token);
        }

        private static string FindBestLocalIp(string remoteHost)
        {
            try
            {
                using (var u = new UdpClient())
                {
                    u.Connect(IPAddress.Parse(remoteHost), 6553);
                    var ep = u.Client.LocalEndPoint as IPEndPoint;
                    if (ep != null) return ep.Address.ToString();
                }
            }
            catch { }
            foreach (var ip in TCastClient.GetBroadcastAddrs())
            {
                // pick non-broadcast later from Dns fallback if needed
            }
            try
            {
                foreach (var a in Dns.GetHostAddresses(Dns.GetHostName()))
                    if (a.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(a)) return a.ToString();
            }
            catch { }
            return "127.0.0.1";
        }

        private void Log(string s) { var h = OnLog; if (h != null) h(s); }

        private void Loop(object state)
        {
            CancellationToken token = (CancellationToken)state;
            while (!token.IsCancellationRequested)
            {
                TcpClient tc = null;
                try
                {
                    tc = listener.AcceptTcpClient();
                }
                catch
                {
                    break;
                }
                try { HandleClient(tc); } catch (Exception ex) { Log("传输连接结束: " + ex.Message); }
                finally { try { tc.Close(); } catch { } }
            }
        }

        private void HandleClient(TcpClient tc)
        {
            tc.ReceiveTimeout = 10000;
            tc.SendTimeout = 30000;
            NetworkStream ns = tc.GetStream();
            StringBuilder header = new StringBuilder();
            while (header.Length < 16384)
            {
                int b = ns.ReadByte();
                if (b < 0) break;
                header.Append((char)b);
                if (b == '\n' && header.Length >= 4 &&
                    header[header.Length - 2] == '\r' &&
                    header[header.Length - 3] == '\n' &&
                    header[header.Length - 4] == '\r')
                    break;
                if (header.Length >= 4 && header[header.Length - 4] == '\r' && header[header.Length - 3] == '\n' &&
                    header[header.Length - 2] == '\r' && header[header.Length - 1] == '\n') break;
            }
            string reqLine = header.ToString().Split(new[] { "\r\n" }, StringSplitOptions.None)[0];
            if (!reqLine.StartsWith("GET ") && !reqLine.StartsWith("HEAD "))
            {
                byte[] bad = Encoding.ASCII.GetBytes("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                ns.Write(bad, 0, bad.Length);
                return;
            }
            bool headOnly = reqLine.StartsWith("HEAD ");

            string rangeLine = "";
            foreach (string line in header.ToString().Split(new[] { "\r\n" }, StringSplitOptions.None))
                if (line.StartsWith("Range:", StringComparison.OrdinalIgnoreCase)) rangeLine = line.Substring(6).Trim();

            var fi = new FileInfo(filePath);
            long total = fi.Length;
            long start = 0, end = total - 1;
            bool isPartial = false;

            if (rangeLine.StartsWith("bytes=", StringComparison.OrdinalIgnoreCase))
            {
                string spec = rangeLine.Substring(6).Split(',')[0];
                int dash = spec.IndexOf('-');
                if (dash >= 0)
                {
                    long.TryParse(spec.Substring(0, dash), NumberStyles.Integer, CultureInfo.InvariantCulture, out start);
                    string endStr = spec.Substring(dash + 1);
                    long e2;
                    if (long.TryParse(endStr, NumberStyles.Integer, CultureInfo.InvariantCulture, out e2)) end = Math.Min(end, e2);
                    if (start < 0) start = 0;
                    if (start < total && end >= start) isPartial = true;
                    else start = 0;
                }
            }

            long count = end - start + 1;
            string statusLine = isPartial
                ? ("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes " + start + "-" + end + "/" + total + "\r\n")
                : "HTTP/1.1 200 OK\r\n";
            string resp = statusLine +
                "Content-Type: application/vnd.android.package-archive\r\n" +
                "Accept-Ranges: bytes\r\n" +
                "Content-Length: " + count.ToString(CultureInfo.InvariantCulture) + "\r\n" +
                "Connection: close\r\n\r\n";
            byte[] hb = Encoding.ASCII.GetBytes(resp);
            ns.Write(hb, 0, hb.Length);

            Log("电视发起局域网拉取请求（来自客户端连接）" + (isPartial ? " [Range " + start + "]" : ""));

            if (!headOnly)
            {
                using (var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    fs.Seek(start, SeekOrigin.Begin);
                    byte[] buf = new byte[64 * 1024];
                    long left = count;
                    while (left > 0)
                    {
                        int r = fs.Read(buf, 0, (int)Math.Min(buf.Length, left));
                        if (r <= 0) break;
                        ns.Write(buf, 0, r);
                        left -= r;
                    }
                    ns.Flush();
                }
                Log("APK 数据已发送给电视（" + (count / (1024 * 1024.0)).ToString("0.00") + " MB）");
            }
        }

        public void Stop()
        {
            try { if (cts != null) cts.Cancel(); } catch { }
            try { if (listener != null) listener.Stop(); } catch { }
            listener = null;
            try { if (worker != null && worker.IsAlive) worker.Join(600); } catch { }
            worker = null;
        }

        public void Dispose() { Stop(); }
    }
}
