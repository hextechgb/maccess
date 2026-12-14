using System.Runtime.InteropServices;
using Deskport.Core;

namespace Deskport.Windows;

/// <summary>
/// "Fit the computer's screen to this phone" (opt-in on the phone): while it's connected, the streamed monitor
/// switches to a lower resolution so text is readable there. The change is temporary (CDS_FULLSCREEN, never
/// written to the registry): Windows puts the old mode back if Deskport exits, and Restore() does on disconnect.
/// </summary>
internal static class DisplayFitter
{
    private static string? _changedDevice;

    /// <returns>The new size in pixels, or null when nothing changed.</returns>
    public static (int Width, int Height)? Fit(Screen screen, int phoneLongSide)
    {
        Restore();   // always choose from the real mode
        var name = screen.DeviceName;
        var current = NewMode();
        if (!EnumDisplaySettings(name, ENUM_CURRENT_SETTINGS, ref current)) return null;

        var modes = new List<DEVMODE>();
        for (var i = 0; ; i++)
        {
            var m = NewMode();
            if (!EnumDisplaySettings(name, i, ref m)) break;
            if (m.dmBitsPerPel == current.dmBitsPerPel && m.dmDisplayOrientation == current.dmDisplayOrientation) modes.Add(m);
        }
        var pick = DisplayFit.Pick(Info(current), modes.Select(Info).ToList(), DpiScale(screen), phoneLongSide);
        if (pick < 0) return null;

        var mode = modes[pick];
        mode.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;
        if (ChangeDisplaySettingsEx(name, ref mode, IntPtr.Zero, CDS_FULLSCREEN, IntPtr.Zero) != DISP_CHANGE_SUCCESSFUL) return null;
        _changedDevice = name;
        return (mode.dmPelsWidth, mode.dmPelsHeight);
    }

    public static bool Active => _changedDevice is not null;

    /// <summary>Back to the mode saved in Windows Settings.</summary>
    public static void Restore()
    {
        if (_changedDevice is not { } name) return;
        _changedDevice = null;
        ChangeDisplaySettingsEx(name, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
    }

    private static DisplayModeInfo Info(DEVMODE m) => new(m.dmPelsWidth, m.dmPelsHeight, m.dmDisplayFrequency);

    private static DEVMODE NewMode() => new() { dmSize = (short)Marshal.SizeOf<DEVMODE>() };

    /// <summary>Windows display scaling for that monitor (1.0 = 100%). The app is per-monitor DPI aware.</summary>
    private static double DpiScale(Screen screen)
    {
        try
        {
            var center = new POINT { X = screen.Bounds.X + screen.Bounds.Width / 2, Y = screen.Bounds.Y + screen.Bounds.Height / 2 };
            var monitor = MonitorFromPoint(center, MONITOR_DEFAULTTONEAREST);
            if (GetDpiForMonitor(monitor, 0 /* MDT_EFFECTIVE_DPI */, out var dpi, out _) == 0 && dpi > 0) return dpi / 96.0;
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { }
        return 1.0;
    }

    // MARK: Win32

    private const int ENUM_CURRENT_SETTINGS = -1;
    private const int DM_PELSWIDTH = 0x80000, DM_PELSHEIGHT = 0x100000, DM_DISPLAYFREQUENCY = 0x400000;
    private const uint CDS_FULLSCREEN = 0x4;
    private const int DISP_CHANGE_SUCCESSFUL = 0;
    private const uint MONITOR_DEFAULTTONEAREST = 2;

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT { public int X, Y; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DEVMODE
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
        public int dmFields;
        public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
        public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
        public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int ChangeDisplaySettingsEx(string deviceName, ref DEVMODE devMode, IntPtr hwnd, uint flags, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int ChangeDisplaySettingsEx(string deviceName, IntPtr devMode, IntPtr hwnd, uint flags, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromPoint(POINT pt, uint flags);

    [DllImport("shcore.dll")]
    private static extern int GetDpiForMonitor(IntPtr monitor, int dpiType, out uint dpiX, out uint dpiY);
}
