using System.Drawing.Imaging;
using Deskport.Core;
using static Deskport.Windows.Native;

namespace Deskport.Windows;

/// <summary>
/// For the phone's local cursor: samples the pointer ~60 times a second and reports its position on the
/// shared display (only when it changes) and its image (only when the cursor changes, e.g. arrow to I-beam).
/// </summary>
internal sealed class CursorTracker : IDisposable
{
    public event Action<CursorPosition>? Moved;
    public event Action<CursorShape>? ShapeChanged;

    /// <summary>The shared display, in physical pixels.</summary>
    public Rectangle Display { get; set; }

    private System.Threading.Timer? _timer;
    private CursorPosition? _last;
    private IntPtr _lastCursor;
    private int _busy;

    public void Start()
    {
        Stop();
        _last = null;
        _lastCursor = IntPtr.Zero;
        _timer = new System.Threading.Timer(_ => Tick(), null, 0, 16);
    }

    public void Stop()
    {
        _timer?.Dispose();
        _timer = null;
    }

    private void Tick()
    {
        if (Interlocked.Exchange(ref _busy, 1) == 1) return;
        try
        {
            var info = new CURSORINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<CURSORINFO>() };
            if (!GetCursorInfo(ref info)) return;
            var display = Display;
            if (display.Width <= 0 || display.Height <= 0) return;

            // Input points = physical pixels / scale (the phone sends relative moves in points).
            var scale = Math.Max(ScaleAt(display.Left + display.Width / 2, display.Top + display.Height / 2), 0.5);
            var p = info.ptScreenPos;
            var inside = display.Contains(p.X, p.Y);
            var position = new CursorPosition(
                Math.Round((p.X - display.Left) / (double)display.Width, 5),
                Math.Round((p.Y - display.Top) / (double)display.Height, 5),
                inside && (info.flags & CURSOR_SHOWING) != 0,
                Math.Round(display.Width / scale), Math.Round(display.Height / scale));
            if (position != _last) { _last = position; Moved?.Invoke(position); }

            if (info.hCursor != IntPtr.Zero && info.hCursor != _lastCursor)
            {
                _lastCursor = info.hCursor;
                if (Capture(info.hCursor, scale) is { } shape) ShapeChanged?.Invoke(shape);
            }
        }
        finally { Volatile.Write(ref _busy, 0); }
    }

    private static CursorShape? Capture(IntPtr cursor, double scale)
    {
        try
        {
            int hotX = 0, hotY = 0;
            if (GetIconInfo(cursor, out var ii))
            {
                hotX = ii.xHotspot; hotY = ii.yHotspot;
                if (ii.hbmMask != IntPtr.Zero) DeleteObject(ii.hbmMask);
                if (ii.hbmColor != IntPtr.Zero) DeleteObject(ii.hbmColor);
            }
            using var icon = Icon.FromHandle(cursor);
            using var bitmap = icon.ToBitmap();
            using var png = new MemoryStream();
            bitmap.Save(png, ImageFormat.Png);
            return new CursorShape(Convert.ToBase64String(png.ToArray()),
                bitmap.Width / scale, bitmap.Height / scale, hotX / scale, hotY / scale);
        }
        catch (Exception e) when (e is ArgumentException or System.Runtime.InteropServices.ExternalException) { return null; }
    }

    public void Dispose() => Stop();
}
