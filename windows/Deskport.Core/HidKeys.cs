namespace Deskport.Core;

/// <summary>USB HID keyboard usage ids (page 7): the platform-neutral key codes on the wire.</summary>
public static class Hid
{
    public const ushort A = 0x04, V = 0x19, Z = 0x1D, One = 0x1E, Zero = 0x27;
    public const ushort Return = 0x28, Escape = 0x29, Backspace = 0x2A, Tab = 0x2B, Space = 0x2C;
    public const ushort Minus = 0x2D, Equal = 0x2E, LeftBracket = 0x2F, RightBracket = 0x30, Backslash = 0x31;
    public const ushort Semicolon = 0x33, Quote = 0x34, Grave = 0x35, Comma = 0x36, Period = 0x37, Slash = 0x38;
    public const ushort CapsLock = 0x39, F1 = 0x3A, F12 = 0x45, PrintScreen = 0x46;
    public const ushort Insert = 0x49, Home = 0x4A, PageUp = 0x4B, DeleteForward = 0x4C, End = 0x4D, PageDown = 0x4E;
    public const ushort Right = 0x4F, Left = 0x50, Down = 0x51, Up = 0x52;
    public const ushort LeftControl = 0xE0, LeftShift = 0xE1, LeftAlt = 0xE2, LeftGui = 0xE3;
    public const ushort RightControl = 0xE4, RightShift = 0xE5, RightAlt = 0xE6, RightGui = 0xE7;

    public static ushort Letter(char c) => (ushort)(A + (char.ToLowerInvariant(c) - 'a'));

    public static Modifiers? ModifierFor(ushort hid) => hid switch
    {
        LeftGui or RightGui => Modifiers.Command,
        LeftAlt or RightAlt => Modifiers.Option,
        LeftControl or RightControl => Modifiers.Control,
        LeftShift or RightShift => Modifiers.Shift,
        _ => null,
    };

    public static ushort KeyFor(Modifiers m) => m switch
    {
        Modifiers.Command => LeftGui,
        Modifiers.Option => LeftAlt,
        Modifiers.Control => LeftControl,
        _ => LeftShift,
    };
}

/// <summary>HID usage → Windows virtual-key code, plus whether it needs KEYEVENTF_EXTENDEDKEY.</summary>
public static class WindowsKeys
{
    public static (ushort Vk, bool Extended)? FromHid(ushort hid)
    {
        if (hid >= Hid.A && hid <= Hid.Z) return ((ushort)('A' + (hid - Hid.A)), false);
        if (hid >= Hid.One && hid <= 0x26) return ((ushort)('1' + (hid - Hid.One)), false);
        if (hid == Hid.Zero) return ('0', false);
        if (hid >= Hid.F1 && hid <= Hid.F12) return ((ushort)(0x70 + (hid - Hid.F1)), false);
        return hid switch
        {
            Hid.Return => (0x0D, false),
            Hid.Escape => (0x1B, false),
            Hid.Backspace => (0x08, false),
            Hid.Tab => (0x09, false),
            Hid.Space => (0x20, false),
            Hid.Minus => (0xBD, false),
            Hid.Equal => (0xBB, false),
            Hid.LeftBracket => (0xDB, false),
            Hid.RightBracket => (0xDD, false),
            Hid.Backslash => (0xDC, false),
            Hid.Semicolon => (0xBA, false),
            Hid.Quote => (0xDE, false),
            Hid.Grave => (0xC0, false),
            Hid.Comma => (0xBC, false),
            Hid.Period => (0xBE, false),
            Hid.Slash => (0xBF, false),
            Hid.CapsLock => (0x14, false),
            Hid.PrintScreen => (0x2C, true),
            Hid.Insert => (0x2D, true),
            Hid.Home => (0x24, true),
            Hid.PageUp => (0x21, true),
            Hid.DeleteForward => (0x2E, true),
            Hid.End => (0x23, true),
            Hid.PageDown => (0x22, true),
            Hid.Right => (0x27, true),
            Hid.Left => (0x25, true),
            Hid.Down => (0x28, true),
            Hid.Up => (0x26, true),
            Hid.LeftControl => (0xA2, false),
            Hid.LeftShift => (0xA0, false),
            Hid.LeftAlt => (0xA4, false),
            Hid.LeftGui => (0x5B, true),
            Hid.RightControl => (0xA3, true),
            Hid.RightShift => (0xA1, false),
            Hid.RightAlt => (0xA5, true),
            Hid.RightGui => (0x5C, true),
            _ => null,
        };
    }
}
