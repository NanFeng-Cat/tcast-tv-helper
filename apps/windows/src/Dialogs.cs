using System;
using System.Drawing;
using System.Windows.Forms;

namespace TCastGui
{
    public sealed class InputDialog : Form
    {
        private InputDialog(string title, string prompt)
        {
            Text = title;
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.None;
            ClientSize = new Size(440, 210);
            BackColor = FluentTheme.Bg;
            DoubleBuffered = true;

            Label lblT = new Label { Text = title, Font = FluentTheme.FH2, ForeColor = FluentTheme.Fg, Location = new Point(20, 16), Size = new Size(400, 28) };
            Label lblP = new Label { Text = prompt, Font = FluentTheme.FSmall, ForeColor = FluentTheme.Fg2, Location = new Point(20, 48), Size = new Size(400, 44) };
            FluentTextBox tb = new FluentTextBox { Location = new Point(20, 100), Size = new Size(400, 36), Placeholder = "com.example.app" };

            FluentButton ok = new FluentButton { Text = "确定", Kind = BtnKind.Accent, Location = new Point(240, 154), Size = new Size(86, 34), DialogResult = DialogResult.OK };
            FluentButton cancel = new FluentButton { Text = "取消", Location = new Point(334, 154), Size = new Size(86, 34), DialogResult = DialogResult.Cancel };

            Controls.AddRange(new Control[] { lblT, lblP, tb, ok, cancel });
            AcceptButton = ok;
            CancelButton = cancel;
            Shown += delegate { tb.Edit.Focus(); };

            Paint += (s, e) => Gfx.DrawRound(e.Graphics, new RectangleF(0.5f, 0.5f, Width - 1, Height - 1), 8, FluentTheme.CardBorder, 1f);
            ok.Click += (s, e) => { Tag = tb.Edit.Text.Trim(); };
        }

        public static string Show(IWin32Window owner, string title, string prompt)
        {
            using (var f = new InputDialog(title, prompt))
            {
                if (f.ShowDialog(owner) == DialogResult.OK && f.Tag != null) return (string)f.Tag;
                return "";
            }
        }
    }
}
