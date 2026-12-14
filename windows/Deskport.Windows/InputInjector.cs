using System.Drawing;
using Deskport.Core;
using static Deskport.Windows.Native;

namespace Deskport.Windows;

/// <summary>Turns remote input into real Windows input with SendInput. Call from one thread at a time.</summary>
internal sealed class InputInjector
{
    public bool Enabled { get; set; } = true;
    public Rectangle Display { get; set; } = Screen.PrimaryScreen?.Bounds ?? new Rectangle(0, 0, 1920, 1080);

    private readonly HashSet<MouseButton> _buttonsDown = new();
    private readonly HashSet<ushort> _keysDown = new();
    private double _scrollX, _scrollY, _moveRemX, _moveRemY;

    public void Handle(InputEvent e)
    {
        if (!Enabled) return;
        switch (e)
        {
            case InputEvent.PointerMove m: MoveBy(m.Dx, m.Dy); break;
            case InputEvent.PointerAbsolute a: MoveTo(Display.Left + a.X * Display.Width, Display.Top + a.Y * Display.Height); break;
            case InputEvent.MouseDown d: Button(d.Button, down: true); break;
            case InputEvent.MouseUp u: Button(u.Button, down: false); break;
            case InputEvent.Click c: Click(c.Button, c.Modifiers); break;
            case InputEvent.Scroll s: Scroll(s.Dx, s.Dy); break;
            case InputEvent.Key k: Key(k.Hid, k.Down); break;
            case InputEvent.KeyPress p: KeyPress(p.Hid, p.Modifiers); break;
            case InputEvent.Text t: Type(t.String); break;
            case InputEvent.ReleaseAll: ReleaseAll(); break;
            case InputEvent.Zoom z: Zoom(z.Delta); break;
        }
    }

    // MARK: Pointer

    private void MoveBy(double dx, double dy)
    {
        GetCursorPos(out var p);
        var scale = ScaleAt(p.X, p.Y); // phone sends points; Windows wants physical pixels
        var x = p.X + dx * scale + _moveRemX;
        var y = p.Y + dy * scale + _moveRemY;
        var rx = Math.Round(x); var ry = Math.Round(y);
        _moveRemX = x - rx; _moveRemY = y - ry;
        MoveTo(rx, ry);
    }

    private void MoveTo(double x, double y)
    {
        x = Math.Clamp(x, Display.Left, Display.Right - 1);
        y = Math.Clamp(y, Display.Top, Display.Bottom - 1);
        int vx = GetSystemMetrics(SM_XVIRTUALSCREEN), vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
        int vw = Math.Max(1, GetSystemMetrics(SM_CXVIRTUALSCREEN) - 1), vh = Math.Max(1, GetSystemMetrics(SM_CYVIRTUALSCREEN) - 1);
        var nx = (int)Math.Round((x - vx) * 65535.0 / vw);
        var ny = (int)Math.Round((y - vy) * 65535.0 / vh);
        Send(Mouse(MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, nx, ny));
    }

    private void Button(MouseButton button, bool down)
    {
        var flag = (button, down) switch
        {
            (MouseButton.Left, true) => MOUSEEVENTF_LEFTDOWN,
            (MouseButton.Left, false) => MOUSEEVENTF_LEFTUP,
            (MouseButton.Right, true) => MOUSEEVENTF_RIGHTDOWN,
            (MouseButton.Right, false) => MOUSEEVENTF_RIGHTUP,
            (MouseButton.Middle, true) => MOUSEEVENTF_MIDDLEDOWN,
            _ => MOUSEEVENTF_MIDDLEUP,
        };
        Send(Mouse(flag));
        if (down) _buttonsDown.Add(button); else _buttonsDown.Remove(button);
    }

    /// <summary>Windows forms double-clicks from timing, so each tap is a plain click.</summary>
    private void Click(MouseButton button, Modifiers modifiers)
    {
        var held = PressModifiers(modifiers);
        Button(button, true);
        Button(button, false);
        ReleaseModifiers(held);
    }

    private void Scroll(double dx, double dy)
    {
        // ~40 px per wheel notch (120 units). Windows accepts fractional (high-resolution) wheel deltas.
        _scrollY += dy * 3; _scrollX += -dx * 3;
        var wy = (int)_scrollY; var wx = (int)_scrollX;
        _scrollY -= wy; _scrollX -= wx;
        if (wy != 0) Send(Mouse(MOUSEEVENTF_WHEEL, data: wy));
        if (wx != 0) Send(Mouse(MOUSEEVENTF_HWHEEL, data: wx));
    }

    /// Ctrl + one wheel notch per step: zooms browsers, Office, Explorer, most apps.
    private void Zoom(int delta)
    {
        if (delta == 0) return;
        Key(0xE0, true);   // HID left Control
        Send(Mouse(MOUSEEVENTF_WHEEL, data: Math.Sign(delta) * 120));
        Key(0xE0, false);
    }

    // MARK: Keyboard

    private void Key(ushort hid, bool down)
    {
        if (WindowsKeys.FromHid(hid) is not { } key) return;
        var flags = (key.Extended ? KEYEVENTF_EXTENDEDKEY : 0) | (down ? 0 : KEYEVENTF_KEYUP);
        Send(Keyboard(key.Vk, 0, flags));
        if (down) _keysDown.Add(hid); else _keysDown.Remove(hid);
    }

    public void KeyPress(ushort hid, Modifiers modifiers)
    {
        var held = PressModifiers(modifiers);
        Key(hid, true);
        Key(hid, false);
        ReleaseModifiers(held);
    }

    private static readonly Modifiers[] Order = { Modifiers.Control, Modifiers.Option, Modifiers.Shift, Modifiers.Command };

    private List<ushort> PressModifiers(Modifiers modifiers)
    {
        var pressed = new List<ushort>();
        foreach (var m in Order)
        {
            var hid = Hid.KeyFor(m);
            if (modifiers.HasFlag(m) && !_keysDown.Contains(hid)) { Key(hid, true); pressed.Add(hid); }
        }
        return pressed;
    }

    private void ReleaseModifiers(List<ushort> pressed)
    {
        for (var i = pressed.Count - 1; i >= 0; i--) Key(pressed[i], false);
    }

    public void Type(string text)
    {
        foreach (var ch in text)
        {
            if (ch == '\n' || ch == '\r') { KeyPress(Hid.Return, Modifiers.None); continue; }
            if (ch == '\t') { KeyPress(Hid.Tab, Modifiers.None); continue; }
            Send(Keyboard(0, ch, KEYEVENTF_UNICODE), Keyboard(0, ch, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP));
        }
    }

    public void ReleaseAll()
    {
        foreach (var b in _buttonsDown.ToList()) Button(b, false);
        foreach (var k in _keysDown.ToList()) Key(k, false);
        _scrollX = _scrollY = _moveRemX = _moveRemY = 0;
    }

    /// <summary>Nudges the pointer so a sleeping display wakes up.</summary>
    public void Jiggle()
    {
        Send(Mouse(MOUSEEVENTF_MOVE, 1, 0), Mouse(MOUSEEVENTF_MOVE, -1, 0));
    }
}
