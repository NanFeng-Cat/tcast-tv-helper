using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace TCastGui
{
    public static class FluentTheme
    {
        public static bool Dark = true;

        public static Color Bg { get { return Dark ? Color.FromArgb(32, 32, 32) : Color.FromArgb(243, 243, 243); } }
        public static Color CardBg { get { return Dark ? Color.FromArgb(43, 43, 43) : Color.FromArgb(255, 255, 255); } }
        public static Color CardAltBg { get { return Dark ? Color.FromArgb(54, 54, 54) : Color.FromArgb(247, 249, 252); } }
        public static Color CardBorder { get { return Dark ? Color.FromArgb(66, 66, 66) : Color.FromArgb(224, 224, 224); } }

        public static Color CtrlBg { get { return Dark ? Color.FromArgb(56, 56, 56) : Color.FromArgb(254, 254, 254); } }
        public static Color CtrlHover { get { return Dark ? Color.FromArgb(66, 66, 66) : Color.FromArgb(244, 248, 253); } }
        public static Color CtrlPress { get { return Dark ? Color.FromArgb(48, 48, 48) : Color.FromArgb(235, 242, 250); } }
        public static Color CtrlBorder { get { return Dark ? Color.FromArgb(82, 82, 82) : Color.FromArgb(205, 205, 205); } }
        public static Color CtrlBottomBorder { get { return Dark ? Color.FromArgb(34, 34, 34) : Color.FromArgb(190, 190, 190); } }

        public static Color InputBg { get { return Dark ? Color.FromArgb(50, 50, 50) : Color.FromArgb(255, 255, 255); } }
        public static Color AccentFill { get { return Dark ? Color.FromArgb(76, 194, 255) : Color.FromArgb(0, 103, 192); } }
        public static Color AccentHover { get { return Dark ? Color.FromArgb(98, 204, 255) : Color.FromArgb(25, 117, 200); } }
        public static Color AccentPress { get { return Dark ? Color.FromArgb(54, 166, 225) : Color.FromArgb(22, 97, 171); } }
        public static Color OnAccent { get { return Dark ? Color.FromArgb(20, 30, 40) : Color.FromArgb(255, 255, 255); } }

        public static Color Fg { get { return Dark ? Color.FromArgb(255, 255, 255) : Color.FromArgb(26, 26, 26); } }
        public static Color Fg2 { get { return Dark ? Color.FromArgb(200, 200, 200) : Color.FromArgb(93, 93, 93); } }
        public static Color Fg3 { get { return Dark ? Color.FromArgb(152, 152, 152) : Color.FromArgb(118, 118, 118); } }
        public static Color Green { get { return Dark ? Color.FromArgb(108, 203, 95) : Color.FromArgb(15, 123, 15); } }
        public static Color Orange { get { return Dark ? Color.FromArgb(252, 225, 0) : Color.FromArgb(157, 93, 0); } }

        public static Font FTitle { get { return new Font("Microsoft YaHei UI", 15f, FontStyle.Bold); } }
        public static Font FH2 { get { return new Font("Microsoft YaHei UI", 11f, FontStyle.Bold); } }
        public static Font FBody { get { return new Font("Microsoft YaHei UI", 9.5f, FontStyle.Regular); } }
        public static Font FSmall { get { return new Font("Microsoft YaHei UI", 8.5f, FontStyle.Regular); } }
        public static Font FBold { get { return new Font("Microsoft YaHei UI", 9.5f, FontStyle.Bold); } }
        public static Font FMono { get { return new Font("Consolas", 9f, FontStyle.Regular); } }
    }

    public static class Gfx
    {
        public static GraphicsPath RoundRect(RectangleF r, float radius)
        {
            var p = new GraphicsPath();
            float d = Math.Min(radius * 2f, Math.Min(r.Width, r.Height));
            if (d < 1f) { p.AddRectangle(r); p.CloseFigure(); return p; }
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }

        public static void FillRound(Graphics g, RectangleF r, float radius, Color c)
        {
            var old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var path = RoundRect(r, radius))
            using (var b = new SolidBrush(c)) g.FillPath(b, path);
            g.SmoothingMode = old;
        }

        public static void DrawRound(Graphics g, RectangleF r, float radius, Color c, float w = 1f)
        {
            var old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var path = RoundRect(r, radius))
            using (var pen = new Pen(c, w)) g.DrawPath(pen, path);
            g.SmoothingMode = old;
        }

        public static Color Mix(Color a, Color b, float t)
        {
            t = Math.Max(0f, Math.Min(1f, t));
            return Color.FromArgb(
                (int)(a.A + (b.A - a.A) * t),
                (int)(a.R + (b.R - a.R) * t),
                (int)(a.G + (b.G - a.G) * t),
                (int)(a.B + (b.B - a.B) * t));
        }
    }

    public static class FluentIcons
    {
        public static void Draw(Graphics g, string kind, RectangleF box, Color color)
        {
            if (string.IsNullOrEmpty(kind)) return;
            var old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var pen = new Pen(color, Math.Max(1.5f, box.Width * 0.085f)))
            {
                pen.LineJoin = LineJoin.Round;
                pen.StartCap = LineCap.Round;
                pen.EndCap = LineCap.Round;
                float x = box.X, y = box.Y, w = box.Width, h = box.Height;
                Func<float, float, PointF> P = delegate(float fx, float fy) { return new PointF(x + w * fx, y + h * fy); };

                switch (kind)
                {
                    case "search":
                        g.DrawEllipse(pen, x + w * 0.16f, y + h * 0.14f, w * 0.50f, h * 0.50f);
                        g.DrawLine(pen, P(0.60f, 0.60f), P(0.84f, 0.85f));
                        break;
                    case "refresh":
                        g.DrawArc(pen, x + w * 0.18f, y + h * 0.18f, w * 0.64f, h * 0.64f, -70, 250);
                        g.DrawLine(pen, P(0.78f, 0.14f), P(0.79f, 0.36f));
                        g.DrawLine(pen, P(0.58f, 0.34f), P(0.79f, 0.36f));
                        break;
                    case "power":
                        g.DrawArc(pen, x + w * 0.20f, y + h * 0.22f, w * 0.60f, h * 0.62f, -50, 280);
                        g.DrawLine(pen, P(0.5f, 0.12f), P(0.5f, 0.50f));
                        break;
                    case "folder":
                        using (var p = new GraphicsPath())
                        {
                            p.AddLines(new[] { P(0.12f, 0.25f), P(0.40f, 0.25f), P(0.48f, 0.35f), P(0.88f, 0.35f), P(0.88f, 0.80f), P(0.12f, 0.80f) });
                            p.CloseFigure();
                            g.DrawPath(pen, p);
                        }
                        break;
                    case "link":
                        g.DrawArc(pen, x + w * 0.12f, y + h * 0.34f, w * 0.50f, h * 0.34f, 135, 220);
                        g.DrawArc(pen, x + w * 0.38f, y + h * 0.32f, w * 0.50f, h * 0.34f, -45, 220);
                        break;
                    case "send":
                        g.DrawLines(pen, new[] { P(0.12f, 0.50f), P(0.88f, 0.15f), P(0.62f, 0.86f), P(0.44f, 0.56f) });
                        g.DrawLine(pen, P(0.44f, 0.56f), P(0.88f, 0.15f));
                        break;
                    case "sun":
                        g.DrawEllipse(pen, x + w * 0.32f, y + h * 0.32f, w * 0.36f, h * 0.36f);
                        for (int i = 0; i < 8; i++)
                        {
                            double a = i * Math.PI / 4;
                            PointF p1 = new PointF((float)(x + w * (0.5 + 0.30 * Math.Cos(a))), (float)(y + h * (0.5 + 0.30 * Math.Sin(a))));
                            PointF p2 = new PointF((float)(x + w * (0.5 + 0.42 * Math.Cos(a))), (float)(y + h * (0.5 + 0.42 * Math.Sin(a))));
                            g.DrawLine(pen, p1, p2);
                        }
                        break;
                    case "moon":
                        g.DrawArc(pen, x + w * 0.18f, y + h * 0.15f, w * 0.66f, h * 0.70f, 100, 230);
                        g.DrawArc(pen, x + w * 0.34f, y + h * 0.08f, w * 0.56f, h * 0.66f, 125, 175);
                        break;
                    case "up": g.DrawLines(pen, new[] { P(0.22f, 0.62f), P(0.5f, 0.34f), P(0.78f, 0.62f) }); break;
                    case "down": g.DrawLines(pen, new[] { P(0.22f, 0.38f), P(0.5f, 0.66f), P(0.78f, 0.38f) }); break;
                    case "left": g.DrawLines(pen, new[] { P(0.62f, 0.22f), P(0.34f, 0.5f), P(0.62f, 0.78f) }); break;
                    case "right": g.DrawLines(pen, new[] { P(0.38f, 0.22f), P(0.66f, 0.5f), P(0.38f, 0.78f) }); break;
                    case "back":
                        g.DrawLines(pen, new[] { P(0.56f, 0.20f), P(0.26f, 0.50f), P(0.56f, 0.80f) });
                        g.DrawLine(pen, P(0.28f, 0.50f), P(0.84f, 0.50f));
                        break;
                    case "home":
                        g.DrawLines(pen, new[] { P(0.14f, 0.48f), P(0.5f, 0.18f), P(0.86f, 0.48f) });
                        g.DrawRectangle(pen, x + w * 0.26f, y + h * 0.45f, w * 0.48f, h * 0.37f);
                        break;
                    case "menu":
                        g.DrawLine(pen, P(0.2f, 0.28f), P(0.8f, 0.28f));
                        g.DrawLine(pen, P(0.2f, 0.5f), P(0.8f, 0.5f));
                        g.DrawLine(pen, P(0.2f, 0.72f), P(0.8f, 0.72f));
                        break;
                    case "volup":
                    case "voldown":
                    case "mute":
                        g.DrawPolygon(pen, new[] { P(0.14f, 0.38f), P(0.32f, 0.38f), P(0.52f, 0.20f), P(0.52f, 0.80f), P(0.32f, 0.62f), P(0.14f, 0.62f) });
                        if (kind == "mute")
                        {
                            g.DrawLine(pen, P(0.64f, 0.38f), P(0.86f, 0.62f));
                            g.DrawLine(pen, P(0.86f, 0.38f), P(0.64f, 0.62f));
                        }
                        else
                        {
                            g.DrawArc(pen, x + w * 0.48f, y + h * 0.30f, w * 0.22f, h * 0.40f, -60, 120);
                            if (kind == "volup")
                                g.DrawArc(pen, x + w * 0.48f, y + h * 0.16f, w * 0.40f, h * 0.68f, -55, 110);
                        }
                        break;
                    case "chup": g.DrawLines(pen, new[] { P(0.25f, 0.56f), P(0.5f, 0.32f), P(0.75f, 0.56f) }); g.DrawLines(pen, new[] { P(0.25f, 0.72f), P(0.5f, 0.48f), P(0.75f, 0.72f) }); break;
                    case "chdown": g.DrawLines(pen, new[] { P(0.25f, 0.28f), P(0.5f, 0.52f), P(0.75f, 0.28f) }); g.DrawLines(pen, new[] { P(0.25f, 0.44f), P(0.5f, 0.68f), P(0.75f, 0.44f) }); break;
                    case "plus":
                        g.DrawLine(pen, P(0.24f, 0.5f), P(0.76f, 0.5f));
                        g.DrawLine(pen, P(0.5f, 0.24f), P(0.5f, 0.76f));
                        break;
                    case "minus":
                        g.DrawLine(pen, P(0.24f, 0.5f), P(0.76f, 0.5f));
                        break;
                    case "check":
                        g.DrawLines(pen, new[] { P(0.20f, 0.52f), P(0.42f, 0.74f), P(0.80f, 0.28f) });
                        break;
                    case "copy":
                        g.DrawRectangle(pen, x + w * 0.30f, y + h * 0.30f, w * 0.50f, h * 0.56f);
                        using (var p = new GraphicsPath())
                        {
                            p.AddLines(new[] { P(0.22f, 0.70f), P(0.22f, 0.14f), P(0.70f, 0.14f) });
                            g.DrawPath(pen, p);
                        }
                        break;
                    case "close":
                        g.DrawLine(pen, P(0.28f, 0.28f), P(0.72f, 0.72f));
                        g.DrawLine(pen, P(0.72f, 0.28f), P(0.28f, 0.72f));
                        break;
                    case "min":
                        g.DrawLine(pen, P(0.25f, 0.5f), P(0.75f, 0.5f));
                        break;
                    case "max":
                        g.DrawRectangle(pen, x + w * 0.26f, y + h * 0.26f, w * 0.48f, h * 0.48f);
                        break;
                    case "chevron":
                        g.DrawLines(pen, new[] { P(0.30f, 0.40f), P(0.50f, 0.60f), P(0.70f, 0.40f) });
                        break;
                    case "tv":
                        GfxDrawRoundPath(g, pen, x + w * 0.12f, y + h * 0.20f, w * 0.76f, h * 0.56f, w * 0.1f);
                        g.DrawLine(pen, P(0.36f, 0.86f), P(0.64f, 0.86f));
                        break;
                }
            }
            g.SmoothingMode = old;
        }

        private static void GfxDrawRoundPath(Graphics g, Pen pen, float x, float y, float w, float h, float r)
        {
            using (var path = Gfx.RoundRect(new RectangleF(x, y, w, h), r)) g.DrawPath(pen, path);
        }
    }

    public enum BtnKind { Normal, Accent, Subtle, Danger, TitleBar, TitleClose }

    public class FluentButton : Control, IButtonControl
    {
        public BtnKind Kind { get; set; }
        public DialogResult DialogResult { get; set; }
        public void NotifyDefault(bool value) { }
        public void PerformClick() { OnClick(EventArgs.Empty); }
        protected override void OnClick(EventArgs e)
        {
            base.OnClick(e);
            if (DialogResult != DialogResult.None)
            {
                Form f = FindForm();
                if (f != null && f.Modal) f.DialogResult = DialogResult;
            }
        }
        public string IconKind { get; set; }
        public int Radius { get; set; }
        public float IconScale { get; set; }
        private bool hover, pressed;

        public FluentButton()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
            Kind = BtnKind.Normal;
            Radius = 4;
            IconScale = 0.62f;
            Font = FluentTheme.FBody;
            Size = new Size(96, 36);
            Cursor = Cursors.Default;
            TabStop = true;
        }

        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = false; pressed = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Left) { pressed = true; Focus(); Invalidate(); }
            base.OnMouseDown(e);
        }
        protected override void OnMouseUp(MouseEventArgs e) { pressed = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Space || e.KeyCode == Keys.Enter) { pressed = true; Invalidate(); OnClick(EventArgs.Empty); e.Handled = true; }
            base.OnKeyDown(e);
        }
        protected override void OnKeyUp(KeyEventArgs e) { pressed = false; Invalidate(); base.OnKeyUp(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.Clear(Parent != null ? Parent.BackColor : FluentTheme.Bg);
            RectangleF r = new RectangleF(1, 1, Width - 3, Height - 3);
            Color bg, border = Color.Transparent, bottomBorder = Color.Transparent, fg;
            bool enabled = Enabled;

            switch (Kind)
            {
                case BtnKind.Accent:
                    bg = !enabled ? (FluentTheme.Dark ? Color.FromArgb(58, 58, 58) : Color.FromArgb(220, 220, 220))
                        : pressed ? FluentTheme.AccentPress : hover ? FluentTheme.AccentHover : FluentTheme.AccentFill;
                    fg = enabled ? FluentTheme.OnAccent : (FluentTheme.Dark ? Color.FromArgb(120, 120, 120) : Color.FromArgb(140, 140, 140));
                    break;
                case BtnKind.Subtle:
                    bg = pressed ? (FluentTheme.Dark ? Color.FromArgb(52, 52, 52) : Color.FromArgb(232, 232, 232))
                        : hover ? (FluentTheme.Dark ? Color.FromArgb(50, 50, 50) : Color.FromArgb(236, 236, 236)) : Color.Transparent;
                    fg = enabled ? FluentTheme.Fg : FluentTheme.Fg3;
                    break;
                case BtnKind.Danger:
                    bg = pressed ? Color.FromArgb(190, 35, 25) : hover ? Color.FromArgb(214, 48, 38) : (FluentTheme.Dark ? Color.FromArgb(86, 38, 36) : Color.FromArgb(253, 232, 230));
                    border = pressed ? Color.Transparent : hover ? Color.Transparent : (FluentTheme.Dark ? Color.FromArgb(130, 52, 48) : Color.FromArgb(240, 188, 184));
                    fg = (hover || pressed) ? Color.White : (FluentTheme.Dark ? Color.FromArgb(255, 130, 120) : Color.FromArgb(196, 43, 28));
                    break;
                case BtnKind.TitleClose:
                    bg = pressed ? Color.FromArgb(170, 35, 28) : hover ? Color.FromArgb(196, 43, 28) : Color.Transparent;
                    fg = hover || pressed ? Color.White : FluentTheme.Fg;
                    break;
                case BtnKind.TitleBar:
                    bg = pressed ? (FluentTheme.Dark ? Color.FromArgb(56, 56, 56) : Color.FromArgb(224, 224, 224))
                        : hover ? (FluentTheme.Dark ? Color.FromArgb(62, 62, 62) : Color.FromArgb(234, 234, 234)) : Color.Transparent;
                    fg = FluentTheme.Fg;
                    break;
                default:
                    bg = !enabled ? (FluentTheme.Dark ? Color.FromArgb(46, 46, 46) : Color.FromArgb(242, 242, 242))
                        : pressed ? FluentTheme.CtrlPress : hover ? FluentTheme.CtrlHover : FluentTheme.CtrlBg;
                    border = FluentTheme.CtrlBorder;
                    bottomBorder = FluentTheme.CtrlBottomBorder;
                    fg = enabled ? FluentTheme.Fg : FluentTheme.Fg3;
                    break;
            }

            if (Kind != BtnKind.Subtle || bg != Color.Transparent)
            {
                Gfx.FillRound(g, r, Radius, bg);
                if (border != Color.Transparent)
                {
                    Gfx.DrawRound(g, r, Radius, border, 1f);
                }
            }

            bool hasIcon = !string.IsNullOrEmpty(IconKind);
            bool hasText = !string.IsNullOrEmpty(Text);
            if (hasIcon && hasText)
            {
                float isz = Math.Min(Height * 0.46f, 18f);
                Size tsz = TextRenderer.MeasureText(g, Text, Font);
                float totalW = isz + 6 + tsz.Width;
                if (totalW <= r.Width - 6)
                {
                    float sx = r.X + (r.Width - totalW) / 2f;
                    FluentIcons.Draw(g, IconKind, new RectangleF(sx, r.Y + (r.Height - isz) / 2f, isz, isz), fg);
                    TextRenderer.DrawText(g, Text, Font, new Rectangle((int)(sx + isz + 6), (int)r.Y, (int)(r.Right - (sx + isz + 8)), (int)r.Height),
                        fg, TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
                }
                else
                {
                    TextRenderer.DrawText(g, Text, Font, Rectangle.Round(r), fg,
                        TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
                }
            }
            else if (hasIcon)
            {
                float isz = Height * IconScale;
                if (Kind == BtnKind.TitleClose || Kind == BtnKind.TitleBar)
                    isz = (IconKind == "min" || IconKind == "max" || IconKind == "close") ? 11f : 16f;
                FluentIcons.Draw(g, IconKind, new RectangleF(r.X + (r.Width - isz) / 2f, r.Y + (r.Height - isz) / 2f, isz, isz), fg);
            }
            else if (hasText)
            {
                TextRenderer.DrawText(g, Text, Font, Rectangle.Round(r), fg,
                    TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            }

            if (Focused && TabStop && Kind != BtnKind.TitleBar && Kind != BtnKind.TitleClose)
                Gfx.DrawRound(g, new RectangleF(0.5f, 0.5f, Width - 2, Height - 2), Radius + 1, FluentTheme.Dark ? Color.White : Color.FromArgb(26, 26, 26), 1.5f);
        }
    }

    public class FluentCard : Panel
    {
        public FluentCard()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            BackColor = FluentTheme.CardBg;
            Padding = new Padding(20, 18, 20, 18);
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            e.Graphics.Clear(Parent != null ? Parent.BackColor : FluentTheme.Bg);
            RectangleF r = new RectangleF(0.5f, 0.5f, Width - 1, Height - 1);
            Gfx.FillRound(e.Graphics, r, 8, FluentTheme.CardBg);
            Gfx.DrawRound(e.Graphics, r, 8, FluentTheme.CardBorder, 1f);
        }
        protected override void OnSizeChanged(EventArgs e) { base.OnSizeChanged(e); BackColor = FluentTheme.CardBg; Invalidate(); }
    }

    public class FluentTextBox : Panel
    {
        public readonly TextBox Edit;
        public string Placeholder
        {
            get { return placeholder; }
            set { placeholder = value; SendCue(); }
        }
        private string placeholder = "";

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
        private const int EM_SETCUEBANNER = 0x1501;

        public FluentTextBox()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            Height = 36;
            Padding = new Padding(10, 7, 10, 7);
            Edit = new TextBox();
            Edit.BorderStyle = BorderStyle.None;
            Edit.Font = FluentTheme.FBody;
            Edit.BackColor = FluentTheme.InputBg;
            Edit.ForeColor = FluentTheme.Fg;
            Edit.Dock = DockStyle.Fill;
            Edit.GotFocus += delegate { Invalidate(); };
            Edit.LostFocus += delegate { Invalidate(); };
            Edit.HandleCreated += delegate { SendCue(); };
            Edit.TextChanged += delegate { Invalidate(); };
            Controls.Add(Edit);
            UpdateColors();
        }

        protected override void OnHandleCreated(EventArgs e) { base.OnHandleCreated(e); UpdateColors(); SendCue(); }
        protected override void OnParentChanged(EventArgs e) { base.OnParentChanged(e); UpdateColors(); Invalidate(); }
        private void SendCue()
        {
            try { if (Edit.IsHandleCreated && !string.IsNullOrEmpty(placeholder)) SendMessage(Edit.Handle, EM_SETCUEBANNER, new IntPtr(1), placeholder); } catch { }
        }

        public void ApplyThemeColors()
        {
            BackColor = FluentTheme.InputBg;
            UpdateColors();
            Invalidate();
        }

        private void UpdateColors()
        {
            Edit.BackColor = FluentTheme.InputBg;
            Edit.ForeColor = FluentTheme.Fg;
            BackColor = FluentTheme.InputBg;
        }

        protected override void OnMouseEnter(EventArgs e) { Cursor = Cursors.IBeam; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { Cursor = Cursors.Default; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseClick(MouseEventArgs e) { Edit.Focus(); base.OnMouseClick(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Color parentBg = Parent != null ? Parent.BackColor : FluentTheme.Bg;
            e.Graphics.Clear(parentBg);
            bool focus = ContainsFocus;
            RectangleF r = new RectangleF(0.5f, 0.5f, Width - 1, Height - 1);
            Color bg = FluentTheme.InputBg;
            Gfx.FillRound(e.Graphics, r, 4, bg);
            Gfx.DrawRound(e.Graphics, r, 4, focus ? FluentTheme.AccentFill : FluentTheme.CtrlBorder, 1f);
            if (!focus)
            {
                using (var pen = new Pen(FluentTheme.CtrlBottomBorder, 1f))
                    e.Graphics.DrawLine(pen, 6, Height - 1.5f, Width - 6, Height - 1.5f);
            }
            else
            {
                using (var pen = new Pen(FluentTheme.AccentFill, 2f))
                    e.Graphics.DrawLine(pen, 6, Height - 1.5f, Width - 6, Height - 1.5f);
            }
        }
    }

    public class FluentProgressBar : Control
    {
        private int value;
        public int Value
        {
            get { return value; }
            set { this.value = Math.Max(0, Math.Min(100, value)); Invalidate(); }
        }
        public FluentProgressBar()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true);
            Height = 6;
            Size = new Size(200, 6);
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.Clear(Parent != null ? Parent.BackColor : FluentTheme.CardBg);
            RectangleF r = new RectangleF(0, 0, Width, Height);
            Gfx.FillRound(e.Graphics, r, Height / 2f, FluentTheme.Dark ? Color.FromArgb(62, 62, 62) : Color.FromArgb(224, 224, 224));
            if (value > 0)
            {
                float w = Math.Max(Height, Width * value / 100f);
                Gfx.FillRound(e.Graphics, new RectangleF(0, 0, w, Height), Height / 2f, FluentTheme.AccentFill);
            }
        }
    }

    public class StatusPill : Control
    {
        public Color DotColor = FluentTheme.Fg3;
        public StatusPill()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            Size = new Size(110, 26);
            Font = FluentTheme.FSmall;
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.Clear(Parent != null ? Parent.BackColor : FluentTheme.CardBg);
            RectangleF r = new RectangleF(0.5f, 0.5f, Width - 1, Height - 1);
            Gfx.FillRound(e.Graphics, r, Height / 2f, FluentTheme.CardAltBg);
            using (var b = new SolidBrush(DotColor))
                e.Graphics.FillEllipse(b, 10, Height / 2f - 3.5f, 7, 7);
            TextRenderer.DrawText(e.Graphics, Text, Font, new Rectangle(23, 0, Width - 28, Height), FluentTheme.Fg,
                TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }
}
