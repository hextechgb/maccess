using System.Runtime.InteropServices;
using Deskport.Core;

namespace Deskport.Windows;

/// <summary>
/// Captures what the PC is playing (WASAPI loopback on the default output) as 16-bit stereo PCM packets of ~20 ms.
/// Runs on its own MTA thread. Loopback delivers nothing while nothing plays, which costs nothing on the wire.
/// </summary>
internal sealed class AudioLoopback : IDisposable
{
    /// <summary>An AudioPacket payload. Called on the capture thread.</summary>
    public event Action<byte[]>? Packet;
    public event Action<string>? Problem;

    private Thread? _thread;
    private volatile bool _running;

    public void Start()
    {
        if (_running) return;
        _running = true;
        _thread = new Thread(Run) { IsBackground = true, Name = "Deskport audio", Priority = ThreadPriority.AboveNormal };
        _thread.SetApartmentState(ApartmentState.MTA);
        _thread.Start();
    }

    public void Stop()
    {
        _running = false;
        _thread?.Join(500);
        _thread = null;
    }

    public void Dispose() => Stop();

    private void Run()
    {
        // The default device can change (headphones plugged in): reopen it until stopped.
        while (_running)
        {
            try { Capture(); }
            catch (Exception e) when (e is COMException or InvalidCastException or NotSupportedException)
            {
                Problem?.Invoke("Sound capture: " + e.Message);
            }
            for (var i = 0; i < 20 && _running; i++) Thread.Sleep(100);
        }
    }

    private void Capture()
    {
        var enumerator = (IMMDeviceEnumerator)new MMDeviceEnumerator();
        object? clientObject = null, captureObject = null;
        IntPtr mix = IntPtr.Zero;
        try
        {
            Check(enumerator.GetDefaultAudioEndpoint(EDataFlow.Render, ERole.Console, out var device));
            var iidClient = typeof(IAudioClient).GUID;
            Check(device.Activate(ref iidClient, ClsCtx.All, IntPtr.Zero, out clientObject));
            var client = (IAudioClient)clientObject;
            Check(client.GetMixFormat(out mix));
            var format = Marshal.PtrToStructure<WaveFormatEx>(mix);
            var isFloat = format.Tag == 3 || (format.Tag == 0xFFFE && Marshal.PtrToStructure<Guid>(mix + 24) == FloatSubtype);
            var bits = format.BitsPerSample;
            if (!(isFloat && bits == 32) && !(!isFloat && bits == 16))
                throw new NotSupportedException($"unsupported mix format ({bits}-bit)");

            var empty = Guid.Empty;
            Check(client.Initialize(ShareMode.Shared, StreamFlagsLoopback, 2_000_000, 0, mix, ref empty));
            var iidCapture = typeof(IAudioCaptureClient).GUID;
            Check(client.GetService(ref iidCapture, out captureObject));
            var capture = (IAudioCaptureClient)captureObject;
            Check(client.Start());

            int channels = format.Channels, rate = format.SamplesPerSec;
            var target = rate / 50;                       // ~20 ms per packet
            var pending = new short[target * 2 * 2];
            var count = 0;                                // stereo frames in pending
            var floats = Array.Empty<float>();
            var shorts = Array.Empty<short>();
            try
            {
                while (_running)
                {
                    Thread.Sleep(5);
                    while (_running)
                    {
                        Check(capture.GetNextPacketSize(out var next));
                        if (next == 0) break;
                        Check(capture.GetBuffer(out var data, out var frames, out var flags, out _, out _));
                        var silent = (flags & BufferFlagsSilent) != 0;
                        if (count + (int)frames > pending.Length / 2) Array.Resize(ref pending, (count + (int)frames) * 2);
                        var values = (int)frames * channels;
                        if (!silent)
                        {
                            if (isFloat)
                            {
                                if (floats.Length < values) floats = new float[values];
                                Marshal.Copy(data, floats, 0, values);
                            }
                            else
                            {
                                if (shorts.Length < values) shorts = new short[values];
                                Marshal.Copy(data, shorts, 0, values);
                            }
                        }
                        for (var i = 0; i < frames; i++)
                        {
                            short l = 0, r = 0;
                            if (!silent)
                            {
                                var at = i * channels;
                                var right = channels > 1 ? at + 1 : at;
                                if (isFloat) { l = ToShort(floats[at]); r = ToShort(floats[right]); }
                                else { l = shorts[at]; r = shorts[right]; }
                            }
                            pending[(count + i) * 2] = l;
                            pending[(count + i) * 2 + 1] = r;
                        }
                        count += (int)frames;
                        Check(capture.ReleaseBuffer(frames));
                        if (count >= target)
                        {
                            Packet?.Invoke(AudioPacket.Encode(2, rate, pending.AsSpan(0, count * 2)));
                            count = 0;
                        }
                    }
                }
            }
            finally { client.Stop(); }
        }
        finally
        {
            if (mix != IntPtr.Zero) Marshal.FreeCoTaskMem(mix);
            if (captureObject is not null) Marshal.ReleaseComObject(captureObject);
            if (clientObject is not null) Marshal.ReleaseComObject(clientObject);
            Marshal.ReleaseComObject(enumerator);
        }
    }

    private static short ToShort(float f) => (short)Math.Clamp((int)(f * 32767f), short.MinValue, short.MaxValue);

    private static void Check(int hr)
    {
        if (hr < 0) Marshal.ThrowExceptionForHR(hr);
    }

    // MARK: Core Audio interop

    private const int StreamFlagsLoopback = 0x00020000;
    private const int BufferFlagsSilent = 0x2;
    private static readonly Guid FloatSubtype = new("00000003-0000-0010-8000-00aa00389b71");

    private enum EDataFlow { Render = 0, Capture = 1 }
    private enum ERole { Console = 0, Multimedia = 1, Communications = 2 }
    private enum ShareMode { Shared = 0, Exclusive = 1 }
    [Flags] private enum ClsCtx { All = 0x17 }

    [StructLayout(LayoutKind.Sequential, Pack = 2)]
    private struct WaveFormatEx
    {
        public ushort Tag;
        public ushort Channels;
        public int SamplesPerSec;
        public int AvgBytesPerSec;
        public ushort BlockAlign;
        public ushort BitsPerSample;
        public ushort ExtraSize;
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class MMDeviceEnumerator { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(EDataFlow flow, int mask, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(EDataFlow flow, ERole role, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, ClsCtx context, IntPtr parameters, [MarshalAs(UnmanagedType.IUnknown)] out object instance);
    }

    [ComImport, Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioClient
    {
        [PreserveSig] int Initialize(ShareMode mode, int flags, long bufferDuration, long periodicity, IntPtr format, ref Guid session);
        [PreserveSig] int GetBufferSize(out uint frames);
        [PreserveSig] int GetStreamLatency(out long latency);
        [PreserveSig] int GetCurrentPadding(out uint frames);
        [PreserveSig] int IsFormatSupported(ShareMode mode, IntPtr format, out IntPtr closest);
        [PreserveSig] int GetMixFormat(out IntPtr format);
        [PreserveSig] int GetDevicePeriod(out long defaultPeriod, out long minimumPeriod);
        [PreserveSig] int Start();
        [PreserveSig] int Stop();
        [PreserveSig] int Reset();
        [PreserveSig] int SetEventHandle(IntPtr handle);
        [PreserveSig] int GetService(ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object service);
    }

    [ComImport, Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioCaptureClient
    {
        [PreserveSig] int GetBuffer(out IntPtr data, out uint frames, out int flags, out long devicePosition, out long qpcPosition);
        [PreserveSig] int ReleaseBuffer(uint frames);
        [PreserveSig] int GetNextPacketSize(out uint frames);
    }
}
