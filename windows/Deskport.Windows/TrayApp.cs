using System.Drawing;
using QRCoder;
using Deskport.Core;

namespace Deskport.Windows;

/// <summary>The whole UI: a tray icon with a menu, a pairing window and a paired-devices window.</summary>
internal sealed class TrayApp : ApplicationContext
{
    private readonly Config _config = new();
    private readonly HostService _host;
    private readonly NotifyIcon _icon;
    private readonly ContextMenuStrip _menu = new();
    private readonly SynchronizationContext _ui;
    private PairForm? _pairForm;

    public TrayApp()
    {
        _ui = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();
        _host = new HostService(_config);
        _host.StateChanged += () => OnUi(Rebuild);
        _host.Notice += text => OnUi(() => _icon!.ShowBalloonTip(3000, "Deskport", text, ToolTipIcon.Info));
        _host.Paired += device => OnUi(() => _pairForm?.MarkPaired(device.Name));

        _icon = new NotifyIcon { Icon = SystemIcons.Application, Text = "Deskport", Visible = true, ContextMenuStrip = _menu };
        _icon.MouseClick += (_, e) => { if (e.Button == MouseButtons.Left) ShowMenu(); };

        SetKeepAwake(_config.Values.KeepAwake && _config.Values.Sharing);
        if (_config.Values.Sharing) _host.Start();
        Rebuild();

        if (ScreenStreamer.FindFfmpeg() is null)
            _icon.ShowBalloonTip(8000, "Deskport is incomplete", "ffmpeg.exe is missing from Deskport's folder. Download Deskport again.", ToolTipIcon.Warning);
        else if (_config.Values.Devices.Count == 0)
            OpenPairing();
    }

    private void OnUi(Action action) => _ui.Post(_ => action(), null);

    private void ShowMenu()
    {
        typeof(NotifyIcon).GetMethod("ShowContextMenu", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)
            ?.Invoke(_icon, null);
    }

    private void Rebuild()
    {
        _menu.Items.Clear();
        var status = !_config.Values.Sharing ? "Not sharing"
            : _host.ConnectedDevice is { } d ? $"Connected to {d}"
            : _host.IsListening ? "Sharing. Waiting for your iPhone or iPad." : "Not listening";
        _menu.Items.Add(new ToolStripMenuItem(status) { Enabled = false });
        if (_host.Problem is { } problem) _menu.Items.Add(new ToolStripMenuItem("⚠ " + problem) { Enabled = false });
        _icon.Text = ("Deskport — " + status)[..Math.Min(63, ("Deskport — " + status).Length)];

        if (_host.ConnectedDevice is { } device)
        {
            if (_host.SendingFile is { } sending) _menu.Items.Add(new ToolStripMenuItem(sending) { Enabled = false });
            else _menu.Items.Add($"Send files to {device}…", null, (_, _) => ChooseFilesToSend());
        }
        _menu.Items.Add("Open received files", null, (_, _) =>
        {
            Directory.CreateDirectory(HostService.ReceivedFolder);
            System.Diagnostics.Process.Start("explorer.exe", HostService.ReceivedFolder);
        });

        _menu.Items.Add(new ToolStripSeparator());
        _menu.Items.Add("Pair new device…", null, (_, _) => OpenPairing());
        _menu.Items.Add($"Paired devices ({_config.Values.Devices.Count})…", null, (_, _) => new DevicesForm(_config).Show());

        _menu.Items.Add(new ToolStripSeparator());
        var displays = new ToolStripMenuItem("Display");
        var screens = Screen.AllScreens;
        for (var i = 0; i < screens.Length; i++)
        {
            var index = i;
            displays.DropDownItems.Add(new ToolStripMenuItem($"Display {i + 1}{(screens[i].Primary ? " (main)" : "")} — {screens[i].Bounds.Width}×{screens[i].Bounds.Height}",
                null, (_, _) => { _config.Values.DisplayIndex = index; _config.Save(); _host.DisplayChanged(); Rebuild(); })
            { Checked = _config.Values.DisplayIndex == i });
        }
        _menu.Items.Add(displays);

        var quality = new ToolStripMenuItem("Quality");
        foreach (var q in Enum.GetValues<StreamQuality>())
        {
            var name = StreamQualityInfo.Name(q);
            quality.DropDownItems.Add(new ToolStripMenuItem(char.ToUpper(name[0]) + name[1..], null,
                (_, _) => { _config.Values.Quality = name; _config.Save(); _host.DisplayChanged(); Rebuild(); })
            { Checked = _config.Values.Quality == name });
        }
        _menu.Items.Add(quality);

        _menu.Items.Add(Toggle("Allow remote keyboard and mouse", _config.Values.AllowInput, on =>
        {
            _config.Values.AllowInput = on; _host.SetInputAllowed(on);
        }));
        _menu.Items.Add(Toggle("Share clipboard with iPhone", _config.Values.SyncClipboard, on =>
        {
            _config.Values.SyncClipboard = on;
        }));
        _menu.Items.Add(Toggle("Keep this PC awake while sharing", _config.Values.KeepAwake, on =>
        {
            _config.Values.KeepAwake = on; SetKeepAwake(on && _config.Values.Sharing);
        }));
        _menu.Items.Add(Toggle("Tailscale only (ignore Wi-Fi/LAN)", _config.Values.TailscaleOnly, on =>
        {
            _config.Values.TailscaleOnly = on; if (_config.Values.Sharing) _host.Start();
        }));
        var away = AwayAccess.Address is { } ts ? $"Away from home: on ({ts})" : "Set up away-from-home access…";
        _menu.Items.Add(away, null, (_, _) => AwayAccess.SetUp());
        _menu.Items.Add(Toggle("Start with Windows", Config.StartsWithWindows, on => Config.StartsWithWindows = on));
        _menu.Items.Add(Toggle("Control the lock screen and admin prompts (asks for admin)", SecureService.IsInstalled, on =>
        {
            var ok = SecureService.RunElevated(on ? "--install-service" : "--uninstall-service");
            _icon.ShowBalloonTip(4000, "Deskport", !ok ? "Not changed." : on
                ? "Done. Your iPhone can now see and use the lock screen and admin prompts."
                : "Lock screen access removed.", ToolTipIcon.Info);
        }));

        _menu.Items.Add(new ToolStripSeparator());
        _menu.Items.Add(Toggle("Sharing", _config.Values.Sharing, on =>
        {
            _config.Values.Sharing = on;
            if (on) _host.Start(); else _host.Stop();
            SetKeepAwake(on && _config.Values.KeepAwake);
        }));
        if (ScreenStreamer.ActiveEncoder is { } enc)
            _menu.Items.Add(new ToolStripMenuItem($"Encoder: {enc}") { Enabled = false });
        if (Installer.IsInstalled)
            _menu.Items.Add("Uninstall Deskport…", null, (_, _) => { if (Installer.Uninstall()) ExitThread(); });
        _menu.Items.Add("Quit Deskport", null, (_, _) => ExitThread());
    }

    private void ChooseFilesToSend()
    {
        using var dialog = new OpenFileDialog { Multiselect = true, Title = "Send to " + (_host.ConnectedDevice ?? "iPhone") };
        if (dialog.ShowDialog() == DialogResult.OK) _host.SendFiles(dialog.FileNames);
    }

    private ToolStripMenuItem Toggle(string title, bool value, Action<bool> set) =>
        new(title, null, (_, _) => { set(!value); _config.Save(); Rebuild(); }) { Checked = value };

    private static void SetKeepAwake(bool on) =>
        Native.SetThreadExecutionState(on ? Native.ES_CONTINUOUS | Native.ES_SYSTEM_REQUIRED : Native.ES_CONTINUOUS);

    private void OpenPairing()
    {
        if (!_config.Values.Sharing) { _config.Values.Sharing = true; _config.Save(); _host.Start(); }
        _pairForm?.Close();
        _pairForm = new PairForm(_host.OpenPairing(), _host.Pairing);
        _pairForm.FormClosed += (_, _) => { _host.Pairing.Close(); _pairForm = null; Rebuild(); };
        _pairForm.Show();
        _pairForm.Activate();
    }

    protected override void ExitThreadCore()
    {
        _host.Dispose();
        SetKeepAwake(false);
        _icon.Visible = false;
        _icon.Dispose();
        base.ExitThreadCore();
    }
}

/// <summary>Shows the one-time pairing QR code for two minutes.</summary>
internal sealed class PairForm : Form
{
    private readonly Label _status = new() { AutoSize = false, Dock = DockStyle.Bottom, Height = 48, TextAlign = ContentAlignment.MiddleCenter };
    private readonly System.Windows.Forms.Timer _timer = new() { Interval = 1000 };
    private readonly PairingWindow _window;
    private bool _done;

    public PairForm(PairingCode code, PairingWindow window)
    {
        _window = window;
        Text = "Pair a device with Deskport";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(380, 520);
        TopMost = true;

        var url = code.ToUrl();
        using var qrData = new QRCodeGenerator().CreateQrCode(url, QRCodeGenerator.ECCLevel.M);
        var png = new PngByteQRCode(qrData).GetGraphic(8);
        var picture = new PictureBox
        {
            Image = Image.FromStream(new MemoryStream(png)),
            SizeMode = PictureBoxSizeMode.Zoom,
            Dock = DockStyle.Top,
            Height = 320,
        };
        var help = new Label
        {
            Dock = DockStyle.Top,
            Height = 96,
            Padding = new Padding(16, 8, 16, 0),
            Text = "Scan with the iPhone Camera or the Deskport app.\n\n" +
                   "Addresses: " + (code.Hosts.Count > 0 ? string.Join(", ", code.Hosts) : "none") +
                   "\nThe code works once and expires in 2 minutes.",
        };
        var copy = new Button { Text = "Copy pairing link", Dock = DockStyle.Bottom, Height = 36 };
        copy.Click += (_, _) => Clipboard.SetText(url);

        Controls.Add(help);
        Controls.Add(picture);
        Controls.Add(copy);
        Controls.Add(_status);

        _timer.Tick += (_, _) => Tick();
        _timer.Start();
        Tick();
    }

    private void Tick()
    {
        if (_done) return;
        var left = _window.ExpiresUtc - DateTime.UtcNow;
        if (!_window.IsOpen || left <= TimeSpan.Zero)
        {
            _status.Text = "Code expired. Close this and choose “Pair new device” again.";
            _timer.Stop();
            return;
        }
        _status.Text = $"Waiting for your device… {left:m\\:ss}";
    }

    public void MarkPaired(string deviceName)
    {
        _done = true;
        _timer.Stop();
        _status.Text = $"✓ Paired with {deviceName}";
        var close = new System.Windows.Forms.Timer { Interval = 1500 };
        close.Tick += (_, _) => { close.Stop(); Close(); };
        close.Start();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) _timer.Dispose();
        base.Dispose(disposing);
    }
}

/// <summary>Lists paired devices; removing one cuts it off immediately.</summary>
internal sealed class DevicesForm : Form
{
    private readonly Config _config;
    private readonly ListView _list = new() { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true };

    public DevicesForm(Config config)
    {
        _config = config;
        Text = "Paired devices";
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(480, 300);
        _list.Columns.Add("Name", 200);
        _list.Columns.Add("Paired", 140);
        _list.Columns.Add("Id", 120);

        var remove = new Button { Text = "Remove selected", Dock = DockStyle.Bottom, Height = 36 };
        remove.Click += (_, _) =>
        {
            foreach (ListViewItem item in _list.SelectedItems) _config.Remove((string)item.Tag!);
            Reload();
        };
        var reset = new Button { Text = "Reset this PC's identity (all devices must pair again)", Dock = DockStyle.Bottom, Height = 36 };
        reset.Click += (_, _) =>
        {
            if (MessageBox.Show("Remove every device and create a new key for this PC? Restart Deskport afterwards.", "Deskport",
                    MessageBoxButtons.OKCancel, MessageBoxIcon.Warning) == DialogResult.OK)
            {
                _config.ResetIdentity();
                Reload();
            }
        };
        Controls.Add(_list);
        Controls.Add(remove);
        Controls.Add(reset);
        Reload();
    }

    private void Reload()
    {
        _list.Items.Clear();
        foreach (var d in _config.All)
            _list.Items.Add(new ListViewItem(new[] { d.Name, d.AddedUtc.ToLocalTime().ToString("g"), d.Id[..8] }) { Tag = d.Id });
    }
}
