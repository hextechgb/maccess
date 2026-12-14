using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Deskport.Core;

/// <summary>Wire constants. See docs/PROTOCOL.md.</summary>
public static class Wire
{
    public const int ProtocolVersion = 2;
    public const int DefaultPort = 52700;
    public const int MaxFrame = 64 * 1024 * 1024;
    public const string UrlScheme = "deskport";
    /// <summary>Clipboard text larger than this (UTF-16 characters) isn't synced.</summary>
    public const int MaxClipboardChars = 1_000_000;

    internal static readonly JsonSerializerOptions Json = new()
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.Never,
    };
}

public enum MessageKind : byte
{
    Hello = 1,
    ServerInfo = 2,
    Pair = 3,
    PairResult = 4,
    Error = 5,
    VideoFormat = 10,
    VideoFrame = 11,
    Input = 20,
    Control = 30,
    Ping = 40,
    Pong = 41,
    Clipboard = 50,
    Cursor = 60,
    CursorShape = 61,
    FileOffer = 70,     // either way: FileOffer, then chunks, then FileEnd
    FileChunk = 71,     // either way: [UInt32 id, big-endian][bytes]
    FileEnd = 72,
    FileResult = 73,    // receiver -> sender
    Audio = 80,         // host -> phone: [UInt8 1][UInt8 channels][UInt32 BE rate][Int16 LE interleaved]
}

/// <summary>The computer's sound for the phone. Same layout as AudioPacket in Shared/Wire.swift.</summary>
public static class AudioPacket
{
    public const byte Pcm16 = 1;

    public static byte[] Encode(int channels, int sampleRate, ReadOnlySpan<short> samples)
    {
        var output = new byte[6 + samples.Length * 2];
        output[0] = Pcm16;
        output[1] = (byte)channels;
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(output.AsSpan(2), (uint)sampleRate);
        for (var i = 0; i < samples.Length; i++)
            System.Buffers.Binary.BinaryPrimitives.WriteInt16LittleEndian(output.AsSpan(6 + i * 2), samples[i]);
        return output;
    }
}

[Flags]
public enum Modifiers : byte
{
    None = 0,
    Command = 1,   // ⌘ on Mac, Win key on Windows
    Option = 2,    // ⌥ / Alt
    Control = 4,
    Shift = 8,
    Function = 16,
}

public enum MouseButton { Left, Right, Middle }

public enum StreamQuality { Saver, Balanced, Sharp, Native }

public static class StreamQualityInfo
{
    public static string Name(StreamQuality q) => q.ToString().ToLowerInvariant();
    public static StreamQuality Parse(string s) => s switch
    {
        "saver" => StreamQuality.Saver,
        "sharp" => StreamQuality.Sharp,
        "native" => StreamQuality.Native,
        _ => StreamQuality.Balanced,
    };
    public static int MaxDimension(StreamQuality q) => q switch
    {
        StreamQuality.Saver => 1280, StreamQuality.Balanced => 1920, StreamQuality.Sharp => 2560, _ => 3456,
    };
    public static int Fps(StreamQuality q) => q == StreamQuality.Saver ? 30 : 60;
    public static int Bitrate(StreamQuality q) => q switch
    {
        StreamQuality.Saver => 2_500_000, StreamQuality.Balanced => 8_000_000,
        StreamQuality.Sharp => 14_000_000, _ => 24_000_000,
    };
}

// MARK: - JSON messages

public sealed record HelloMessage(
    [property: JsonPropertyName("protocolVersion")] int ProtocolVersion,
    [property: JsonPropertyName("deviceName")] string DeviceName);

public sealed record PairMessage(
    [property: JsonPropertyName("token")] string Token,
    [property: JsonPropertyName("deviceName")] string DeviceName);

public sealed record PairResultMessage(
    [property: JsonPropertyName("ok")] bool Ok,
    [property: JsonPropertyName("message")] string? Message);

public sealed record ErrorMessage([property: JsonPropertyName("message")] string Message);

public sealed record DisplayInfo(
    [property: JsonPropertyName("id")] uint Id,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("width")] int Width,
    [property: JsonPropertyName("height")] int Height);

public sealed record ServerInfo(
    [property: JsonPropertyName("macName")] string HostName,
    [property: JsonPropertyName("os")] string Os,
    [property: JsonPropertyName("displays")] IReadOnlyList<DisplayInfo> Displays,
    [property: JsonPropertyName("activeDisplayID")] uint ActiveDisplayId,
    [property: JsonPropertyName("inputAllowed")] bool InputAllowed,
    [property: JsonPropertyName("quality")] string Quality,
    [property: JsonPropertyName("hosts")] IReadOnlyList<string>? Hosts = null,
    [property: JsonPropertyName("macs")] IReadOnlyList<string>? Macs = null);

/// <summary>Clipboard text, either direction. <c>Paste</c> (phone to host only): paste it right away.</summary>
public sealed record ClipboardMessage(
    [property: JsonPropertyName("text")] string Text,
    [property: JsonPropertyName("paste")] bool Paste = false);

/// <summary>Pointer position, 0…1 on the shared display; W/H = display size in input points.</summary>
public sealed record CursorPosition(
    [property: JsonPropertyName("x")] double X,
    [property: JsonPropertyName("y")] double Y,
    [property: JsonPropertyName("visible")] bool Visible,
    [property: JsonPropertyName("w")] double W,
    [property: JsonPropertyName("h")] double H);

/// <summary>Pointer image (base64 PNG); sizes and hotspot in input points.</summary>
public sealed record CursorShape(
    [property: JsonPropertyName("png")] string Png,
    [property: JsonPropertyName("width")] double Width,
    [property: JsonPropertyName("height")] double Height,
    [property: JsonPropertyName("hotX")] double HotX,
    [property: JsonPropertyName("hotY")] double HotY);

public static class JsonMessage
{
    public static byte[] Encode<T>(T value) => JsonSerializer.SerializeToUtf8Bytes(value, Wire.Json);
    public static T? Decode<T>(ReadOnlySpan<byte> json)
    {
        try { return JsonSerializer.Deserialize<T>(json, Wire.Json); }
        catch (JsonException) { return default; }
    }
}

// MARK: - Pairing code

public sealed record PairingCode(
    [property: JsonPropertyName("v")] int V,
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("os")] string Os,
    [property: JsonPropertyName("port")] int Port,
    [property: JsonPropertyName("hostKey")] string HostKey,
    [property: JsonPropertyName("token")] string Token,
    [property: JsonPropertyName("hosts")] IReadOnlyList<string> Hosts)
{
    public string ToUrl() => $"{Wire.UrlScheme}://pair?d={Base64Url.Encode(JsonMessage.Encode(this))}";

    public static PairingCode? Parse(string text)
    {
        text = text.Trim();
        var prefix = $"{Wire.UrlScheme}://pair?";
        if (text.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
        {
            foreach (var part in text[prefix.Length..].Split('&'))
            {
                if (part.StartsWith("d=") && Base64Url.TryDecode(Uri.UnescapeDataString(part[2..]), out var json))
                    return JsonMessage.Decode<PairingCode>(json);
            }
            return null;
        }
        return JsonMessage.Decode<PairingCode>(Encoding.UTF8.GetBytes(text));
    }
}

public static class Base64Url
{
    public static string Encode(byte[] data) =>
        Convert.ToBase64String(data).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    public static bool TryDecode(string s, out byte[] data)
    {
        var b = s.Replace('-', '+').Replace('_', '/');
        while (b.Length % 4 != 0) b += "=";
        try { data = Convert.FromBase64String(b); return true; }
        catch (FormatException) { data = Array.Empty<byte>(); return false; }
    }
}
