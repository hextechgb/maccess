using System.Diagnostics;
using System.Drawing;
using Deskport.Core;

namespace Deskport.Windows;

/// <summary>
/// Captures one monitor and encodes low-latency H.264 by running FFmpeg (ddagrab + the best hardware encoder),
/// then splits its Annex-B output into frames for the wire.
/// </summary>
internal sealed class ScreenStreamer : IDisposable
{
    public event Action<byte[]>? Format;        // videoFormat payload
    public event Action<byte[]>? Frame;         // videoFrame payload (sent synchronously: natural backpressure)
    public event Action<string>? Problem;

    private Process? _ffmpeg;
    private CancellationTokenSource? _cts;
    private readonly object _lock = new();
    private static string? _encoder;
    private static readonly Stopwatch Clock = Stopwatch.StartNew();

    public static string? FindFfmpeg()
    {
        var local = Path.Combine(AppContext.BaseDirectory, "ffmpeg.exe");
        if (File.Exists(local)) return local;
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
        {
            try
            {
                var candidate = Path.Combine(dir.Trim(), "ffmpeg.exe");
                if (File.Exists(candidate)) return candidate;
            }
            catch (ArgumentException) { }
        }
        return null;
    }

    /// <summary>Starts (or restarts) streaming. Restarting always begins with a keyframe.</summary>
    public void Start(int displayIndex, Rectangle bounds, StreamQuality quality, bool drawMouse = true, double bitrateScale = 1)
    {
        Stop();
        var ffmpeg = FindFfmpeg();
        if (ffmpeg is null) { Problem?.Invoke("ffmpeg.exe is missing from the Deskport folder. Download Deskport again."); return; }

        var cts = new CancellationTokenSource();
        lock (_lock) _cts = cts;
        _ = Task.Run(() => RunLoop(ffmpeg, displayIndex, bounds, quality, drawMouse, bitrateScale, cts.Token));
    }

    public void Stop()
    {
        lock (_lock)
        {
            _cts?.Cancel();
            _cts = null;
            try { if (_ffmpeg is { HasExited: false }) _ffmpeg.Kill(); } catch (InvalidOperationException) { }
            _ffmpeg = null;
        }
    }

    private async Task RunLoop(string ffmpeg, int displayIndex, Rectangle bounds, StreamQuality quality, bool drawMouse, double bitrateScale, CancellationToken ct)
    {
        _encoder ??= await PickEncoder(ffmpeg);
        var useDesktopDuplication = true;
        while (!ct.IsCancellationRequested)
        {
            var started = Stopwatch.StartNew();
            var error = await RunOnce(ffmpeg, Arguments(displayIndex, bounds, quality, useDesktopDuplication, drawMouse, bitrateScale), ct);
            if (ct.IsCancellationRequested) return;

            // Desktop Duplication isn't available (old FFmpeg, RDP, some drivers): fall back to GDI capture.
            if (useDesktopDuplication && started.Elapsed < TimeSpan.FromSeconds(3)) useDesktopDuplication = false;
            if (!string.IsNullOrWhiteSpace(error)) Problem?.Invoke("Capture restarted: " + error.Trim().Split('\n')[^1]);
            // The lock screen and UAC prompts can't be captured by a normal app; keep retrying until they're gone.
            try { await Task.Delay(2000, ct); } catch (TaskCanceledException) { return; }
        }
    }

    private async Task<string> RunOnce(string ffmpeg, string args, CancellationToken ct)
    {
        var psi = new ProcessStartInfo(ffmpeg, args)
        {
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
        };
        using var process = Process.Start(psi);
        if (process is null) return "could not start FFmpeg";
        lock (_lock) _ffmpeg = process;
        var stderr = process.StandardError.ReadToEndAsync(ct);

        var parser = new AnnexBParser();
        var assembler = new AccessUnitAssembler();
        byte[]? lastFormat = null;
        var buffer = new byte[256 * 1024];
        var stdout = process.StandardOutput.BaseStream;
        try
        {
            while (!ct.IsCancellationRequested)
            {
                var n = await stdout.ReadAsync(buffer, ct);
                if (n == 0) break;
                foreach (var nal in parser.Push(buffer.AsSpan(0, n)))
                {
                    if (assembler.Add(nal) is not { } frame) continue;
                    if (frame.IsKeyframe && frame.Sps is { } sps && frame.Pps is { } pps)
                    {
                        var format = H264.FormatPayload(sps, pps);
                        if (lastFormat is null || !format.AsSpan().SequenceEqual(lastFormat))
                        {
                            lastFormat = format;
                            Format?.Invoke(format);
                        }
                    }
                    if (lastFormat is null) continue; // wait for the first keyframe
                    Frame?.Invoke(frame.ToFramePayload(Clock.ElapsedTicks * 1_000_000 / Stopwatch.Frequency));
                }
            }
        }
        catch (OperationCanceledException) { }
        catch (IOException) { }
        finally
        {
            try { if (!process.HasExited) process.Kill(); } catch (InvalidOperationException) { }
        }
        try { return await stderr; } catch (OperationCanceledException) { return ""; }
    }

    private static (int W, int H) Fit(Rectangle bounds, StreamQuality quality)
    {
        double w = bounds.Width, h = bounds.Height;
        var fit = Math.Min(1.0, Math.Min(StreamQualityInfo.MaxDimension(quality) / Math.Max(w, h), 2160.0 / Math.Min(w, h)));
        return ((int)(w * fit) & ~1, (int)(h * fit) & ~1);
    }

    private static string Arguments(int displayIndex, Rectangle bounds, StreamQuality quality, bool desktopDuplication, bool drawMouse, double bitrateScale)
    {
        var mouse = drawMouse ? 1 : 0;
        var fps = StreamQualityInfo.Fps(quality);
        var bitrate = (int)(StreamQualityInfo.Bitrate(quality) * Math.Clamp(bitrateScale, RateController.Floor, 1));
        var (w, h) = Fit(bounds, quality);

        var input = desktopDuplication
            ? $"-f lavfi -i ddagrab=output_idx={displayIndex}:framerate={fps}:draw_mouse={mouse}"
            : $"-f gdigrab -framerate {fps} -offset_x {bounds.X} -offset_y {bounds.Y} -video_size {bounds.Width}x{bounds.Height} -draw_mouse {mouse} -i desktop";
        var encoder = _encoder ?? "h264_mf";
        var pixfmt = PixelFormat(encoder);
        // BT.709 matrix, limited range: what the phone expects. FFmpeg's default is BT.601 untagged,
        // which shows up on the phone as grey blacks and faded colours.
        var scale = $"scale={w}:{h}:flags=bicubic:out_color_matrix=bt709:out_range=tv,format={pixfmt}";
        var filter = desktopDuplication
            ? $"hwdownload,format=bgra,{scale}"
            : scale;

        var tuning = encoder switch
        {
            "h264_nvenc" => "-preset p1 -tune ull -zerolatency 1 -rc cbr -profile:v high",
            "h264_qsv" => "-preset veryfast -look_ahead 0 -async_depth 1 -profile:v high",
            "h264_amf" => "-usage ultralowlatency -quality speed -rc cbr -profile:v high",
            "libx264" => "-preset ultrafast -tune zerolatency -profile:v high",
            // Windows' built-in Media Foundation encoder: in every copy of Windows 10/11.
            "h264_mf" => "-scenario display_remoting -rate_control cbr",
            // Cisco OpenH264 (constrained baseline only).
            _ => "-allow_skip_frames 1",
        };

        return string.Join(' ',
            "-hide_banner -loglevel error -fflags nobuffer -probesize 32",
            input,
            $"-vf \"{filter}\"",
            $"-c:v {encoder} {tuning} -bf 0 -g {fps * 10}",
            $"-b:v {bitrate} -maxrate {bitrate} -bufsize {bitrate / 4}",
            "-colorspace bt709 -color_primaries bt709 -color_trc bt709 -color_range tv",
            "-bsf:v \"h264_metadata=aud=insert:video_full_range_flag=0:colour_primaries=1:transfer_characteristics=1:matrix_coefficients=1,dump_extra=freq=keyframe\"",
            "-flush_packets 1 -f h264 pipe:1");
    }

    /// <summary>
    /// First encoder that works on this PC: the GPU's (NVIDIA, Intel, AMD), else x264 if this FFmpeg has it,
    /// else Windows' own Media Foundation encoder, else OpenH264. The bundled FFmpeg is the LGPL build (no x264).
    /// </summary>
    private static Task<string> PickEncoder(string ffmpeg) => Task.Run(() =>
    {
        foreach (var candidate in new[] { "h264_nvenc", "h264_qsv", "h264_amf", "libx264", "h264_mf", "libopenh264" })
        {
            var psi = new ProcessStartInfo(ffmpeg,
                $"-hide_banner -loglevel error -f lavfi -i color=black:s=640x360:d=0.2 -frames:v 3 -pix_fmt {PixelFormat(candidate)} -c:v {candidate} -f null -")
            { UseShellExecute = false, CreateNoWindow = true, RedirectStandardError = true };
            try
            {
                using var p = Process.Start(psi);
                if (p is null) continue;
                _ = p.StandardError.ReadToEndAsync();
                if (!p.WaitForExit(8000)) { p.Kill(); continue; }
                if (p.ExitCode == 0) return candidate;
            }
            catch (System.ComponentModel.Win32Exception) { }
        }
        return "h264_mf";
    });

    private static string PixelFormat(string encoder) => encoder == "libopenh264" ? "yuv420p" : "nv12";

    public static string? ActiveEncoder => _encoder;

    public void Dispose() => Stop();
}
