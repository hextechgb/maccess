using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using Deskport.Core;

namespace Deskport.Windows;

internal sealed record NetworkAddress(string Ip, bool IsTailscale);

/// <summary>Listens for the phone, authenticates it, and connects it to capture, input and power control.</summary>
internal sealed class HostService : IDisposable
{
    public event Action? StateChanged;
    public event Action<string>? Notice;          // balloon text
    public event Action<PairedDevice>? Paired;

    public string? ConnectedDevice { get; private set; }
    /// <summary>"report.pdf — 40%" while files go to the phone.</summary>
    public string? SendingFile { get; private set; }
    private readonly Dictionary<uint, string> _outgoing = new();
    private CancellationTokenSource? _sendFilesCts;
    public static string ReceivedFolder =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", "Deskport");
    public string? Problem { get; private set; }
    public bool IsListening => _listener is not null;
    public PairingWindow Pairing { get; } = new();

    private readonly Config _config;
    private readonly InputInjector _input = new();
    private readonly ScreenStreamer _streamer = new();
    private readonly CursorTracker _cursor = new();
    /// <summary>The phone draws the pointer itself (set per session by the phone).</summary>
    private bool _localCursor;
    private readonly AudioLoopback _audio = new();
    /// <summary>Lock screen and UAC prompts, through the optional Deskport Secure service.</summary>
    private readonly SecureBridge _secure = new();
    // Adaptive quality (see RateController). FFmpeg can't change bitrate live, so a big enough move restarts it.
    private readonly object _rateLock = new();
    private static readonly System.Diagnostics.Stopwatch RateClock = System.Diagnostics.Stopwatch.StartNew();
    private readonly RateController _rate = new(0);
    private double _runningLevel = 1;
    private double _lastRestart = double.NegativeInfinity;
    private const double LateSendMs = 40, MinRestartGap = 5, RestartDelta = 0.15;
    private readonly object _inputLock = new();
    private readonly SynchronizationContext _ui;
    private readonly System.Windows.Forms.Timer _clipboardTimer;
    private uint _clipboardSeq;
    private TcpListener? _listener;
    private CancellationTokenSource? _cts;
    private Session? _active;

    private sealed class Session(AuthorizedClient client, CancellationTokenSource cts)
    {
        public AuthorizedClient Client { get; } = client;
        public CancellationTokenSource Cts { get; } = cts;
        public SecureChannel Channel => Client.Channel;
    }

    public HostService(Config config)
    {
        _config = config;
        _input.Enabled = config.Values.AllowInput;
        _streamer.Format += payload => SendVideo(MessageKind.VideoFormat, payload);
        _streamer.Frame += payload => SendVideo(MessageKind.VideoFrame, payload);
        _streamer.Problem += message => { Problem = message; StateChanged?.Invoke(); };
        _cursor.Moved += position => SendJson(MessageKind.Cursor, position);
        _audio.Packet += SendAudio;
        _secure.Format += payload => SendVideo(MessageKind.VideoFormat, payload);
        _secure.Frame += payload => SendVideo(MessageKind.VideoFrame, payload);
        _secure.SecureChanged += _ => { if (_active is not null) StartStream(); };
        _cursor.ShapeChanged += shape => SendJson(MessageKind.CursorShape, shape);
        config.DevicesChanged += DropRevokedClient;
        NetworkChange.NetworkAddressChanged += OnAddressChanged;

        // Created on the tray's UI thread: the clipboard needs it (STA).
        _ui = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();
        _clipboardSeq = Native.GetClipboardSequenceNumber();
        _clipboardTimer = new System.Windows.Forms.Timer { Interval = 700 };
        _clipboardTimer.Tick += (_, _) => PollClipboard();
        _clipboardTimer.Start();
    }

    // MARK: Clipboard

    /// UI thread. Sends the PC's clipboard text to the phone whenever it changes.
    private void PollClipboard()
    {
        var seq = Native.GetClipboardSequenceNumber();
        if (seq == _clipboardSeq) return;
        _clipboardSeq = seq;
        if (_active is not { } session || !_config.Values.SyncClipboard) return;
        string text;
        try
        {
            if (!Clipboard.ContainsText()) return;
            text = Clipboard.GetText();
        }
        catch (System.Runtime.InteropServices.ExternalException) { return; }   // another app has it open
        if (text.Length == 0 || text.Length > Wire.MaxClipboardChars) return;
        _ = SafeSend(session, MessageKind.Clipboard, JsonMessage.Encode(new ClipboardMessage(text)));
    }

    /// Any thread. The phone's clipboard: put it on the PC's clipboard, and paste it if asked.
    private void ReceiveClipboard(ClipboardMessage message)
    {
        if (!_config.Values.SyncClipboard || message.Text.Length == 0 || message.Text.Length > Wire.MaxClipboardChars) return;
        _ui.Post(_ =>
        {
            try { Clipboard.SetText(message.Text); }
            catch (System.Runtime.InteropServices.ExternalException) { return; }
            _clipboardSeq = Native.GetClipboardSequenceNumber();   // don't echo it back
            if (message.Paste) lock (_inputLock) _input.KeyPress(Hid.V, Modifiers.Control);
        }, null);
    }

    /// Tailscale (or Wi-Fi) came up or changed: tell the phone the new addresses, and refresh the menu.
    private void OnAddressChanged(object? sender, EventArgs e)
    {
        SendServerInfo();
        StateChanged?.Invoke();
    }

    // MARK: Listening

    public void Start()
    {
        Stop();
        Problem = null;
        var address = IPAddress.Any;
        if (_config.Values.TailscaleOnly)
        {
            var tailscale = Addresses().FirstOrDefault(a => a.IsTailscale);
            if (tailscale is null) { Problem = "Tailscale isn't connected, so Deskport isn't listening."; StateChanged?.Invoke(); return; }
            address = IPAddress.Parse(tailscale.Ip);
        }
        try
        {
            var listener = new TcpListener(address, _config.Values.Port);
            listener.Start();
            _listener = listener;
            _cts = new CancellationTokenSource();
            _ = AcceptLoop(listener, _cts.Token);
        }
        catch (SocketException e)
        {
            Problem = $"Can't listen on port {_config.Values.Port}: {e.Message}";
        }
        StateChanged?.Invoke();
    }

    public void Stop()
    {
        _cts?.Cancel();
        _listener?.Stop();
        _listener = null;
        EndSession(_active);
        StateChanged?.Invoke();
    }

    private async Task AcceptLoop(TcpListener listener, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            TcpClient tcp;
            try { tcp = await listener.AcceptTcpClientAsync(ct); }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException or SocketException) { return; }
            tcp.NoDelay = true;
            _ = HandleConnection(tcp, ct);
        }
    }

    private async Task HandleConnection(TcpClient tcp, CancellationToken listenerCt)
    {
        AuthorizedClient? client;
        try
        {
            client = await HostGate.AcceptAsync(tcp.GetStream(), _config.HostKey, _config, Pairing, listenerCt);
        }
        catch (Exception e) when (e is ProtocolException or IOException or SocketException or OperationCanceledException or EndOfStreamException)
        {
            tcp.Dispose();
            return;
        }
        if (client is null) { tcp.Dispose(); return; }

        if (client.NewlyPaired) Paired?.Invoke(client.Device);

        var session = new Session(client, CancellationTokenSource.CreateLinkedTokenSource(listenerCt));
        var previous = Interlocked.Exchange(ref _active, session);
        EndSession(previous);

        _localCursor = false;   // each phone opts in again
        _cursor.Stop();
        _audio.Stop();
        ConnectedDevice = client.Device.Name;
        Notice?.Invoke($"{client.Device.Name} connected");
        StateChanged?.Invoke();
        SendServerInfo();
        StartStream();

        try { await ReceiveLoop(session); }
        catch (Exception e) when (e is ProtocolException or IOException or SocketException or OperationCanceledException or EndOfStreamException or ObjectDisposedException) { }
        finally
        {
            if (Interlocked.CompareExchange(ref _active, null, session) == session)
            {
                EndSession(session);
                ConnectedDevice = null;
                StateChanged?.Invoke();
            }
        }
    }

    private void EndSession(Session? session)
    {
        if (session is null) return;
        if (ReferenceEquals(_active, session) || _active is null) { _cursor.Stop(); _localCursor = false; _audio.Stop(); DisplayFitter.Restore(); }
        lock (_inputLock) _input.ReleaseAll();
        if (ReferenceEquals(_active, session) || _active is null) { _streamer.Stop(); _secure.StopCapture(); }
        session.Cts.Cancel();
        session.Channel.Dispose();
    }

    private void DropRevokedClient()
    {
        if (_active is { } s && !_config.Contains(s.Client.Device.Id))
        {
            Interlocked.CompareExchange(ref _active, null, s);
            EndSession(s);
            ConnectedDevice = null;
            StateChanged?.Invoke();
        }
    }

    // MARK: Messages

    private async Task ReceiveLoop(Session session)
    {
        var files = new FileReceiver(ReceivedFolder, result => _ = SafeSend(session, MessageKind.FileResult, JsonMessage.Encode(result)));
        files.Saved += path => Notice?.Invoke($"Received {Path.GetFileName(path)} from {session.Client.Device.Name}. Saved in Downloads\\Deskport.");
        try { await ReceiveMessages(session, files); }
        finally { files.CancelAll(); }
    }

    private async Task ReceiveMessages(Session session, FileReceiver files)
    {
        while (!session.Cts.IsCancellationRequested)
        {
            var (kind, payload) = await session.Channel.ReceiveAsync(session.Cts.Token);
            switch (kind)
            {
                case MessageKind.Input:
                    if (_secure.Active) { if (_config.Values.AllowInput) _secure.SendInput(payload); }
                    else if (InputEvent.Parse(payload) is { } e) lock (_inputLock) _input.Handle(e);
                    break;
                case MessageKind.Control:
                    if (ControlCommand.Parse(payload) is { } c) HandleControl(c);
                    break;
                case MessageKind.Ping:
                    await session.Channel.SendAsync(MessageKind.Pong, payload, session.Cts.Token);
                    break;
                case MessageKind.Clipboard:
                    if (JsonMessage.Decode<ClipboardMessage>(payload) is { } clip) ReceiveClipboard(clip);
                    break;
                case MessageKind.FileOffer or MessageKind.FileChunk or MessageKind.FileEnd:
                    files.Handle(kind, payload);
                    break;
                case MessageKind.FileResult:
                    if (JsonMessage.Decode<FileResult>(payload) is { } result) FileFinished(result);
                    break;
            }
        }
    }

    private void HandleControl(ControlCommand command)
    {
        switch (command)
        {
            case ControlCommand.SelectDisplay d:
                if (d.Id < Screen.AllScreens.Length) { _config.Values.DisplayIndex = (int)d.Id; _config.Save(); DisplayChanged(); }
                break;
            case ControlCommand.SetQuality q:
                _config.Values.Quality = StreamQualityInfo.Name(q.Quality); _config.Save(); DisplayChanged();
                break;
            case ControlCommand.RequestKeyframe:
                StartStream();
                break;
            case ControlCommand.SleepDisplay:
                Native.PostMessage(Native.HWND_BROADCAST, Native.WM_SYSCOMMAND, Native.SC_MONITORPOWER, new IntPtr(2));
                break;
            case ControlCommand.Wake:
                Native.SetThreadExecutionState(Native.ES_DISPLAY_REQUIRED);
                lock (_inputLock) _input.Jiggle();
                break;
            case ControlCommand.Lock:
                if (_config.Values.AllowInput) Native.LockWorkStation();
                break;
            case ControlCommand.Audio a:
                if (a.Enabled) _audio.Start(); else _audio.Stop();
                break;
            case ControlCommand.FitDisplay f:
                FitDisplay(f);
                break;
            case ControlCommand.LocalCursor lc:
                _localCursor = lc.Enabled;
                StartStream();   // restart capture with or without the pointer drawn in
                break;
            case ControlCommand.Unlock:
                // The Windows sign-in screen is on the secure desktop, which a normal app can't type into.
                // Phase 2: a small Windows service. Until then, wake the screen and tell the user.
                Native.SetThreadExecutionState(Native.ES_DISPLAY_REQUIRED);
                SendError("Unlock isn't supported on Windows yet. Sign in at the PC once; Deskport keeps working after that.");
                break;
        }
    }

    // MARK: Phone-sized resolution (opt-in from the phone)

    private void FitDisplay(ControlCommand.FitDisplay f)
    {
        var wasActive = DisplayFitter.Active;
        (int Width, int Height)? size = null;
        if (f.Enabled)
        {
            var screens = Screen.AllScreens;
            size = DisplayFitter.Fit(screens[Math.Clamp(_config.Values.DisplayIndex, 0, screens.Length - 1)], f.LongSide);
        }
        else DisplayFitter.Restore();
        if (size is { } s) Notice?.Invoke($"Resolution set to {s.Width} x {s.Height} for {ConnectedDevice ?? "the phone"}. It switches back when the phone disconnects.");
        if (size is null && !wasActive) return;
        // Capture and input need the new screen bounds: give Windows a moment to apply the mode, then restart.
        _ = Task.Run(async () => { await Task.Delay(1200); DisplayChanged(); });
    }

    // MARK: Video & info

    public void DisplayChanged()
    {
        SendServerInfo();
        if (_active is not null) StartStream();
    }

    public void SetInputAllowed(bool allowed)
    {
        lock (_inputLock) { _input.Enabled = allowed; if (!allowed) _input.ReleaseAll(); }
        SendServerInfo();
    }

    /// <param name="adapt">Restarting only to apply the adaptive bitrate: keep the level as it is.</param>
    private void StartStream(bool adapt = false)
    {
        var screens = Screen.AllScreens;
        var index = Math.Clamp(_config.Values.DisplayIndex, 0, screens.Length - 1);
        var bounds = screens[index].Bounds;
        lock (_inputLock) _input.Display = bounds;
        _cursor.Display = bounds;
        var secure = _secure.Active;
        if (_localCursor && !secure) _cursor.Start(); else _cursor.Stop();
        // The secure desktop's pointer can't be tracked from here: hide the phone's and draw it into the video.
        if (_localCursor && secure) SendJson(MessageKind.Cursor, new CursorPosition(0, 0, false, bounds.Width, bounds.Height));
        double level;
        lock (_rateLock)
        {
            if (!adapt) _rate.Restart(RateClock.Elapsed.TotalSeconds);
            level = _runningLevel = _rate.Level;
            _lastRestart = RateClock.Elapsed.TotalSeconds;
        }
        if (secure)
        {
            _streamer.Stop();
            _secure.StartCapture(new SecureCaptureRequest(index, bounds.X, bounds.Y, bounds.Width, bounds.Height,
                _config.Values.Quality, DrawMouse: true, level));
            return;
        }
        _streamer.Start(index, bounds, StreamQualityInfo.Parse(_config.Values.Quality), drawMouse: !_localCursor, bitrateScale: level);
    }

    private void SendVideo(MessageKind kind, byte[] payload)
    {
        var session = _active;
        if (session is null) return;
        var started = RateClock.Elapsed.TotalMilliseconds;
        try { session.Channel.SendAsync(kind, payload, session.Cts.Token).GetAwaiter().GetResult(); }
        catch (Exception e) when (e is IOException or SocketException or OperationCanceledException or ObjectDisposedException) { return; }
        if (kind != MessageKind.VideoFrame) return;

        var now = RateClock.Elapsed.TotalSeconds;
        var late = RateClock.Elapsed.TotalMilliseconds - started > LateSendMs;
        bool restart;
        lock (_rateLock)
        {
            restart = _rate.Frame(late, now)
                && Math.Abs(_rate.Level - _runningLevel) >= RestartDelta
                && now - _lastRestart >= MinRestartGap;
        }
        // Not on this thread: it is FFmpeg's reader, which the restart stops.
        if (restart && ReferenceEquals(_active, session)) Task.Run(() => StartStream(adapt: true));
    }

    private void SendServerInfo()
    {
        var session = _active;
        if (session is null) return;
        var displays = Screen.AllScreens.Select((s, i) =>
            new DisplayInfo((uint)i, s.Primary ? $"Display {i + 1} (main)" : $"Display {i + 1}", s.Bounds.Width, s.Bounds.Height)).ToList();
        var info = new ServerInfo(Environment.MachineName, "windows", displays,
            (uint)Math.Clamp(_config.Values.DisplayIndex, 0, displays.Count - 1), _config.Values.AllowInput, _config.Values.Quality,
            Addresses().Where(a => !_config.Values.TailscaleOnly || a.IsTailscale).Select(a => a.Ip).ToList(),
            HardwareAddresses());
        _ = SafeSend(session, MessageKind.ServerInfo, JsonMessage.Encode(info));
    }

    // MARK: Files to the phone

    /// <summary>Sends files one after another to the connected phone.</summary>
    public void SendFiles(IReadOnlyList<string> paths)
    {
        if (_active is not { } session || paths.Count == 0) return;
        var cts = CancellationTokenSource.CreateLinkedTokenSource(session.Cts.Token);
        _sendFilesCts = cts;
        _ = Task.Run(async () =>
        {
            foreach (var path in paths)
            {
                var name = FileTransfer.SafeName(Path.GetFileName(path));
                var id = (uint)Random.Shared.Next(1, int.MaxValue);
                lock (_outgoing) _outgoing[id] = name;
                var lastPercent = -1;
                try
                {
                    await FileTransfer.SendAsync(path, id, (k, p) => session.Channel.SendAsync(k, p, cts.Token), (sent, total) =>
                    {
                        var percent = total > 0 ? (int)(sent * 100 / total) : 100;
                        if (percent == lastPercent) return;
                        lastPercent = percent;
                        SendingFile = $"Sending {name} — {percent}%";
                        StateChanged?.Invoke();
                    }, cts.Token);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException or SocketException or OperationCanceledException or ObjectDisposedException)
                {
                    lock (_outgoing) _outgoing.Remove(id);
                    if (!cts.IsCancellationRequested) Notice?.Invoke($"Couldn't send {name}: {e.Message}");
                    if (cts.IsCancellationRequested) break;
                }
            }
            SendingFile = null;
            StateChanged?.Invoke();
        });
    }

    private void FileFinished(FileResult result)
    {
        string? name;
        lock (_outgoing) { if (!_outgoing.Remove(result.Id, out name)) return; }
        Notice?.Invoke(result.Ok ? $"Sent {name} to {ConnectedDevice ?? "your iPhone"}." : $"Couldn't send {name}: {result.Message}");
    }

    /// <summary>Capture thread. Sound is small; skip it only if the connection is gone.</summary>
    private void SendAudio(byte[] packet)
    {
        if (_active is { } s) _ = SafeSend(s, MessageKind.Audio, packet);
    }

    private void SendJson<T>(MessageKind kind, T value)
    {
        if (_active is { } s) _ = SafeSend(s, kind, JsonMessage.Encode(value));
    }

    private void SendError(string message)
    {
        if (_active is { } s) _ = SafeSend(s, MessageKind.Error, JsonMessage.Encode(new ErrorMessage(message)));
    }

    private static async Task SafeSend(Session s, MessageKind kind, byte[] payload)
    {
        try { await s.Channel.SendAsync(kind, payload, s.Cts.Token); }
        catch (Exception e) when (e is IOException or SocketException or OperationCanceledException or ObjectDisposedException) { }
    }

    // MARK: Pairing

    public PairingCode OpenPairing()
    {
        var token = Pairing.Open(TimeSpan.FromMinutes(2));
        var hosts = Addresses().Where(a => !_config.Values.TailscaleOnly || a.IsTailscale).Select(a => a.Ip).ToList();
        return new PairingCode(Wire.ProtocolVersion, _config.Values.HostId, Environment.MachineName, "windows",
            _config.Values.Port, Convert.ToBase64String(P256.PublicKey(_config.HostKey)), Convert.ToBase64String(token), hosts);
    }

    /// <summary>LAN addresses first, then Tailscale (100.64.0.0/10).</summary>
    public static List<NetworkAddress> Addresses()
    {
        var result = new List<NetworkAddress>();
        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (nic.OperationalStatus != OperationalStatus.Up || nic.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            foreach (var ua in nic.GetIPProperties().UnicastAddresses)
            {
                if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                var b = ua.Address.GetAddressBytes();
                if (b[0] == 169 && b[1] == 254) continue;
                result.Add(new NetworkAddress(ua.Address.ToString(), b[0] == 100 && b[1] >= 64 && b[1] <= 127));
            }
        }
        return result.OrderBy(a => a.IsTailscale).ToList();
    }

    /// <summary>MAC addresses ("aa:bb:…") of adapters with a LAN address, for Wake-on-LAN from the phone.</summary>
    public static List<string> HardwareAddresses()
    {
        var result = new List<string>();
        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (nic.OperationalStatus != OperationalStatus.Up) continue;
            if (nic.NetworkInterfaceType is not (NetworkInterfaceType.Ethernet or NetworkInterfaceType.Wireless80211 or NetworkInterfaceType.GigabitEthernet)) continue;
            var lan = nic.GetIPProperties().UnicastAddresses.Any(ua =>
            {
                if (ua.Address.AddressFamily != AddressFamily.InterNetwork) return false;
                var b = ua.Address.GetAddressBytes();
                return !(b[0] == 169 && b[1] == 254) && !(b[0] == 100 && b[1] >= 64 && b[1] <= 127);
            });
            var bytes = nic.GetPhysicalAddress().GetAddressBytes();
            if (!lan || bytes.Length != 6 || bytes.All(x => x == 0)) continue;
            var mac = string.Join(":", bytes.Select(x => x.ToString("x2")));
            if (!result.Contains(mac)) result.Add(mac);
        }
        return result;
    }

    public void Dispose()
    {
        NetworkChange.NetworkAddressChanged -= OnAddressChanged;
        _clipboardTimer.Dispose();
        _cursor.Dispose();
        _secure.Dispose();
        Stop();
        _streamer.Dispose();
    }
}
