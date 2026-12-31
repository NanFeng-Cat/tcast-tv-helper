using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace TCastGui
{
    public sealed class AppListPanel : Control
    {
        public readonly List<string> Packages = new List<string>();
        public string SelectedPkg = "";
        public Action<string> OnLaunch;
        public Action<string> OnSelect;

        private int scrollY;
        private int hoverRow = -1;
        private bool hoverLaunch;

        private const int RowH = 50;

        public AppListPanel()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            BackColor = FluentTheme.InputBg;
            Cursor = Cursors.Hand;
        }

        public void ApplyTheme() { BackColor = FluentTheme.InputBg; Invalidate(); }

        private int MaxScroll { get { return Math.Max(0, Packages.Count * RowH - Height); } }

        protected override void OnSizeChanged(EventArgs e) { scrollY = Math.Min(scrollY, MaxScroll); Invalidate(); base.OnSizeChanged(e); }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x020A) // WM_MOUSEWHEEL
            {
                int delta = (short)((m.WParam.ToInt64() >> 16) & 0xFFFF);
                scrollY = Math.Max(0, Math.Min(MaxScroll, scrollY - (delta > 0 ? RowH : -RowH)));
                Invalidate();
                return;
            }
            base.WndProc(ref m);
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            int row = (e.Y + scrollY) / RowH;
            if (row < 0 || row >= Packages.Count) row = -1;
            int ly = row >= 0 ? (row * RowH - scrollY) : -999;
            bool onBtn = row >= 0 && e.X >= Width - 76 && e.X <= Width - 10 && e.Y >= ly + 11 && e.Y <= ly + 39;
            if (row != hoverRow || onBtn != hoverLaunch)
            {
                hoverRow = row; hoverLaunch = onBtn; Invalidate();
            }
            base.OnMouseMove(e);
        }

        protected override void OnMouseLeave(EventArgs e)
        {
            hoverRow = -1; hoverLaunch = false; Invalidate();
            base.OnMouseLeave(e);
        }

        protected override void OnMouseClick(MouseEventArgs e)
        {
            int row = (e.Y + scrollY) / RowH;
            if (row >= 0 && row < Packages.Count)
            {
                string pkg = Packages[row];
                SelectedPkg = pkg;
                int ly = row * RowH - scrollY;
                bool onBtn = e.X >= Width - 76 && e.X <= Width - 10 && e.Y >= ly + 11 && e.Y <= ly + 39;
                if (onBtn) { if (OnLaunch != null) OnLaunch(pkg); }
                else { if (OnSelect != null) OnSelect(pkg); }
                Invalidate();
            }
            base.OnMouseClick(e);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.Clear(FluentTheme.InputBg);
            Gfx.FillRound(e.Graphics, new RectangleF(0.5f, 0.5f, Width - 1, Height - 1), 6, FluentTheme.InputBg);
            Gfx.DrawRound(e.Graphics, new RectangleF(0.5f, 0.5f, Width - 1, Height - 1), 6, FluentTheme.CardBorder, 1f);

            if (Packages.Count == 0)
            {
                TextRenderer.DrawText(e.Graphics, "点击「刷新应用」获取电视应用列表", FluentTheme.FSmall,
                    new Rectangle(12, 0, Width - 24, Height), FluentTheme.Fg3, TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter);
                return;
            }

            var oldClip = e.Graphics.Clip;
            e.Graphics.SetClip(new RectangleF(2, 2, Width - 4, Height - 4));
            for (int i = 0; i < Packages.Count; i++)
            {
                int y = i * RowH - scrollY;
                if (y > Height || y + RowH < 0) continue;
                string pkg = Packages[i];
                bool sel = pkg == SelectedPkg;
                bool hov = i == hoverRow;

                if (sel || hov)
                {
                    Color c = sel
                        ? (FluentTheme.Dark ? Color.FromArgb(28, 68, 94) : Color.FromArgb(224, 240, 253))
                        : (FluentTheme.Dark ? Color.FromArgb(48, 48, 48) : Color.FromArgb(243, 246, 250));
                    Gfx.FillRound(e.Graphics, new RectangleF(5, y + 3, Width - 10, RowH - 6), 6, c);
                }

                // app icon square
                Color boxBg = FluentTheme.Dark ? Color.FromArgb(60, 72, 88) : Color.FromArgb(226, 238, 250);
                Gfx.FillRound(e.Graphics, new RectangleF(12, y + 10, 30, 30), 7, boxBg);
                string shortName = pkg.Contains(".") ? pkg.Substring(pkg.LastIndexOf('.') + 1) : pkg;
                string initial = shortName.Length > 0 ? shortName.Substring(0, 1).ToUpperInvariant() : "A";
                TextRenderer.DrawText(e.Graphics, initial, FluentTheme.FBold, new Rectangle(12, y + 10, 30, 30), FluentTheme.Fg,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);

                // launch button on right
                RectangleF lb = new RectangleF(Width - 76, y + 11, 62, 28);
                Color lbg = (hov && hoverLaunch) ? FluentTheme.AccentFill : FluentTheme.CtrlBg;
                Color lfg = (hov && hoverLaunch) ? FluentTheme.OnAccent : FluentTheme.Fg;
                Gfx.FillRound(e.Graphics, lb, 4, lbg);
                if (!(hov && hoverLaunch)) Gfx.DrawRound(e.Graphics, lb, 4, FluentTheme.CtrlBorder, 1f);
                TextRenderer.DrawText(e.Graphics, "启动", FluentTheme.FSmall, Rectangle.Round(lb), lfg,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);

                int textW = Width - 102;
                TextRenderer.DrawText(e.Graphics, shortName, FluentTheme.FSmall, new Rectangle(50, y + 7, textW, 18), FluentTheme.Fg,
                    TextFormatFlags.Left | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
                TextRenderer.DrawText(e.Graphics, pkg, FluentTheme.FSmall, new Rectangle(50, y + 25, textW, 18), FluentTheme.Fg3,
                    TextFormatFlags.Left | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            }
            e.Graphics.Clip = oldClip;
        }
    }

    public sealed class MainForm : Form
    {
        // ---------- Win32 interop for borderless window polish ----------
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
        [DllImport("user32.dll")]
        private static extern bool ReleaseCapture();
        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

        private const int WM_NCHITTEST = 0x84;
        private const int WM_GETMINMAXINFO = 0x24;
        private const int HTCLIENT = 1, HTCAPTION = 2;

        [StructLayout(LayoutKind.Sequential)]
        private struct POINT { public int x, y; public POINT(int x, int y) { this.x = x; this.y = y; } }
        [StructLayout(LayoutKind.Sequential)]
        private struct MINMAXINFO
        {
            public POINT ptReserved, ptMaxSize, ptMaxPosition, ptMinTrackSize, ptMaxTrackSize;
        }

        // ---------- State ----------
        private readonly bool previewMode;
        private TCastClient client;
        private readonly ConcurrentQueue<Action> workQ = new ConcurrentQueue<Action>();
        private readonly AutoResetEvent workSignal = new AutoResetEvent(false);
        private Thread workerThread;
        private volatile bool stopping;
        private CancellationTokenSource wolCts;
        private LocalApkServer apkServer;
        private CancellationTokenSource installCts;
        private volatile bool uiConnected;
        private string currentHost = "";

        // ---------- Title bar ----------
        private Panel topBar;
        private Label lblBrand, lblVer;
        private FluentButton btnTheme, btnMin, btnMax, btnClose;

        // ---------- Connection card ----------
        private FluentCard connCard;
        private Label lblConnTitle, lblTvInfo;
        private StatusPill connPill;
        private FluentTextBox tbIp, tbPort;
        private FluentButton btnMode, btnDiscover, btnPing, btnConnect;
        private Panel searchDrop;
        private ListBox searchList;
        private List<DiscoveredDevice> foundDevices = new List<DiscoveredDevice>();

        // ---------- Remote card ----------
        private FluentCard remoteCard;
        private Label lblRemoteTitle, lblRemoteSub, lblRemoteHint;
        private Panel padPanel;
        private FluentButton btnUp, btnDown, btnLeft, btnRight, btnOk;
        private FluentButton btnBack, btnHome, btnMenu, btnMute, btnPower;
        private FluentButton btnVolUp, btnVolDown, btnChUp, btnChDown;
        private System.Windows.Forms.Timer holdTimer;
        private string holdKey = "";

        // ---------- Apps card ----------
        private FluentCard appsCard;
        private Label lblAppsTitle, lblInstallTitle, lblInstallStatus;
        private FluentButton btnRefreshApps, btnPickApk, btnCancelInstall, btnInstallUrl;
        private AppListPanel appList;
        private FluentTextBox tbPkg, tbUrl;
        private FluentProgressBar installBar;

        // ---------- Right card ----------
        private FluentCard rightCard;
        private Label lblWolTitle, lblWolNote, lblLogTitle;
        private FluentTextBox tbMac;
        private FluentButton btnWake, btnCopyLog, btnClearLog;
        private Panel logWrap;
        private TextBox logBox;

        private System.Windows.Forms.Timer keepAliveTimer;

        public MainForm(bool preview = false)
        {
            previewMode = preview;
            if (!preview) FluentTheme.Dark = DetectSystemDark();

            Text = "T-Cast 电视助手";
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(1220, 800);
            MinimumSize = new Size(1024, 700);
            FormBorderStyle = FormBorderStyle.None;
            DoubleBuffered = true;
            BackColor = FluentTheme.Bg;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            BuildUi();
            ApplyThemeAll();

            // Background serial worker for all socket operations
            workerThread = new Thread(WorkerLoop) { IsBackground = true, Name = "T-Cast IO Worker" };
            workerThread.Start();

            // Hold-repeat timer for volume/channel buttons
            holdTimer = new System.Windows.Forms.Timer { Interval = 130 };
            holdTimer.Tick += delegate { if (!string.IsNullOrEmpty(holdKey)) Enqueue(() => client.SendKeyFast(holdKey)); };

            // Keep-alive heartbeat every 8s while connected
            keepAliveTimer = new System.Windows.Forms.Timer { Interval = 8000 };
            keepAliveTimer.Tick += delegate
            {
                if (uiConnected && !previewMode)
                    Enqueue(() => { if (client != null && client.IsConnected) { client.Heartbeat(); client.ReadAvailable(0.06, null); } });
            };
            keepAliveTimer.Start();
        }

        private static bool DetectSystemDark()
        {
            try
            {
                using (var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                {
                    if (k != null)
                    {
                        object v = k.GetValue("AppsUseLightTheme");
                        if (v is int) return (int)v == 0;
                    }
                }
            }
            catch { }
            return false;
        }

        // ---------------- UI Construction ----------------
        private void BuildUi()
        {
            // Title bar
            topBar = new Panel { Height = 48, Dock = DockStyle.None, BackColor = FluentTheme.Bg };
            topBar.Paint += (s, e) => { using (var p = new Pen(FluentTheme.CardBorder)) e.Graphics.DrawLine(p, 0, topBar.Height - 1, topBar.Width, topBar.Height - 1); };

            PictureBox logo = new PictureBox { Size = new Size(22, 22), Location = new Point(18, 13), SizeMode = PictureBoxSizeMode.StretchImage, BackColor = Color.Transparent };
            try { logo.Image = Icon.ToBitmap(); } catch { }
            topBar.Controls.Add(logo);

            lblBrand = new Label { Text = "T-Cast 电视助手", Font = FluentTheme.FH2, Location = new Point(48, 12), AutoSize = true, BackColor = Color.Transparent };
            lblVer = new Label { Text = "v1.2.0", Font = FluentTheme.FSmall, Location = new Point(168, 16), AutoSize = true, BackColor = Color.Transparent };
            topBar.Controls.Add(lblBrand);
            topBar.Controls.Add(lblVer);

            btnClose = new FluentButton { Kind = BtnKind.TitleClose, IconKind = "close", Width = 46, Height = 45, Dock = DockStyle.Right, TabStop = false };
            btnClose.Click += delegate { Close(); };
            btnMax = new FluentButton { Kind = BtnKind.TitleBar, IconKind = "max", Width = 44, Height = 45, Dock = DockStyle.Right, TabStop = false };
            btnMax.Click += delegate { ToggleMax(); };
            btnMin = new FluentButton { Kind = BtnKind.TitleBar, IconKind = "min", Width = 44, Height = 45, Dock = DockStyle.Right, TabStop = false };
            btnMin.Click += delegate { WindowState = FormWindowState.Minimized; };
            btnTheme = new FluentButton { Kind = BtnKind.TitleBar, IconKind = FluentTheme.Dark ? "sun" : "moon", Width = 44, Height = 45, Dock = DockStyle.Right, TabStop = false };
            btnTheme.Click += delegate
            {
                FluentTheme.Dark = !FluentTheme.Dark;
                btnTheme.IconKind = FluentTheme.Dark ? "sun" : "moon";
                ApplyThemeAll();
            };
            topBar.Controls.Add(btnMin);
            topBar.Controls.Add(btnMax);
            topBar.Controls.Add(btnClose);
            topBar.Controls.Add(btnTheme);
            // Dock.Right order: last added docks leftmost among Right-docked; set explicit left order:
            btnClose.Dock = DockStyle.None; btnMax.Dock = DockStyle.None; btnMin.Dock = DockStyle.None; btnTheme.Dock = DockStyle.None;
            topBar.Resize += delegate { LayoutTitleButtons(); };
            topBar.Layout += delegate { lblVer.Left = lblBrand.Right + 10; };
            LayoutTitleButtons();

            // Root layout (explicit bounds under topBar so docking order can never overlap)
            Panel root = new Panel { Dock = DockStyle.None, BackColor = FluentTheme.Bg, Padding = new Padding(18, 12, 18, 16) };
            TableLayoutPanel mainTable = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, BackColor = FluentTheme.Bg };
            mainTable.RowStyles.Add(new RowStyle(SizeType.Absolute, 112));
            mainTable.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.Controls.Add(mainTable);
            Controls.Add(topBar);
            Controls.Add(root);
            Action layoutChrome = () =>
            {
                topBar.SetBounds(0, 0, ClientSize.Width, 48);
                root.SetBounds(0, 48, ClientSize.Width, Math.Max(100, ClientSize.Height - 48));
            };
            Resize += delegate { layoutChrome(); };
            Shown += delegate { layoutChrome(); };
            layoutChrome();

            // Connection card
            connCard = new FluentCard { Dock = DockStyle.Fill, Margin = new Padding(0, 0, 0, 12) };
            lblConnTitle = MakeLabel("设备连接", FluentTheme.FH2);
            connPill = new StatusPill { Text = "未连接", DotColor = FluentTheme.Fg3 };
            lblTvInfo = MakeLabel("在局域网内自动搜索电视，或手动输入电视 IP", FluentTheme.FSmall, FluentTheme.Fg2);

            tbIp = new FluentTextBox { Placeholder = "电视 IP 地址" };
            tbPort = new FluentTextBox { Text = "6553" };
            tbPort.Edit.Text = "6553";
            btnMode = new FluentButton { Text = "模式: 自动", IconKind = "link" };
            btnMode.Click += delegate { CycleMode(); };
            btnDiscover = new FluentButton { Text = "搜索电视", IconKind = "search" };
            btnDiscover.Click += delegate { StartDiscover(); };
            btnPing = new FluentButton { Text = "心跳测试" };
            btnPing.Click += delegate { DoPing(); };
            btnConnect = new FluentButton { Text = "连接电视", IconKind = "link", Kind = BtnKind.Accent };
            btnConnect.Click += delegate { ToggleConnect(); };

            connCard.Controls.Add(lblConnTitle);
            connCard.Controls.Add(connPill);
            connCard.Controls.Add(lblTvInfo);
            connCard.Controls.Add(tbIp);
            connCard.Controls.Add(tbPort);
            connCard.Controls.Add(btnMode);
            connCard.Controls.Add(btnDiscover);
            connCard.Controls.Add(btnPing);
            connCard.Controls.Add(btnConnect);
            connCard.Resize += delegate { LayoutConnCard(); };
            LayoutConnCard();

            // Search dropdown (floating)
            searchDrop = new Panel { Width = 340, Height = 150, Visible = false, BackColor = FluentTheme.CardBg, BorderStyle = BorderStyle.FixedSingle };
            searchList = new ListBox { Dock = DockStyle.Fill, BorderStyle = BorderStyle.None, Font = FluentTheme.FBody, IntegralHeight = false, BackColor = FluentTheme.CardBg, ForeColor = FluentTheme.Fg };
            searchList.Click += delegate
            {
                int idx = searchList.SelectedIndex;
                if (idx >= 0 && idx < foundDevices.Count)
                {
                    var d = foundDevices[idx];
                    tbIp.Edit.Text = d.Ip;
                    if (!string.IsNullOrEmpty(d.Mac)) tbMac.Edit.Text = d.Mac;
                    lblTvInfo.Text = "已选择 " + d.Name + "（" + d.Ip + "）";
                    searchDrop.Visible = false;
                }
            };
            searchDrop.Controls.Add(searchList);
            mainTable.Controls.Add(connCard, 0, 0);
            // put searchDrop on mainTable after body so it floats above
            root.Controls.Add(searchDrop);
            searchDrop.BringToFront();
            root.Resize += delegate { searchDrop.Location = new Point(connCard.Left + root.Padding.Left + 16, connCard.Bottom + 2); };

            // Three columns
            TableLayoutPanel cols = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 3, RowCount = 1, BackColor = FluentTheme.Bg, Margin = new Padding(0) };
            cols.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 30));
            cols.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 40));
            cols.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 30));
            mainTable.Controls.Add(cols, 0, 1);

            // --- Col 0: Remote ---
            remoteCard = new FluentCard { Dock = DockStyle.Fill, Margin = new Padding(0, 0, 12, 0) };
            lblRemoteTitle = MakeLabel("遥控器", FluentTheme.FH2);
            lblRemoteSub = MakeLabel("官方 MagiConnect 按键映射", FluentTheme.FSmall, FluentTheme.Fg3);
            lblRemoteHint = MakeLabel("按住音量/频道可连续调节", FluentTheme.FSmall, FluentTheme.Fg3);

            padPanel = new Panel { Size = new Size(210, 196), BackColor = FluentTheme.CardBg };
            btnUp = RoundIconBtn("up");
            btnDown = RoundIconBtn("down");
            btnLeft = RoundIconBtn("left");
            btnRight = RoundIconBtn("right");
            btnOk = new FluentButton { Text = "OK", Kind = BtnKind.Accent, Radius = 32, Size = new Size(64, 64), Font = FluentTheme.FBold };
            btnUp.Click += (s, e) => DoKey("up");
            btnDown.Click += (s, e) => DoKey("down");
            btnLeft.Click += (s, e) => DoKey("left");
            btnRight.Click += (s, e) => DoKey("right");
            btnOk.Click += (s, e) => DoKey("ok");
            padPanel.Controls.AddRange(new Control[] { btnUp, btnDown, btnLeft, btnRight, btnOk });
            padPanel.Layout += delegate
            {
                int cx = padPanel.Width / 2;
                btnUp.SetBounds(cx - 27, 0, 54, 50);
                btnLeft.SetBounds(cx - 72, 50, 54, 50);
                btnOk.SetBounds(cx - 32, 44, 64, 64);
                btnRight.SetBounds(cx + 18, 50, 54, 50);
                btnDown.SetBounds(cx - 27, 112, 54, 50);
            };

            btnBack = IconTextBtn("返回", "back", "back");
            btnHome = IconTextBtn("主页", "home", "home");
            btnMenu = IconTextBtn("菜单", "menu", "menu");
            btnMute = IconTextBtn("静音", "mute", "mute");
            btnPower = new FluentButton { Text = "电源", IconKind = "power", Kind = BtnKind.Danger, Height = 40 };
            btnPower.Click += (s, e) => DoKey("power");

            btnVolUp = IconTextBtn("音量 +", "volup", "volup", true);
            btnVolDown = IconTextBtn("音量 -", "voldown", "voldown", true);
            btnChUp = IconTextBtn("频道 +", "chup", "chup", true);
            btnChDown = IconTextBtn("频道 -", "chdown", "chdown", true);

            remoteCard.Controls.AddRange(new Control[] { lblRemoteTitle, lblRemoteSub, padPanel, btnBack, btnHome, btnMenu, btnMute, btnPower, btnVolUp, btnVolDown, btnChUp, btnChDown, lblRemoteHint });
            remoteCard.Resize += delegate { LayoutRemoteCard(); };
            LayoutRemoteCard();

            // --- Col 1: Apps & Install ---
            appsCard = new FluentCard { Dock = DockStyle.Fill, Margin = new Padding(0, 0, 12, 0) };
            lblAppsTitle = MakeLabel("应用与安装", FluentTheme.FH2);
            btnRefreshApps = new FluentButton { Text = "刷新应用", IconKind = "refresh" };
            btnRefreshApps.Click += delegate { DoListApps(); };

            appList = new AppListPanel();
            appList.OnLaunch = delegate(string pkg) { DoLaunch(pkg); };
            appList.OnSelect = delegate(string pkg) { tbPkg.Edit.Text = pkg; };

            lblInstallTitle = MakeLabel("安装 APK 到电视", FluentTheme.FH2);
            tbPkg = new FluentTextBox { Placeholder = "应用包名 pkg（点选上方应用自动填入）" };
            btnPickApk = new FluentButton { Text = "选择本地 APK 局域网推送", IconKind = "folder", Kind = BtnKind.Accent };
            btnPickApk.Click += delegate { PickAndPushApk(); };
            btnCancelInstall = new FluentButton { Text = "取消安装", Enabled = false };
            btnCancelInstall.Click += delegate { CancelInstall(); };
            tbUrl = new FluentTextBox { Placeholder = "或粘贴电视可访问的 APK 链接 http(s)://" };
            btnInstallUrl = new FluentButton { Text = "URL 安装" };
            btnInstallUrl.Click += delegate { InstallFromUrl(); };
            installBar = new FluentProgressBar();
            lblInstallStatus = MakeLabel("本地推送在局域网内直连传输，无需上传到公网", FluentTheme.FSmall, FluentTheme.Fg3);

            appsCard.Controls.AddRange(new Control[] { lblAppsTitle, btnRefreshApps, appList, lblInstallTitle, tbPkg, btnPickApk, btnCancelInstall, tbUrl, btnInstallUrl, installBar, lblInstallStatus });
            appsCard.Resize += delegate { LayoutAppsCard(); };
            LayoutAppsCard();

            // --- Col 2: WOL + Logs ---
            rightCard = new FluentCard { Dock = DockStyle.Fill };
            lblWolTitle = MakeLabel("Wake-on-LAN 唤醒", FluentTheme.FH2);
            tbMac = new FluentTextBox { Placeholder = "电视 MAC 地址（如 AA:BB:CC:DD:EE:FF）" };
            btnWake = new FluentButton { Text = "发送唤醒包", IconKind = "power" };
            btnWake.Click += delegate { DoWake(); };
            lblWolNote = MakeLabel("UDP 7778（另发标准端口 9）连发 5 次。关机后冷启动约 20~60 秒上线。", FluentTheme.FSmall, FluentTheme.Fg3);
            lblLogTitle = MakeLabel("运行日志", FluentTheme.FH2);
            btnCopyLog = new FluentButton { Text = "复制", Kind = BtnKind.Subtle, Font = FluentTheme.FSmall };
            btnCopyLog.Click += delegate { try { if (logBox.Text.Length > 0) Clipboard.SetText(logBox.Text); } catch { } };
            btnClearLog = new FluentButton { Text = "清空", Kind = BtnKind.Subtle, Font = FluentTheme.FSmall };
            btnClearLog.Click += delegate { logBox.Clear(); };

            logWrap = new Panel { BackColor = FluentTheme.InputBg, Padding = new Padding(8, 6, 8, 6) };
            logBox = new TextBox
            {
                Multiline = true, ReadOnly = true, BorderStyle = BorderStyle.None,
                ScrollBars = ScrollBars.Vertical, Dock = DockStyle.Fill,
                Font = FluentTheme.FMono, BackColor = FluentTheme.InputBg, ForeColor = FluentTheme.Fg2
            };
            logWrap.Controls.Add(logBox);

            rightCard.Controls.AddRange(new Control[] { lblWolTitle, tbMac, btnWake, lblWolNote, lblLogTitle, btnCopyLog, btnClearLog, logWrap });
            rightCard.Resize += delegate { LayoutRightCard(); };
            LayoutRightCard();

            cols.Controls.Add(remoteCard, 0, 0);
            cols.Controls.Add(appsCard, 1, 0);
            cols.Controls.Add(rightCard, 2, 0);
        }

        private static Label MakeLabel(string text, Font font, Color color = default(Color))
        {
            var l = new Label { Text = text, Font = font, AutoSize = false, BackColor = FluentTheme.CardBg, ForeColor = color == default(Color) ? FluentTheme.Fg : color, TextAlign = ContentAlignment.MiddleLeft };
            return l;
        }

        private FluentButton RoundIconBtn(string icon)
        {
            var b = new FluentButton { IconKind = icon, Radius = 24, Size = new Size(54, 50) };
            return b;
        }

        private FluentButton IconTextBtn(string text, string icon, string keyName, bool hold = false)
        {
            var b = new FluentButton { Text = text, IconKind = icon, Height = 40, Font = FluentTheme.FSmall };
            if (hold)
            {
                b.MouseDown += (s, e) => { if (e.Button == MouseButtons.Left) { holdKey = keyName; DoKey(keyName); holdTimer.Interval = 300; holdTimer.Start(); } };
                b.MouseUp += (s, e) => { holdKey = ""; holdTimer.Stop(); holdTimer.Interval = 130; };
                b.MouseLeave += (s, e) => { holdKey = ""; holdTimer.Stop(); holdTimer.Interval = 130; };
            }
            else
            {
                b.Click += (s, e) => DoKey(keyName);
            }
            return b;
        }

        private void LayoutTitleButtons()
        {
            int w = topBar.Width;
            btnClose.SetBounds(w - 46, 0, 46, 45);
            btnMax.SetBounds(w - 90, 0, 44, 45);
            btnMin.SetBounds(w - 134, 0, 44, 45);
            btnTheme.SetBounds(w - 178, 0, 44, 45);
        }

        private void LayoutConnCard()
        {
            int cw = connCard.Width;
            lblConnTitle.SetBounds(20, 11, 96, 28);
            connPill.SetBounds(122, 12, 108, 26);
            int infoX = 244;
            lblTvInfo.SetBounds(infoX, 13, Math.Max(80, cw - 20 - infoX), 24);
            lblTvInfo.TextAlign = ContentAlignment.MiddleRight;

            int y = 52;
            int modeW = 122, portW = 74, ipW = Math.Min(250, Math.Max(150, (cw - 40) / 3 - 4));
            tbIp.SetBounds(20, y, ipW, 36);
            tbPort.SetBounds(20 + ipW + 8, y, portW, 36);
            btnMode.SetBounds(20 + ipW + 8 + portW + 8, y, modeW, 36);

            btnConnect.SetBounds(cw - 132, y, 112, 36);
            btnPing.SetBounds(cw - 230, y, 88, 36);
            btnDiscover.SetBounds(cw - 358, y, 118, 36);
        }

        private void LayoutRemoteCard()
        {
            int w = remoteCard.Width, h = remoteCard.Height;
            lblRemoteTitle.SetBounds(20, 14, w - 40, 28);
            lblRemoteSub.SetBounds(20, 42, w - 40, 20);

            lblRemoteHint.SetBounds(20, h - 32, w - 40, 22);
            lblRemoteHint.TextAlign = ContentAlignment.MiddleCenter;

            int gap = 8, bx = 20, bw = Math.Max(90, (w - 40 - gap) / 2);
            int gridY = h - 40 - 100;
            btnVolUp.SetBounds(bx, gridY, bw, 44);
            btnVolDown.SetBounds(bx + bw + gap, gridY, bw, 44);
            btnChUp.SetBounds(bx, gridY + 50, bw, 44);
            btnChDown.SetBounds(bx + bw + gap, gridY + 50, bw, 44);

            // Row of mute + power aligned with the 2-column grid below
            int mpY = gridY - 50;
            btnMute.SetBounds(bx, mpY, bw, 42);
            btnPower.SetBounds(bx + bw + gap, mpY, bw, 42);
            btnPower.Font = FluentTheme.FSmall;

            // Row of back / home / menu in 3 columns above
            int f3Y = mpY - 50;
            int fw3 = Math.Max(60, (w - 40 - 2 * gap) / 3);
            btnBack.SetBounds(bx, f3Y, fw3, 42);
            btnHome.SetBounds(bx + fw3 + gap, f3Y, fw3, 42);
            btnMenu.SetBounds(bx + (fw3 + gap) * 2, f3Y, w - 20 - (bx + (fw3 + gap) * 2), 42);

            // D-pad centered in remaining space between subtitle and 3-button row
            int availTop = 68, availBottom = f3Y - 8;
            int padH = Math.Max(140, Math.Min(196, availBottom - availTop));
            int padW = 210;
            int padY = availTop + Math.Max(0, (availBottom - availTop - padH) / 2);
            padPanel.SetBounds((w - padW) / 2, padY, padW, padH);
            int dy = Math.Max(0, (padH - 154) / 2);
            int pcx = padW / 2;
            btnUp.SetBounds(pcx - 27, dy, 54, 48);
            btnLeft.SetBounds(pcx - 72, dy + 50, 54, 48);
            btnOk.SetBounds(pcx - 31, dy + 44, 62, 62);
            btnRight.SetBounds(pcx + 18, dy + 50, 54, 48);
            btnDown.SetBounds(pcx - 27, dy + 104, 54, 48);
        }

        private void LayoutAppsCard()
        {
            int w = appsCard.Width, h = appsCard.Height;
            lblAppsTitle.SetBounds(20, 13, w - 170, 28);
            btnRefreshApps.SetBounds(w - 126, 11, 106, 34);

            int installH = 236;
            int listH = Math.Max(110, h - installH - 52);
            appList.SetBounds(20, 52, w - 40, listH);

            int y = 52 + listH + 12;
            lblInstallTitle.SetBounds(20, y, w - 40, 26);
            tbPkg.SetBounds(20, y + 30, w - 40, 34);
            int cancelW = 88;
            int pickW = Math.Max(120, w - 40 - cancelW - 8);
            btnPickApk.SetBounds(20, y + 70, pickW, 36);
            btnCancelInstall.SetBounds(20 + pickW + 8, y + 70, cancelW, 36);
            int urlBtnW = 88;
            int urlBoxW = Math.Max(80, w - 40 - urlBtnW - 8);
            tbUrl.SetBounds(20, y + 112, urlBoxW, 34);
            btnInstallUrl.SetBounds(20 + urlBoxW + 8, y + 112, urlBtnW, 34);
            installBar.SetBounds(20, y + 154, w - 40, 4);
            lblInstallStatus.SetBounds(20, y + 163, w - 40, 32);
        }

        private void LayoutRightCard()
        {
            int w = rightCard.Width, h = rightCard.Height;
            lblWolTitle.SetBounds(20, 13, w - 40, 26);
            tbMac.SetBounds(20, 44, w - 40, 34);
            btnWake.SetBounds(20, 86, w - 40, 36);
            lblWolNote.SetBounds(20, 128, w - 40, 54);

            int logTitleY = 192;
            lblLogTitle.SetBounds(20, logTitleY, 100, 26);
            btnClearLog.SetBounds(w - 66, logTitleY - 1, 46, 28);
            btnCopyLog.SetBounds(w - 118, logTitleY - 1, 48, 28);
            logWrap.SetBounds(20, logTitleY + 34, w - 40, Math.Max(60, h - (logTitleY + 34) - 20));
        }

        // ---------------- Theme ----------------
        public void ApplyThemeAll()
        {
            BackColor = FluentTheme.Bg;
            topBar.BackColor = FluentTheme.Bg;
            topBar.Invalidate();
            foreach (Control c in new Control[] { lblBrand, lblVer, lblConnTitle, lblTvInfo, lblRemoteTitle, lblRemoteSub, lblRemoteHint, lblAppsTitle, lblInstallTitle, lblInstallStatus, lblWolTitle, lblWolNote, lblLogTitle })
            {
                bool isSmall = c == lblVer || c == lblTvInfo || c == lblRemoteSub || c == lblRemoteHint || c == lblWolNote || c == lblInstallStatus;
                c.ForeColor = isSmall ? FluentTheme.Fg2 : FluentTheme.Fg;
                c.Font = isSmall ? FluentTheme.FSmall : c.Font;
                c.BackColor = (c == lblBrand || c == lblVer) ? FluentTheme.Bg : FluentTheme.CardBg;
                c.Invalidate();
            }
            lblTvInfo.Font = FluentTheme.FSmall;
            lblInstallStatus.Font = FluentTheme.FSmall;
            lblWolNote.Font = FluentTheme.FSmall;

            foreach (Control card in new Control[] { connCard, remoteCard, appsCard, rightCard })
            {
                card.BackColor = FluentTheme.CardBg;
                card.Invalidate();
            }
            foreach (Control c in new Control[] { btnTheme, btnMin, btnMax, btnClose }) c.Invalidate();
            padPanel.BackColor = FluentTheme.CardBg;
            foreach (FluentTextBox tb in new[] { tbIp, tbPort, tbPkg, tbUrl, tbMac }) tb.ApplyThemeColors();
            foreach (Control c in connCard.Controls) c.Invalidate();
            foreach (Control c in remoteCard.Controls) c.Invalidate();
            foreach (Control c in appsCard.Controls) c.Invalidate();
            foreach (Control c in rightCard.Controls) c.Invalidate();

            appList.ApplyTheme();
            logBox.BackColor = FluentTheme.InputBg;
            logBox.ForeColor = FluentTheme.Fg2;
            logWrap.BackColor = FluentTheme.InputBg;
            searchList.BackColor = FluentTheme.CardBg;
            searchList.ForeColor = FluentTheme.Fg;
            searchDrop.BackColor = FluentTheme.CardBg;

            connPill.Invalidate();
            btnTheme.IconKind = FluentTheme.Dark ? "sun" : "moon";
            UpdateImmersiveDark();

            // Resize label fonts to apply clean fonts
            lblConnTitle.Font = FluentTheme.FH2; lblRemoteTitle.Font = FluentTheme.FH2;
            lblAppsTitle.Font = FluentTheme.FH2; lblInstallTitle.Font = FluentTheme.FH2; lblWolTitle.Font = FluentTheme.FH2; lblLogTitle.Font = FluentTheme.FH2;
            Invalidate(true);
        }

        private void UpdateImmersiveDark()
        {
            try
            {
                int val = FluentTheme.Dark ? 1 : 0;
                DwmSetWindowAttribute(Handle, 20, ref val, 4);
                int round = 2;
                DwmSetWindowAttribute(Handle, 33, ref round, 4);
            }
            catch { }
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            UpdateImmersiveDark();
        }

        // ---------------- Window borderless behaviors ----------------
        private void ToggleMax()
        {
            WindowState = WindowState == FormWindowState.Maximized ? FormWindowState.Normal : FormWindowState.Maximized;
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WM_GETMINMAXINFO)
            {
                MINMAXINFO mmi = (MINMAXINFO)Marshal.PtrToStructure(m.LParam, typeof(MINMAXINFO));
                var wa = Screen.FromHandle(Handle).WorkingArea;
                mmi.ptMaxPosition = new POINT(wa.Left, wa.Top);
                mmi.ptMaxSize = new POINT(wa.Width, wa.Height);
                Marshal.StructureToPtr(mmi, m.LParam, true);
                m.Result = IntPtr.Zero;
                return;
            }
            if (m.Msg == WM_NCHITTEST && WindowState != FormWindowState.Maximized)
            {
                base.WndProc(ref m);
                if (m.Result.ToInt32() != HTCLIENT) return;
                long lp = m.LParam.ToInt64();
                int sx = (short)(lp & 0xFFFF), sy = (short)((lp >> 16) & 0xFFFF);
                Point pt = PointToClient(new Point(sx, sy));

                Control child = GetChildAtPoint(pt);
                if (child != null) { m.Result = new IntPtr(HTCLIENT); return; }

                const int border = 6;
                bool l = pt.X < border, r = pt.X >= Width - border, t = pt.Y < border, b = pt.Y >= Height - border;
                if (t && l) { m.Result = new IntPtr(13); return; }
                if (t && r) { m.Result = new IntPtr(14); return; }
                if (b && l) { m.Result = new IntPtr(16); return; }
                if (b && r) { m.Result = new IntPtr(17); return; }
                if (l) { m.Result = new IntPtr(10); return; }
                if (r) { m.Result = new IntPtr(11); return; }
                if (t) { m.Result = new IntPtr(12); return; }
                if (b) { m.Result = new IntPtr(15); return; }

                if (pt.Y < topBar.Height)
                {
                    m.Result = new IntPtr(HTCAPTION);
                    return;
                }
            }
            base.WndProc(ref m);
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            if (keyData == Keys.Escape && WindowState == FormWindowState.Maximized) { }
            // Keyboard remote when not typing in a text box
            Control active = ActiveControl;
            bool typing = active is TextBox || (active != null && active is Panel && active.ContainsFocus && active.Controls.OfType<TextBox>().Any(t => t.Focused));
            if (!typing)
            {
                switch (keyData)
                {
                    case Keys.Up: DoKey("up"); return true;
                    case Keys.Down: DoKey("down"); return true;
                    case Keys.Left: DoKey("left"); return true;
                    case Keys.Right: DoKey("right"); return true;
                    case Keys.Back: DoKey("back"); return true;
                    case Keys.F5: DoListApps(); return true;
                }
            }
            return base.ProcessCmdKey(ref msg, keyData);
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            stopping = true;
            CancelInstall();
            if (wolCts != null) try { wolCts.Cancel(); } catch { }
            if (apkServer != null) try { apkServer.Stop(); } catch { }
            if (client != null) try { client.Close(); } catch { }
            workSignal.Set();
            base.OnFormClosing(e);
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            Log("T-Cast 电视助手已启动 · 原生 Fluent 界面（零 WebView / Electron，不依赖额外运行时）");
            Log("提示：先点「搜索电视」或直接输入电视 IP，再点「连接电视」。");

            if (previewMode)
            {
                // Offline UI preview only (--demo-shot)
                connPill.Text = "离线预览";
                tbIp.Edit.Text = "192.0.2.100";
                tbMac.Edit.Text = "AA:BB:CC:DD:EE:FF";
                appList.Packages.AddRange(new[] {
                    "com.tcl.tcast", "org.videolan.vlc", "com.androidfung.drminfo",
                    "com.example.mediaplayer", "com.example.settings"
                });
                appList.SelectedPkg = "org.videolan.vlc";
                tbPkg.Edit.Text = "org.videolan.vlc";
                appList.Invalidate();
                Log("[离线预览] 当前为界面验收截图模式，未连接真实电视。");

                System.Windows.Forms.Timer t = new System.Windows.Forms.Timer { Interval = 850 };
                t.Tick += (s, ev) =>
                {
                    t.Stop();
                    string outPath = previewPath ?? "preview_win.png";
                    TopMost = true;
                    Activate();
                    BringToFront();
                    Refresh();
                    Application.DoEvents();
                    System.Threading.Thread.Sleep(180);
                    Refresh();
                    Application.DoEvents();
                    Rectangle bounds = RectangleToScreen(new Rectangle(0, 0, Width, Height));
                    using (var bmp = new Bitmap(bounds.Width, bounds.Height))
                    {
                        using (Graphics g = Graphics.FromImage(bmp))
                            g.CopyFromScreen(bounds.Location, Point.Empty, bounds.Size);
                        bmp.Save(outPath, ImageFormat.Png);
                    }
                    TopMost = false;
                    File.WriteAllText(outPath + ".done", "ok");
                    Application.Exit();
                };
                t.Start();
            }
        }

        public string previewPath;

        // ---------------- Worker queue ----------------
        private void WorkerLoop()
        {
            while (!stopping)
            {
                Action job;
                if (workQ.TryDequeue(out job))
                {
                    try { job(); }
                    catch (Exception ex)
                    {
                        Log("操作异常: " + ex.Message);
                    }
                }
                else workSignal.WaitOne(250);
            }
        }

        private void Enqueue(Action a)
        {
            if (stopping) return;
            workQ.Enqueue(a);
            workSignal.Set();
        }

        private void Ui(Action a)
        {
            if (IsDisposed || !IsHandleCreated) return;
            try { BeginInvoke(a); } catch { }
        }

        private void Log(string msg)
        {
            if (IsDisposed) return;
            Ui(delegate
            {
                string line = "[" + DateTime.Now.ToString("HH:mm:ss") + "] " + msg + "\r\n";
                logBox.AppendText(line);
                // cap log length
                if (logBox.TextLength > 60000) logBox.Text = logBox.Text.Substring(30000);
                logBox.SelectionStart = logBox.TextLength;
                logBox.ScrollToCaret();
            });
        }

        private void SetConnUi(bool connected, string pillText, Color dot, string info)
        {
            Ui(delegate
            {
                uiConnected = connected;
                connPill.DotColor = dot;
                connPill.Text = pillText;
                connPill.Invalidate();
                btnConnect.Text = connected ? "断开连接" : "连接电视";
                btnConnect.Kind = connected ? BtnKind.Normal : BtnKind.Accent;
                btnConnect.IconKind = connected ? "close" : "link";
                btnConnect.Invalidate();
                if (!string.IsNullOrEmpty(info)) lblTvInfo.Text = info;
            });
        }

        // ---------------- Connection actions ----------------
        private string SelectedMode()
        {
            string t = btnMode.Text;
            if (t.Contains("明文")) return "plaintext";
            if (t.Contains("加密")) return "encrypted";
            return "auto";
        }

        private void CycleMode()
        {
            string cur = SelectedMode();
            if (cur == "auto") btnMode.Text = "模式: 明文";
            else if (cur == "plaintext") btnMode.Text = "模式: 加密";
            else btnMode.Text = "模式: 自动";
        }

        private void ToggleConnect()
        {
            if (uiConnected)
            {
                Enqueue(delegate
                {
                    try { if (client != null) client.Close(); } catch { }
                    Log("已断开与电视的连接。");
                    SetConnUi(false, "未连接", FluentTheme.Fg3, "连接已断开");
                });
                return;
            }

            string host = tbIp.Edit.Text.Trim();
            int port;
            if (host.Length == 0 || !int.TryParse(tbPort.Edit.Text.Trim(), out port) || port <= 0 || port > 65535)
            {
                Log("请输入有效的电视 IP 和端口号（默认 6553）。");
                lblTvInfo.Text = "请填写有效的电视 IP 地址";
                return;
            }
            string mode = SelectedMode();
            currentHost = host;
            btnConnect.Enabled = false;
            SetConnUi(false, "连接中…", FluentTheme.Orange, "正在连接 " + host + ":" + port + " …");
            Log("正在连接 " + host + ":" + port + "（模式 " + mode + "）…");

            Enqueue(delegate
            {
                TCastClient c = null;
                try
                {
                    c = new TCastClient(host, port, mode, "T-Cast");
                    c.Connect();
                    client = c;
                    // extract safe non-sensitive info only (never log SN / serial numbers)
                    string sw = c.TvInfo.ContainsKey("software_version") ? c.TvInfo["software_version"] : "";
                    string tt = c.TvInfo.ContainsKey("tv_type") ? c.TvInfo["tv_type"] : "";
                    string mac = c.TvInfo.ContainsKey("mac") ? c.TvInfo["mac"] : "";
                    string info = "已连接 " + host + (sw.Length > 0 ? " · 版本 " + sw : "") + (tt.Length > 0 ? " · " + tt : "");
                    string encLabel = c.Encrypted ? "已连接 · AES 加密" : "已连接 · 明文";
                    Log("连接成功（会话加密=" + (c.Encrypted ? "AES-128-CBC" : "明文") + "）" + (tt.Length > 0 ? " 机型:" + tt : "") + (sw.Length > 0 ? " 系统版本:" + sw : ""));
                    Ui(delegate { if (tbMac.Edit.Text.Trim().Length == 0 && mac.Length > 0) tbMac.Edit.Text = mac; });
                    SetConnUi(true, encLabel, FluentTheme.Green, info);
                    Ui(delegate { btnConnect.Enabled = true; });
                }
                catch (Exception ex)
                {
                    if (c != null) c.Close();
                    Log("连接失败: " + ex.Message);
                    SetConnUi(false, "未连接", FluentTheme.Fg3, "连接失败，请检查 IP、网络或加密模式");
                    Ui(delegate { btnConnect.Enabled = true; });
                }
            });
        }

        private void StartDiscover()
        {
            if (btnDiscover.Enabled == false) return;
            btnDiscover.Enabled = false;
            Log("正在通过 UDP 6537 搜索局域网内的 TCL / 雷鸟电视…");
            foundDevices.Clear();
            searchList.Items.Clear();

            Enqueue(delegate
            {
                var list = new List<DiscoveredDevice>();
                try
                {
                    list = TCastClient.Discover(4.5, "T-Cast", delegate(DiscoveredDevice d)
                    {
                        lock (list) { if (!list.Any(x => x.Ip == d.Ip)) list.Add(d); }
                        Ui(delegate
                        {
                            lock (list)
                            {
                                foundDevices = new List<DiscoveredDevice>(list);
                                RefreshSearchList(list);
                            }
                        });
                    });
                }
                catch (Exception ex) { Log("搜索异常: " + ex.Message); }

                var finalList = list.GroupBy(x => x.Ip).Select(g => g.First()).OrderBy(x => x.Ip).ToList();
                Ui(delegate
                {
                    foundDevices = finalList;
                    RefreshSearchList(finalList);
                    btnDiscover.Enabled = true;
                    Log("局域网搜索完成：发现 " + finalList.Count + " 台 T-Cast 电视。" + (finalList.Count > 0 ? " 已在下拉列表中列出，点击即可填入。" : ""));
                    if (finalList.Count > 0)
                    {
                        searchDrop.Visible = true;
                        searchDrop.BringToFront();
                        if (tbIp.Edit.Text.Trim().Length == 0) tbIp.Edit.Text = finalList[0].Ip;
                        if (tbMac.Edit.Text.Trim().Length == 0 && !string.IsNullOrEmpty(finalList[0].Mac)) tbMac.Edit.Text = finalList[0].Mac;
                    }
                });
            });
        }

        private void RefreshSearchList(List<DiscoveredDevice> items)
        {
            searchList.Items.Clear();
            foreach (var d in items) searchList.Items.Add(d);
            if (items.Count > 0)
            {
                searchDrop.Height = Math.Min(180, items.Count * 26 + 10);
                searchDrop.Visible = true;
            }
        }

        private void DoPing()
        {
            if (!uiConnected) { Log("心跳测试：当前未连接电视。"); return; }
            Enqueue(delegate
            {
                try { string r = client.Ping(); Log("心跳正常，电视回应: " + r); }
                catch (Exception ex) { Log("心跳失败: " + ex.Message); }
            });
        }

        private void DoKey(string key)
        {
            if (!uiConnected)
            {
                Log("未连接电视，按键 [" + key + "] 未发送。请先点击「连接电视」。");
                return;
            }
            Enqueue(delegate
            {
                try { client.SendKeyFast(key); }
                catch (Exception ex)
                {
                    Log("按键发送失败: " + ex.Message);
                    SetConnUi(false, "未连接", FluentTheme.Fg3, "连接已中断");
                }
            });
        }

        private void DoListApps()
        {
            if (!uiConnected) { Log("请先连接电视，再刷新应用列表。"); return; }
            Log("正在请求电视应用列表 (223>>GET)…");
            btnRefreshApps.Enabled = false;
            Enqueue(delegate
            {
                try
                {
                    var msgs = client.ListApps();
                    string raw = string.Join("\n", msgs.ToArray());
                    // Extract plausible Android package names from reply
                    var matches = Regex.Matches(raw, @"[a-zA-Z][a-zA-Z0-9_]*(?:\.[a-zA-Z][a-zA-Z0-9_]*)+");
                    var pkgs = new List<string>();
                    foreach (Match m in matches)
                    {
                        string p = m.Value;
                        if (p.StartsWith("android.intent") || p.StartsWith("android.category") || p.Contains("MagiConnect")) continue;
                        if (!pkgs.Contains(p)) pkgs.Add(p);
                    }
                    pkgs.Sort();
                    Ui(delegate
                    {
                        appList.Packages.Clear();
                        appList.Packages.AddRange(pkgs);
                        appList.Invalidate();
                        btnRefreshApps.Enabled = true;
                    });
                    Log("应用列表返回 " + msgs.Count + " 条消息，识别出 " + pkgs.Count + " 个应用包名。" + (pkgs.Count == 0 && raw.Length > 0 ? " 原始回执已记录。" : ""));
                    if (pkgs.Count == 0 && raw.Length > 0) Log("原始回执摘要: " + (raw.Length > 300 ? raw.Substring(0, 300) + "…" : raw));
                }
                catch (Exception ex)
                {
                    Log("获取应用列表失败: " + ex.Message);
                    Ui(delegate { btnRefreshApps.Enabled = true; });
                }
            });
        }

        private void DoLaunch(string pkg)
        {
            if (!uiConnected) { Log("请先连接电视，再启动应用。"); return; }
            Log("正在启动应用: " + pkg);
            Enqueue(delegate
            {
                try
                {
                    var r = client.LaunchApp(pkg);
                    Log("启动指令已发送" + (r.Count > 0 ? "，电视回执: " + string.Join("; ", r.ToArray()) : "（无额外回执）"));
                }
                catch (Exception ex) { Log("启动应用失败: " + ex.Message); }
            });
        }

        private void DoWake()
        {
            string mac = tbMac.Edit.Text.Trim();
            try { TCastClient.ParseMac(mac); } catch { Log("请填写正确的电视 MAC 地址（12 位十六进制，冒号分隔）。"); return; }
            Log("正在向 " + mac + " 发送 Wake-on-LAN 魔术包（UDP 9 与 7778）…");
            btnWake.Enabled = false;
            wolCts = new CancellationTokenSource();
            Enqueue(delegate
            {
                try
                {
                    int n = TCastClient.WakeOnLan(mac, "255.255.255.255", 7778, 5, wolCts.Token);
                    Log("已发送 " + n + " 个唤醒包。若电视已关机，冷启动约需 20~60 秒后 TCP 6553 端口才会就绪。");
                }
                catch (OperationCanceledException) { Log("唤醒已取消。"); }
                catch (Exception ex) { Log("发送唤醒包失败: " + ex.Message); }
                Ui(delegate { btnWake.Enabled = true; });
            });
        }

        // ---------------- APK install ----------------
        private void PickAndPushApk()
        {
            if (!uiConnected) { Log("请先连接电视，再推送安装 APK。"); return; }
            string pkg = tbPkg.Edit.Text.Trim();
            using (var dlg = new OpenFileDialog { Title = "选择要推送到电视的 APK 安装包", Filter = "Android 安装包 (*.apk)|*.apk|所有文件 (*.*)|*.*" })
            {
                if (dlg.ShowDialog(this) != DialogResult.OK) return;
                string path = dlg.FileName;
                if (pkg.Length == 0)
                    pkg = InputDialog.Show(this, "确认应用包名", "请输入该 APK 在电视上显示的包名（电视按包名回传安装进度）：\n形如 com.example.app，可在 APK 信息工具中查看。");
                if (pkg.Length == 0) { Log("未提供包名，已取消安装。"); return; }
                StartInstallLocal(path, pkg);
            }
        }

        private void InstallFromUrl()
        {
            if (!uiConnected) { Log("请先连接电视，再安装 APK。"); return; }
            string url = tbUrl.Edit.Text.Trim();
            string pkg = tbPkg.Edit.Text.Trim();
            if (pkg.Length == 0)
                pkg = InputDialog.Show(this, "确认应用包名", "请输入该 APK 的包名（用于匹配电视回传的安装进度）：\n形如 com.example.app");
            if (url.Length == 0 || pkg.Length == 0) { Log("请填写包名和有效的 http(s):// 安装包链接。"); return; }
            StartInstallCommon(delegate(string u, string p, Action<string, int> prog, CancellationToken tok)
            {
                client.InstallApk(u, p, "App", "1", "10", 300, prog, tok);
            }, url, pkg);
        }

        private void StartInstallLocal(string path, string pkg)
        {
            FileInfo fi = new FileInfo(path);
            string sizeMb = (fi.Length / (1024.0 * 1024.0)).ToString("0.00");
            Log("已选择本地 APK: " + fi.Name + "（" + sizeMb + " MB）→ 准备在本机开启临时局域网 HTTP 传输…");
            StartInstallCommon(delegate(string u, string p, Action<string, int> prog, CancellationToken tok)
            {
                client.InstallApk(u, p, fi.Name, "1", sizeMb, 300, prog, tok);
            }, path, pkg, true);
        }

        private void StartInstallCommon(Action<string, string, Action<string, int>, CancellationToken> run, string urlOrPath, string pkg, bool local = false)
        {
            CancelInstall();
            btnCancelInstall.Enabled = true;
            installBar.Value = 0;
            lblInstallStatus.Text = "安装请求准备中…";
            installCts = new CancellationTokenSource();
            CancellationToken tok = installCts.Token;

            string targetUrl = urlOrPath;
            if (local)
            {
                try
                {
                    apkServer = new LocalApkServer();
                    apkServer.OnLog = delegate(string s) { Log("[LAN传输] " + s); };
                    apkServer.Start(urlOrPath, currentHost);
                    targetUrl = apkServer.Url;
                    Log("局域网传输服务已就绪：" + targetUrl);
                }
                catch (Exception ex)
                {
                    Log("开启本地传输失败: " + ex.Message);
                    btnCancelInstall.Enabled = false;
                    return;
                }
            }

            Log("发送安装指令 (223>>INSTALL) → 包名 " + pkg);
            Enqueue(delegate
            {
                Action<string, int> prog = delegate(string stage, int pct)
                {
                    if (tok.IsCancellationRequested) return;
                    Ui(delegate
                    {
                        if (pct >= 0) installBar.Value = pct;
                        if (stage == "downloading") lblInstallStatus.Text = "电视正在下载安装包… " + pct + "%";
                        else if (stage == "installing") lblInstallStatus.Text = "电视正在安装中（如电视弹出确认框，请用电视遥控器点确认）…";
                        else if (stage == "installing_confirm_hint") Log("电视开始安装。若电视屏幕出现安装确认提示，请在电视上点击确认。");
                        else if (stage == "installed") lblInstallStatus.Text = "安装完成！";
                        else if (stage.StartsWith("status:")) lblInstallStatus.Text = "电视状态: " + stage.Substring(7);
                    });
                    if (stage == "downloading") Log("电视下载进度: " + pct + "%");
                };
                try
                {
                    run(targetUrl, pkg, prog, tok);
                    Log("APK 安装成功完成（包名 " + pkg + "）！");
                    Ui(delegate { installBar.Value = 100; lblInstallStatus.Text = "安装成功完成！"; });
                }
                catch (OperationCanceledException)
                {
                    Log("安装已被用户取消。");
                    Ui(delegate { lblInstallStatus.Text = "已取消安装"; });
                }
                catch (Exception ex)
                {
                    Log("安装失败: " + ex.Message);
                    Ui(delegate { lblInstallStatus.Text = "安装失败: " + ex.Message; });
                }
                Ui(delegate
                {
                    btnCancelInstall.Enabled = false;
                    if (apkServer != null) { apkServer.Stop(); apkServer = null; }
                });
            });
        }

        private void CancelInstall()
        {
            if (installCts != null) { try { installCts.Cancel(); } catch { } }
            if (apkServer != null) { try { apkServer.Stop(); } catch { } }
            btnCancelInstall.Enabled = false;
        }
    }
}
