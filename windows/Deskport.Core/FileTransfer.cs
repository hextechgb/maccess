using System.Buffers.Binary;
using System.Text.Json.Serialization;

namespace Deskport.Core;

public sealed record FileOffer(
    [property: JsonPropertyName("id")] uint Id,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("size")] long Size);

public sealed record FileEnd([property: JsonPropertyName("id")] uint Id);

public sealed record FileResult(
    [property: JsonPropertyName("id")] uint Id,
    [property: JsonPropertyName("ok")] bool Ok,
    [property: JsonPropertyName("message")] string? Message = null);

/// <summary>File transfer helpers, same rules as Shared/FileTransfer.swift.</summary>
public static class FileTransfer
{
    public const long MaxBytes = 4L * 1024 * 1024 * 1024;
    public const int ChunkBytes = 128 * 1024;

    public static byte[] Chunk(uint id, ReadOnlySpan<byte> bytes)
    {
        var output = new byte[4 + bytes.Length];
        BinaryPrimitives.WriteUInt32BigEndian(output, id);
        bytes.CopyTo(output.AsSpan(4));
        return output;
    }

    public static bool TryParseChunk(ReadOnlyMemory<byte> data, out uint id, out ReadOnlyMemory<byte> bytes)
    {
        id = 0; bytes = default;
        if (data.Length < 4) return false;
        id = BinaryPrimitives.ReadUInt32BigEndian(data.Span);
        bytes = data[4..];
        return true;
    }

    /// <summary>A bare file name that can't escape the folder, hide itself or upset Windows.</summary>
    public static string SafeName(string raw)
    {
        var last = raw.Split('/', '\\').LastOrDefault(s => s.Length > 0) ?? "";
        var name = new string(last.Where(c => !char.IsControl(c) && ":*?\"<>|".IndexOf(c) < 0).ToArray()).Trim();
        name = name.TrimStart('.').TrimEnd('.', ' ');
        if (name.Length == 0) name = "File";
        var stem = Path.GetFileNameWithoutExtension(name).ToUpperInvariant();
        string[] reserved = ["CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "LPT1", "LPT2", "LPT3"];
        if (reserved.Contains(stem)) name = "_" + name;
        return name.Length > 200 ? name[..200] : name;
    }

    /// <summary><c>name</c>, or <c>name 2.ext</c>, <c>name 3.ext</c>… whichever is free.</summary>
    public static string UniquePath(string folder, string name)
    {
        var stem = Path.GetFileNameWithoutExtension(name);
        var ext = Path.GetExtension(name);
        var path = Path.Combine(folder, name);
        for (var n = 2; File.Exists(path); n++) path = Path.Combine(folder, $"{stem} {n}{ext}");
        return path;
    }

    /// <summary>Streams one file; awaiting each send gives backpressure. Returns false when cancelled or failed.</summary>
    public static async Task SendAsync(string path, uint id, Func<MessageKind, byte[], Task> send,
        Action<long, long>? progress, CancellationToken ct)
    {
        await using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, ChunkBytes, useAsync: true);
        var size = file.Length;
        if (size > MaxBytes) throw new IOException("Files over 4 GB can't be sent.");
        await send(MessageKind.FileOffer, JsonMessage.Encode(new FileOffer(id, SafeName(Path.GetFileName(path)), size)));
        var buffer = new byte[ChunkBytes];
        long sent = 0;
        int read;
        while ((read = await file.ReadAsync(buffer, ct)) > 0)
        {
            await send(MessageKind.FileChunk, Chunk(id, buffer.AsSpan(0, read)));
            sent += read;
            progress?.Invoke(sent, size);
        }
        await send(MessageKind.FileEnd, JsonMessage.Encode(new FileEnd(id)));
    }
}

/// <summary>Receives files into a folder. Messages for one connection arrive in order on one task.</summary>
public sealed class FileReceiver(string folder, Action<FileResult> reply)
{
    private sealed class Incoming(FileStream stream, string temp, string name, long size)
    {
        public FileStream Stream { get; } = stream;
        public string Temp { get; } = temp;
        public string Name { get; } = name;
        public long Size { get; } = size;
        public long Received;
    }

    private readonly Dictionary<uint, Incoming> _open = new();
    public string Folder { get; } = folder;
    public event Action<string>? Saved;   // full path

    public void Handle(MessageKind kind, ReadOnlyMemory<byte> data)
    {
        switch (kind)
        {
            case MessageKind.FileOffer:
                if (JsonMessage.Decode<FileOffer>(data.Span) is { } offer) Start(offer);
                break;
            case MessageKind.FileChunk:
                if (!FileTransfer.TryParseChunk(data, out var id, out var bytes) || !_open.TryGetValue(id, out var file)) return;
                file.Received += bytes.Length;
                if (file.Received > file.Size) { Fail(id, "The file was bigger than announced."); return; }
                try { file.Stream.Write(bytes.Span); }
                catch (IOException e) { Fail(id, "Couldn't write the file: " + e.Message); }
                break;
            case MessageKind.FileEnd:
                if (JsonMessage.Decode<FileEnd>(data.Span) is not { } end || !_open.Remove(end.Id, out var done)) return;
                done.Stream.Dispose();
                if (done.Received != done.Size)
                {
                    TryDelete(done.Temp);
                    reply(new FileResult(end.Id, false, "The file arrived incomplete."));
                    return;
                }
                try
                {
                    Directory.CreateDirectory(Folder);
                    var target = FileTransfer.UniquePath(Folder, done.Name);
                    File.Move(done.Temp, target);
                    reply(new FileResult(end.Id, true, Path.GetFileName(target)));
                    Saved?.Invoke(target);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    TryDelete(done.Temp);
                    reply(new FileResult(end.Id, false, "Couldn't save the file: " + e.Message));
                }
                break;
        }
    }

    private void Start(FileOffer offer)
    {
        if (offer.Size < 0 || offer.Size > FileTransfer.MaxBytes)
        {
            reply(new FileResult(offer.Id, false, "Files over 4 GB can't be sent."));
            return;
        }
        if (_open.Remove(offer.Id, out var old)) Discard(old);
        var temp = Path.Combine(Path.GetTempPath(), $"deskport-{Guid.NewGuid():N}.part");
        try
        {
            var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            _open[offer.Id] = new Incoming(stream, temp, FileTransfer.SafeName(offer.Name), offer.Size);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            reply(new FileResult(offer.Id, false, "Couldn't create the file."));
        }
    }

    private void Fail(uint id, string message)
    {
        if (_open.Remove(id, out var file)) Discard(file);
        reply(new FileResult(id, false, message));
    }

    private static void Discard(Incoming file) { file.Stream.Dispose(); TryDelete(file.Temp); }
    private static void TryDelete(string path) { try { File.Delete(path); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }

    /// <summary>The connection ended: drop half-received files.</summary>
    public void CancelAll()
    {
        foreach (var file in _open.Values) Discard(file);
        _open.Clear();
    }
}
