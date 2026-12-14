using System.Text.Json;

namespace Deskport.Core;

/// <summary>
/// Remote input. JSON shape matches Swift's synthesized Codable for enums:
/// one key naming the case, whose value is an object of the labeled fields.
/// </summary>
public abstract record InputEvent
{
    public sealed record PointerMove(double Dx, double Dy) : InputEvent;
    public sealed record PointerAbsolute(double X, double Y) : InputEvent;
    public sealed record MouseDown(MouseButton Button) : InputEvent;
    public sealed record MouseUp(MouseButton Button) : InputEvent;
    public sealed record Click(MouseButton Button, int Count, Modifiers Modifiers) : InputEvent;
    public sealed record Scroll(double Dx, double Dy) : InputEvent;
    public sealed record Key(ushort Hid, bool Down) : InputEvent;
    public sealed record KeyPress(ushort Hid, Modifiers Modifiers) : InputEvent;
    public sealed record Text(string String) : InputEvent;
    public sealed record ReleaseAll : InputEvent;
    /// <summary>Pinch: +1 zoom in, -1 zoom out.</summary>
    public sealed record Zoom(int Delta) : InputEvent;

    public byte[] ToJson() => JsonCase.Write(w =>
    {
        switch (this)
        {
            case PointerMove e: w.Case("pointerMove", o => { o.WriteNumber("dx", e.Dx); o.WriteNumber("dy", e.Dy); }); break;
            case PointerAbsolute e: w.Case("pointerAbsolute", o => { o.WriteNumber("x", e.X); o.WriteNumber("y", e.Y); }); break;
            case MouseDown e: w.Case("mouseDown", o => o.WriteString("button", ButtonName(e.Button))); break;
            case MouseUp e: w.Case("mouseUp", o => o.WriteString("button", ButtonName(e.Button))); break;
            case Click e: w.Case("click", o => { o.WriteString("button", ButtonName(e.Button)); o.WriteNumber("count", e.Count); o.WriteNumber("modifiers", (byte)e.Modifiers); }); break;
            case Scroll e: w.Case("scroll", o => { o.WriteNumber("dx", e.Dx); o.WriteNumber("dy", e.Dy); }); break;
            case Key e: w.Case("key", o => { o.WriteNumber("hid", e.Hid); o.WriteBoolean("down", e.Down); }); break;
            case KeyPress e: w.Case("keyPress", o => { o.WriteNumber("hid", e.Hid); o.WriteNumber("modifiers", (byte)e.Modifiers); }); break;
            case Text e: w.Case("text", o => o.WriteString("string", e.String)); break;
            case ReleaseAll: w.Case("releaseAll", _ => { }); break;
            case Zoom e: w.Case("zoom", o => o.WriteNumber("delta", e.Delta)); break;
        }
    });

    public static InputEvent? Parse(ReadOnlySpan<byte> json)
    {
        if (!JsonCase.TryRead(json, out var name, out var o)) return null;
        try
        {
            return name switch
            {
                "pointerMove" => new PointerMove(o.GetProperty("dx").GetDouble(), o.GetProperty("dy").GetDouble()),
                "pointerAbsolute" => new PointerAbsolute(o.GetProperty("x").GetDouble(), o.GetProperty("y").GetDouble()),
                "mouseDown" => new MouseDown(ParseButton(o.GetProperty("button").GetString())),
                "mouseUp" => new MouseUp(ParseButton(o.GetProperty("button").GetString())),
                "click" => new Click(ParseButton(o.GetProperty("button").GetString()), o.GetProperty("count").GetInt32(),
                                     (Modifiers)o.GetProperty("modifiers").GetByte()),
                "scroll" => new Scroll(o.GetProperty("dx").GetDouble(), o.GetProperty("dy").GetDouble()),
                "key" => new Key(o.GetProperty("hid").GetUInt16(), o.GetProperty("down").GetBoolean()),
                "keyPress" => new KeyPress(o.GetProperty("hid").GetUInt16(), (Modifiers)o.GetProperty("modifiers").GetByte()),
                "text" => new Text(o.GetProperty("string").GetString() ?? ""),
                "releaseAll" => new ReleaseAll(),
                "zoom" => new Zoom(o.GetProperty("delta").GetInt32()),
                _ => null,
            };
        }
        catch (Exception e) when (e is KeyNotFoundException or InvalidOperationException or FormatException)
        {
            return null;
        }
    }

    internal static string ButtonName(MouseButton b) => b switch
    {
        MouseButton.Right => "right", MouseButton.Middle => "middle", _ => "left",
    };
    internal static MouseButton ParseButton(string? s) => s switch
    {
        "right" => MouseButton.Right, "middle" => MouseButton.Middle, _ => MouseButton.Left,
    };
}

public abstract record ControlCommand
{
    public sealed record SelectDisplay(uint Id) : ControlCommand;
    public sealed record SetQuality(StreamQuality Quality) : ControlCommand;
    public sealed record RequestKeyframe : ControlCommand;
    public sealed record SleepDisplay : ControlCommand;
    public sealed record Wake : ControlCommand;
    public sealed record Lock : ControlCommand;
    public sealed record Unlock(string Password) : ControlCommand;
    public sealed record LocalCursor(bool Enabled) : ControlCommand;
    public sealed record Audio(bool Enabled) : ControlCommand;
    /// <summary>Opt-in: drop to a phone-readable resolution while connected. LongSide: phone screen, points.</summary>
    public sealed record FitDisplay(bool Enabled, int LongSide) : ControlCommand;

    public byte[] ToJson() => JsonCase.Write(w =>
    {
        switch (this)
        {
            case SelectDisplay c: w.Case("selectDisplay", o => o.WriteNumber("id", c.Id)); break;
            case SetQuality c: w.Case("setQuality", o => o.WriteString("quality", StreamQualityInfo.Name(c.Quality))); break;
            case RequestKeyframe: w.Case("requestKeyframe", _ => { }); break;
            case SleepDisplay: w.Case("sleepDisplay", _ => { }); break;
            case Wake: w.Case("wake", _ => { }); break;
            case Lock: w.Case("lock", _ => { }); break;
            case Unlock c: w.Case("unlock", o => o.WriteString("password", c.Password)); break;
            case LocalCursor c: w.Case("localCursor", o => o.WriteBoolean("enabled", c.Enabled)); break;
            case Audio c: w.Case("audio", o => o.WriteBoolean("enabled", c.Enabled)); break;
            case FitDisplay c: w.Case("fitDisplay", o => { o.WriteBoolean("enabled", c.Enabled); o.WriteNumber("longSide", c.LongSide); }); break;
        }
    });

    public static ControlCommand? Parse(ReadOnlySpan<byte> json)
    {
        if (!JsonCase.TryRead(json, out var name, out var o)) return null;
        try
        {
            return name switch
            {
                "selectDisplay" => new SelectDisplay(o.GetProperty("id").GetUInt32()),
                "setQuality" => new SetQuality(StreamQualityInfo.Parse(o.GetProperty("quality").GetString() ?? "")),
                "requestKeyframe" => new RequestKeyframe(),
                "sleepDisplay" => new SleepDisplay(),
                "wake" => new Wake(),
                "lock" => new Lock(),
                "unlock" => new Unlock(o.GetProperty("password").GetString() ?? ""),
                "localCursor" => new LocalCursor(o.GetProperty("enabled").GetBoolean()),
                "audio" => new Audio(o.GetProperty("enabled").GetBoolean()),
                "fitDisplay" => new FitDisplay(o.GetProperty("enabled").GetBoolean(), o.GetProperty("longSide").GetInt32()),
                _ => null,
            };
        }
        catch (Exception e) when (e is KeyNotFoundException or InvalidOperationException or FormatException)
        {
            return null;
        }
    }
}

internal static class JsonCase
{
    internal readonly struct Writer
    {
        private readonly Utf8JsonWriter _w;
        public Writer(Utf8JsonWriter w) => _w = w;
        public void Case(string name, Action<Utf8JsonWriter> fields)
        {
            _w.WriteStartObject();
            _w.WriteStartObject(name);
            fields(_w);
            _w.WriteEndObject();
            _w.WriteEndObject();
        }
    }

    public static byte[] Write(Action<Writer> body)
    {
        using var buffer = new MemoryStream();
        using (var w = new Utf8JsonWriter(buffer)) body(new Writer(w));
        return buffer.ToArray();
    }

    public static bool TryRead(ReadOnlySpan<byte> json, out string name, out JsonElement fields)
    {
        name = ""; fields = default;
        try
        {
            using var doc = JsonDocument.Parse(json.ToArray());
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return false;
            foreach (var p in doc.RootElement.EnumerateObject())
            {
                if (p.Value.ValueKind != JsonValueKind.Object) return false;
                name = p.Name;
                fields = p.Value.Clone();
                return true;
            }
            return false;
        }
        catch (JsonException) { return false; }
    }
}
