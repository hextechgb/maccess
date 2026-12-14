using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using System.Text;
using System.Text.Json;
using Deskport.Core;

namespace Deskport.Windows;

// Lock screen and UAC prompts live on Windows' secure desktop ("Winlogon"), which a normal app can neither
// capture nor type into. The optional Deskport Secure service (SYSTEM, installed in Program Files where
// users can't swap the exe) keeps a helper running in the signed-in console session on that desktop.
// The tray app hands capture and input to the helper over a named pipe whenever the secure desktop is up.
//
//   tray (user) ──pipe "deskport-secure-<session>"──> helper (SYSTEM, winsta0\Winlogon) ──> FFmpeg + SendInput
//
// Pipe records: [UInt8 kind][Int32 LE length][payload]. Only SYSTEM and the session's signed-in user may open it.

internal enum SecureKind : byte
{
    StartCapture = 1,   // tray -> helper: JSON SecureCaptureRequest
    StopCapture = 2,    // tray -> helper
    Input = 3,          // tray -> helper: InputEvent JSON, as received from the phone
    VideoFormat = 10,   // helper -> tray
    VideoFrame = 11,    // helper -> tray
}

internal sealed record SecureCaptureRequest(int DisplayIndex, int X, int Y, int Width, int Height, string Quality, bool DrawMouse, double BitrateScale);

internal static class SecurePipe
{
    public static string Name(uint sessionId) => $"deskport-secure-{sessionId}";

    public static async Task WriteAsync(Stream pipe, SecureKind kind, ReadOnlyMemory<byte> payload, SemaphoreSlim gate, CancellationToken ct)
    {
        var header = new byte[5];
        header[0] = (byte)kind;
        BinaryPrimitives.WriteInt32LittleEndian(header.AsSpan(1), payload.Length);
        await gate.WaitAsync(ct);
        try
        {
            await pipe.WriteAsync(header, ct);
            await pipe.WriteAsync(payload, ct);
            await pipe.FlushAsync(ct);
        }
        finally { gate.Release(); }
    }

    public static async Task<(SecureKind Kind, byte[] Payload)> ReadAsync(Stream pipe, CancellationToken ct)
    {
        var header = new byte[5];
        await pipe.ReadExactlyAsync(header, ct);
        var length = BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(1));
        if (length < 0 || length > 64 * 1024 * 1024) throw new InvalidDataException("bad record");
        var payload = new byte[length];
        await pipe.ReadExactlyAsync(payload, ct);
        return ((SecureKind)header[0], payload);
    }
}

// MARK: - Install / uninstall (elevated)

internal static class SecureService
{
    public const string ServiceName = "DeskportSecure";
    private static string ProgramDir =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Deskport", "Secure");

    public static bool IsInstalled
    {
        get
        {
            try { using var sc = new ServiceController(ServiceName); _ = sc.Status; return true; }
            catch (InvalidOperationException) { return false; }
        }
    }

    /// <summary>Asks for admin rights (UAC) and runs this exe with the given verb.</summary>
    public static bool RunElevated(string verb)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(Environment.ProcessPath!, verb) { UseShellExecute = true, Verb = "runas" });
            p?.WaitForExit();
            return p?.ExitCode == 0;
        }
        catch (Win32Exception) { return false; }   // the user said no
    }

    /// <summary>Elevated: copy Deskport into Program Files and register the service.</summary>
    public static int Install()
    {
        try
        {
            StopAndDelete();
            Directory.CreateDirectory(ProgramDir);
            var source = AppContext.BaseDirectory;
            foreach (var file in Directory.GetFiles(source, "*", SearchOption.AllDirectories))
            {
                var target = Path.Combine(ProgramDir, Path.GetRelativePath(source, file));
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                File.Copy(file, target, overwrite: true);
            }
            var exe = Path.Combine(ProgramDir, "Deskport.exe");
            Sc($"create {ServiceName} binPath= \"\\\"{exe}\\\" --service\" start= auto obj= LocalSystem DisplayName= \"Deskport Secure Desktop\"");
            Sc($"description {ServiceName} \"Lets Deskport show and control the Windows lock screen and admin prompts.\"");
            Sc($"failure {ServiceName} reset= 60 actions= restart/5000");
            return Sc($"start {ServiceName}") == 0 ? 0 : 1;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return 1;
        }
    }

    /// <summary>Elevated: remove the service and its Program Files copy.</summary>
    public static int Uninstall()
    {
        StopAndDelete();
        try { if (Directory.Exists(ProgramDir)) Directory.Delete(ProgramDir, recursive: true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return 0;
    }

    private static void StopAndDelete()
    {
        Sc($"stop {ServiceName}");
        for (var i = 0; i < 20 && IsRunning(); i++) Thread.Sleep(250);
        Sc($"delete {ServiceName}");
    }

    private static bool IsRunning()
    {
        try { using var sc = new ServiceController(ServiceName); return sc.Status != ServiceControllerStatus.Stopped; }
        catch (InvalidOperationException) { return false; }
    }

    private static int Sc(string arguments)
    {
        using var p = Process.Start(new ProcessStartInfo("sc.exe", arguments) { CreateNoWindow = true, UseShellExecute = false })!;
        p.WaitForExit();
        return p.ExitCode;
    }
}

// MARK: - The service (session 0, SYSTEM): keeps the helper running in the console session

internal sealed class SecureServiceHost : ServiceBase
{
    private Thread? _thread;
    private volatile bool _running;
    private SecureNative.PROCESS_INFORMATION _agent;
    private uint _agentSession = uint.MaxValue;

    public SecureServiceHost() { ServiceName = SecureService.ServiceName; CanStop = true; }

    protected override void OnStart(string[] args)
    {
        _running = true;
        _thread = new Thread(Watch) { IsBackground = true, Name = "Deskport secure watch" };
        _thread.Start();
    }

    protected override void OnStop()
    {
        _running = false;
        _thread?.Join(2000);
        KillAgent();
    }

    private void Watch()
    {
        while (_running)
        {
            var session = SecureNative.WTSGetActiveConsoleSessionId();
            var alive = _agent.hProcess != IntPtr.Zero && SecureNative.WaitForSingleObject(_agent.hProcess, 0) == SecureNative.WAIT_TIMEOUT;
            if (session != 0xFFFFFFFF && (!alive || session != _agentSession))
            {
                KillAgent();
                try { LaunchAgent(session); } catch (Win32Exception) { /* try again shortly */ }
            }
            Thread.Sleep(1000);
        }
    }

    /// <summary>Runs this exe as SYSTEM in the console session, on the secure desktop.</summary>
    private void LaunchAgent(uint session)
    {
        if (!SecureNative.OpenProcessToken(Process.GetCurrentProcess().Handle, SecureNative.TOKEN_ALL_ACCESS, out var own))
            throw new Win32Exception();
        try
        {
            if (!SecureNative.DuplicateTokenEx(own, SecureNative.TOKEN_ALL_ACCESS, IntPtr.Zero, 2 /* impersonation */, 1 /* primary */, out var token))
                throw new Win32Exception();
            try
            {
                if (!SecureNative.SetTokenInformation(token, 12 /* TokenSessionId */, ref session, sizeof(uint)))
                    throw new Win32Exception();
                var si = new SecureNative.STARTUPINFO { cb = Marshal.SizeOf<SecureNative.STARTUPINFO>(), lpDesktop = @"winsta0\Winlogon" };
                var command = new StringBuilder($"\"{Environment.ProcessPath}\" --secure-agent");
                if (!SecureNative.CreateProcessAsUser(token, null, command, IntPtr.Zero, IntPtr.Zero, false,
                        SecureNative.CREATE_NO_WINDOW, IntPtr.Zero, AppContext.BaseDirectory, ref si, out _agent))
                    throw new Win32Exception();
                SecureNative.CloseHandle(_agent.hThread);
                _agent.hThread = IntPtr.Zero;
                _agentSession = session;
            }
            finally { SecureNative.CloseHandle(token); }
        }
        finally { SecureNative.CloseHandle(own); }
    }

    private void KillAgent()
    {
        if (_agent.hProcess == IntPtr.Zero) return;
        SecureNative.TerminateProcess(_agent.hProcess, 0);
        SecureNative.CloseHandle(_agent.hProcess);
        _agent = default;
        _agentSession = uint.MaxValue;
    }
}

// MARK: - The helper (SYSTEM, console session, secure desktop)

internal static class SecureAgent
{
    public static void Run()
    {
        if (!SecureNative.ProcessIdToSessionId((uint)Environment.ProcessId, out var session)) return;
        while (true)
        {
            try { Serve(session).GetAwaiter().GetResult(); }
            catch (Exception e) when (e is IOException or InvalidDataException or OperationCanceledException
                                          or UnauthorizedAccessException or EndOfStreamException or ObjectDisposedException) { }
            Thread.Sleep(500);
        }
    }

    private static PipeSecurity Security(uint session)
    {
        var security = new PipeSecurity();
        security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), PipeAccessRights.FullControl, AccessControlType.Allow));
        // Only the person signed in at this console may drive the secure desktop.
        if (SecureNative.WTSQueryUserToken(session, out var token))
        {
            using var user = new WindowsIdentity(token);
            SecureNative.CloseHandle(token);
            if (user.User is { } sid) security.AddAccessRule(new PipeAccessRule(sid, PipeAccessRights.ReadWrite, AccessControlType.Allow));
        }
        return security;
    }

    private static async Task Serve(uint session)
    {
        await using var pipe = NamedPipeServerStreamAcl.Create(SecurePipe.Name(session), PipeDirection.InOut, 1,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.FirstPipeInstance, 1 << 16, 1 << 20, Security(session));
        await pipe.WaitForConnectionAsync();

        using var cts = new CancellationTokenSource();
        var gate = new SemaphoreSlim(1, 1);
        using var streamer = new ScreenStreamer();
        var input = new InputInjector();
        var inputThread = new SecureInputThread(input);
        streamer.Format += payload => Forward(SecureKind.VideoFormat, payload);
        streamer.Frame += payload => Forward(SecureKind.VideoFrame, payload);

        void Forward(SecureKind kind, byte[] payload)
        {
            // Synchronous, like the network path: FFmpeg's reader waits while the pipe is full.
            try { SecurePipe.WriteAsync(pipe, kind, payload, gate, cts.Token).GetAwaiter().GetResult(); }
            catch (Exception e) when (e is IOException or OperationCanceledException or ObjectDisposedException) { cts.Cancel(); }
        }

        try
        {
            while (!cts.IsCancellationRequested)
            {
                var (kind, payload) = await SecurePipe.ReadAsync(pipe, cts.Token);
                switch (kind)
                {
                    case SecureKind.StartCapture when JsonSerializer.Deserialize<SecureCaptureRequest>(payload) is { } r:
                        var bounds = new Rectangle(r.X, r.Y, r.Width, r.Height);
                        inputThread.Post(i => i.Display = bounds);
                        streamer.Start(r.DisplayIndex, bounds, StreamQualityInfo.Parse(r.Quality), r.DrawMouse, r.BitrateScale);
                        break;
                    case SecureKind.StopCapture:
                        streamer.Stop();
                        inputThread.Post(i => i.ReleaseAll());
                        break;
                    case SecureKind.Input when InputEvent.Parse(payload) is { } e:
                        inputThread.Post(i => i.Handle(e));
                        break;
                }
            }
        }
        finally
        {
            streamer.Stop();
            inputThread.Post(i => i.ReleaseAll());
            inputThread.Dispose();
        }
    }
}

/// <summary>Injects input from a thread attached to whichever desktop has input right now.</summary>
internal sealed class SecureInputThread : IDisposable
{
    private readonly BlockingCollection<Action<InputInjector>> _work = new();
    private readonly Thread _thread;

    public SecureInputThread(InputInjector input)
    {
        _thread = new Thread(() =>
        {
            foreach (var job in _work.GetConsumingEnumerable())
            {
                var desktop = SecureNative.OpenInputDesktop(0, false, SecureNative.GENERIC_ALL);
                if (desktop != IntPtr.Zero)
                {
                    SecureNative.SetThreadDesktop(desktop);
                    SecureNative.CloseDesktop(desktop);
                }
                job(input);
            }
        }) { IsBackground = true, Name = "Deskport secure input" };
        _thread.Start();
    }

    public void Post(Action<InputInjector> job)
    {
        try { _work.Add(job); } catch (InvalidOperationException) { }
    }

    public void Dispose() => _work.CompleteAdding();
}

// MARK: - Tray side

/// <summary>
/// Watches for the secure desktop. While it's up and the service's helper is reachable, video comes from
/// the helper and input goes to it.
/// </summary>
internal sealed class SecureBridge : IDisposable
{
    public event Action<bool>? SecureChanged;   // timer thread
    public event Action<byte[]>? Format;
    public event Action<byte[]>? Frame;

    private readonly System.Threading.Timer _timer;
    private NamedPipeClientStream? _pipe;
    private CancellationTokenSource? _cts;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private readonly object _lock = new();
    private bool _secure;

    /// <summary>The secure desktop is up and the helper is connected.</summary>
    public bool Active { get { lock (_lock) return _pipe is not null; } }

    public SecureBridge()
    {
        _timer = new System.Threading.Timer(_ => Poll(), null, 500, 300);
    }

    /// <summary>A normal app can't open the input desktop while the lock screen or a UAC prompt is up.</summary>
    private static bool SecureDesktopUp()
    {
        var desktop = SecureNative.OpenInputDesktop(0, false, SecureNative.DESKTOP_READOBJECTS);
        if (desktop == IntPtr.Zero) return true;
        SecureNative.CloseDesktop(desktop);
        return false;
    }

    private void Poll()
    {
        var secure = SecureDesktopUp();
        if (secure == _secure) return;
        _secure = secure;
        if (secure) Connect(); else Disconnect();
        SecureChanged?.Invoke(secure);
    }

    private void Connect()
    {
        if (!SecureNative.ProcessIdToSessionId((uint)Environment.ProcessId, out var session)) return;
        var pipe = new NamedPipeClientStream(".", SecurePipe.Name(session), PipeDirection.InOut, PipeOptions.Asynchronous);
        try { pipe.Connect(300); }
        catch (Exception e) when (e is System.TimeoutException or IOException or UnauthorizedAccessException)
        {
            pipe.Dispose();
            return;   // service not installed or not running: the phone sees the last picture until unlock
        }
        var cts = new CancellationTokenSource();
        lock (_lock) { _pipe = pipe; _cts = cts; }
        _ = Task.Run(() => ReadLoop(pipe, cts.Token));
    }

    private void Disconnect()
    {
        NamedPipeClientStream? pipe;
        lock (_lock) { pipe = _pipe; _pipe = null; _cts?.Cancel(); _cts = null; }
        if (pipe is null) return;
        try { SecurePipe.WriteAsync(pipe, SecureKind.StopCapture, Array.Empty<byte>(), _gate, CancellationToken.None).Wait(500); }
        catch (Exception e) when (e is AggregateException or IOException or ObjectDisposedException) { }
        pipe.Dispose();
    }

    private async Task ReadLoop(NamedPipeClientStream pipe, CancellationToken ct)
    {
        try
        {
            while (!ct.IsCancellationRequested)
            {
                var (kind, payload) = await SecurePipe.ReadAsync(pipe, ct);
                if (kind == SecureKind.VideoFormat) Format?.Invoke(payload);
                else if (kind == SecureKind.VideoFrame) Frame?.Invoke(payload);
            }
        }
        catch (Exception e) when (e is IOException or InvalidDataException or OperationCanceledException or ObjectDisposedException or EndOfStreamException) { }
    }

    public void StartCapture(SecureCaptureRequest request) =>
        Send(SecureKind.StartCapture, JsonSerializer.SerializeToUtf8Bytes(request));

    public void StopCapture() => Send(SecureKind.StopCapture, Array.Empty<byte>());

    /// <summary>The phone's InputEvent JSON, passed through as is.</summary>
    public void SendInput(byte[] inputJson) => Send(SecureKind.Input, inputJson);

    private void Send(SecureKind kind, byte[] payload)
    {
        NamedPipeClientStream? pipe;
        lock (_lock) pipe = _pipe;
        if (pipe is null) return;
        try { SecurePipe.WriteAsync(pipe, kind, payload, _gate, CancellationToken.None).GetAwaiter().GetResult(); }
        catch (Exception e) when (e is IOException or ObjectDisposedException) { }
    }

    public void Dispose()
    {
        _timer.Dispose();
        Disconnect();
    }
}

internal static class SecureNative
{
    public const uint TOKEN_ALL_ACCESS = 0xF01FF;
    public const uint CREATE_NO_WINDOW = 0x08000000;
    public const uint WAIT_TIMEOUT = 0x102;
    public const uint DESKTOP_READOBJECTS = 0x0001;
    public const uint GENERIC_ALL = 0x10000000;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO
    {
        public int cb;
        public string? lpReserved;
        public string? lpDesktop;
        public string? lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2;
        public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION
    {
        public IntPtr hProcess, hThread;
        public int dwProcessId, dwThreadId;
    }

    [DllImport("kernel32.dll")] public static extern uint WTSGetActiveConsoleSessionId();
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool ProcessIdToSessionId(uint processId, out uint sessionId);
    [DllImport("kernel32.dll")] public static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool TerminateProcess(IntPtr process, uint exitCode);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr handle);
    [DllImport("wtsapi32.dll", SetLastError = true)] public static extern bool WTSQueryUserToken(uint sessionId, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)] public static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern bool DuplicateTokenEx(IntPtr existing, uint access, IntPtr attributes, int impersonationLevel, int tokenType, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern bool SetTokenInformation(IntPtr token, int infoClass, ref uint info, int length);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern bool CreateProcessAsUser(IntPtr token, string? application, StringBuilder commandLine, IntPtr processAttributes,
        IntPtr threadAttributes, bool inheritHandles, uint flags, IntPtr environment, string? directory,
        ref STARTUPINFO startup, out PROCESS_INFORMATION info);
    [DllImport("user32.dll", SetLastError = true)] public static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool SetThreadDesktop(IntPtr desktop);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool CloseDesktop(IntPtr desktop);
}
