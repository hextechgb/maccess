using System.Net.Sockets;
using System.Security.Cryptography;

namespace Deskport.Core;

public sealed record PairedDevice(string Id, string Name, string PublicKey, DateTime AddedUtc);

public interface IPairedDeviceStore
{
    IReadOnlyList<PairedDevice> All { get; }
    bool Contains(string id);
    void Add(PairedDevice device);
    void Remove(string id);
}

public sealed class InMemoryDeviceStore : IPairedDeviceStore
{
    private readonly List<PairedDevice> _devices = new();
    private readonly object _lock = new();
    public IReadOnlyList<PairedDevice> All { get { lock (_lock) return _devices.ToList(); } }
    public bool Contains(string id) { lock (_lock) return _devices.Any(d => d.Id == id); }
    public void Add(PairedDevice device) { lock (_lock) { _devices.RemoveAll(d => d.Id == device.Id); _devices.Add(device); } }
    public void Remove(string id) { lock (_lock) _devices.RemoveAll(d => d.Id == id); }
}

/// <summary>A short window during which one new device may pair with a one-time token.</summary>
public sealed class PairingWindow
{
    private readonly object _lock = new();
    private readonly Func<DateTime> _now;
    private byte[]? _token;
    private DateTime _expires;

    public PairingWindow(Func<DateTime>? now = null) => _now = now ?? (() => DateTime.UtcNow);

    public bool IsOpen { get { lock (_lock) return _token is not null && _now() < _expires; } }
    public DateTime ExpiresUtc { get { lock (_lock) return _expires; } }

    public byte[] Open(TimeSpan duration)
    {
        lock (_lock)
        {
            _token = RandomNumberGenerator.GetBytes(16);
            _expires = _now() + duration;
            return _token;
        }
    }

    public void Close() { lock (_lock) _token = null; }

    /// <summary>Single use: a matching token closes the window.</summary>
    public bool TryConsume(byte[] token)
    {
        lock (_lock)
        {
            if (_token is null || _now() >= _expires) return false;
            if (!CryptographicOperations.FixedTimeEquals(_token, token)) return false;
            _token = null;
            return true;
        }
    }
}

public sealed record AuthorizedClient(SecureChannel Channel, PairedDevice Device, bool NewlyPaired);

/// <summary>Host-side: handshake, then decide whether this device may use the computer.</summary>
public static class HostGate
{
    public static async Task<AuthorizedClient?> AcceptAsync(Stream stream, ECDsa hostKey, IPairedDeviceStore devices,
                                                            PairingWindow pairing, CancellationToken ct)
    {
        SecureChannel channel;
        using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct))
        {
            timeout.CancelAfter(TimeSpan.FromSeconds(10));
            channel = await SecureChannel.AcceptAsync(stream, hostKey, timeout.Token);
        }

        var id = P256.DeviceId(channel.PeerStaticKey);
        var (kind, payload) = await channel.ReceiveAsync(ct);

        if (kind == MessageKind.Hello && devices.Contains(id))
        {
            var hello = JsonMessage.Decode<HelloMessage>(payload);
            if (hello is null || hello.ProtocolVersion != Wire.ProtocolVersion)
                return await Reject(channel, "Update the app: protocol version mismatch.", ct);
            var device = devices.All.First(d => d.Id == id);
            return new AuthorizedClient(channel, device, NewlyPaired: false);
        }

        if (kind == MessageKind.Pair)
        {
            var pair = JsonMessage.Decode<PairMessage>(payload);
            byte[] token = Array.Empty<byte>();
            if (pair is not null) { try { token = Convert.FromBase64String(pair.Token); } catch (FormatException) { } }
            if (pair is null || !pairing.TryConsume(token))
                return await Reject(channel, "Pairing code expired. Choose “Pair new device” on the computer and scan again.", ct);

            var name = string.IsNullOrWhiteSpace(pair.DeviceName) ? "Device" : pair.DeviceName[..Math.Min(64, pair.DeviceName.Length)];
            var device = new PairedDevice(id, name, Convert.ToBase64String(channel.PeerStaticKey), DateTime.UtcNow);
            devices.Add(device);
            await channel.SendAsync(MessageKind.PairResult, JsonMessage.Encode(new PairResultMessage(true, null)), ct);
            return new AuthorizedClient(channel, device, NewlyPaired: true);
        }

        return await Reject(channel, "This device isn't paired with this computer.", ct);
    }

    private static async Task<AuthorizedClient?> Reject(SecureChannel channel, string message, CancellationToken ct)
    {
        try { await channel.SendAsync(MessageKind.Error, JsonMessage.Encode(new ErrorMessage(message)), ct); }
        catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException) { }
        channel.Dispose();
        return null;
    }
}

/// <summary>Phone-side helper (the iPhone app does the same in Swift; used here by tests and tools).</summary>
public static class DeviceGate
{
    public static async Task<SecureChannel> ConnectAsync(Stream stream, ECDsa deviceKey, PairingCode code, string deviceName,
                                                          bool pair, CancellationToken ct)
    {
        var channel = await SecureChannel.ConnectAsync(stream, deviceKey, Convert.FromBase64String(code.HostKey), ct);
        if (pair)
        {
            await channel.SendAsync(MessageKind.Pair, JsonMessage.Encode(new PairMessage(code.Token, deviceName)), ct);
            var (kind, payload) = await channel.ReceiveAsync(ct);
            if (kind != MessageKind.PairResult)
            {
                var error = JsonMessage.Decode<ErrorMessage>(payload)?.Message ?? "Pairing refused";
                channel.Dispose();
                throw new ProtocolException(error);
            }
        }
        else
        {
            await channel.SendAsync(MessageKind.Hello, JsonMessage.Encode(new HelloMessage(Wire.ProtocolVersion, deviceName)), ct);
        }
        return channel;
    }
}
