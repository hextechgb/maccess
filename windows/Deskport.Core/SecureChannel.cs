using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;

namespace Deskport.Core;

public sealed class ProtocolException(string message) : Exception(message);

/// <summary>P-256 helpers with the wire formats from docs/PROTOCOL.md.</summary>
public static class P256
{
    public const int PublicKeyLength = 65;
    public const int SignatureLength = 64;

    public static ECDsa NewSigningKey() => ECDsa.Create(ECCurve.NamedCurves.nistP256);
    public static ECDiffieHellman NewAgreementKey() => ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256);

    public static byte[] PublicKey(ECDsa key) => Encode(key.ExportParameters(false).Q);
    public static byte[] PublicKey(ECDiffieHellman key) => Encode(key.ExportParameters(false).Q);

    private static byte[] Encode(ECPoint q)
    {
        var result = new byte[65];
        result[0] = 0x04;
        q.X!.CopyTo(result, 1 + 32 - q.X!.Length);
        q.Y!.CopyTo(result, 33 + 32 - q.Y!.Length);
        return result;
    }

    private static ECParameters Decode(byte[] publicKey)
    {
        if (publicKey.Length != 65 || publicKey[0] != 0x04) throw new ProtocolException("Bad public key");
        return new ECParameters
        {
            Curve = ECCurve.NamedCurves.nistP256,
            Q = new ECPoint { X = publicKey[1..33], Y = publicKey[33..65] },
        };
    }

    public static ECDsa VerifyKey(byte[] publicKey)
    {
        var p = Decode(publicKey);
        try { return ECDsa.Create(p); }
        catch (CryptographicException) { throw new ProtocolException("Public key is not on the curve"); }
    }

    public static byte[] Sign(ECDsa key, byte[] data) =>
        key.SignData(data, HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);

    public static bool Verify(byte[] publicKey, byte[] data, byte[] signature)
    {
        using var key = VerifyKey(publicKey);
        return key.VerifyData(data, signature, HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);
    }

    public static byte[] Agree(ECDiffieHellman mine, byte[] peerPublicKey)
    {
        var p = Decode(peerPublicKey);
        using var peer = ECDiffieHellman.Create(p);
        return mine.DeriveRawSecretAgreement(peer.PublicKey);
    }

    /// <summary>Signing key from a raw 32-byte private scalar (test vectors, persisted keys).</summary>
    public static ECDsa SigningKeyFromPrivate(byte[] d)
    {
        var key = ECDsa.Create(new ECParameters { Curve = ECCurve.NamedCurves.nistP256, D = d });
        return key;
    }

    public static ECDiffieHellman AgreementKeyFromPrivate(byte[] d) =>
        ECDiffieHellman.Create(new ECParameters { Curve = ECCurve.NamedCurves.nistP256, D = d });

    public static byte[] PrivateScalar(ECDsa key) => key.ExportParameters(true).D!;

    public static string DeviceId(byte[] publicKey) =>
        Convert.ToHexString(SHA256.HashData(publicKey)[..16]).ToLowerInvariant();
}

/// <summary>Transcript hashing and key derivation, kept separate so test vectors can pin every byte.</summary>
public static class Handshake
{
    public static readonly byte[] Magic = "DKP2"u8.ToArray();
    public const int ClientHelloLength = 4 + 65 + 65 + 32;
    public const int ServerHelloLength = 65 + 32 + 64;

    public static byte[] Th1(byte[] clientHello, byte[] hostStaticPub, byte[] hostEphPub, byte[] hostNonce) =>
        SHA256.HashData(Concat(Encoding.UTF8.GetBytes("deskport-v2/server"), clientHello, hostStaticPub, hostEphPub, hostNonce));

    public static byte[] Th2(byte[] th1, byte[] hostSig) =>
        SHA256.HashData(Concat(Encoding.UTF8.GetBytes("deskport-v2/client"), th1, hostSig));

    public static (byte[] phoneToHost, byte[] hostToPhone) Keys(byte[] sharedSecret, byte[] th2)
    {
        var okm = HKDF.DeriveKey(HashAlgorithmName.SHA256, sharedSecret, 64, th2, Encoding.UTF8.GetBytes("deskport-v2/keys"));
        return (okm[..32], okm[32..]);
    }

    public static byte[] Concat(params byte[][] parts)
    {
        var result = new byte[parts.Sum(p => p.Length)];
        var offset = 0;
        foreach (var p in parts) { p.CopyTo(result, offset); offset += p.Length; }
        return result;
    }
}

/// <summary>
/// Authenticated, encrypted, length-framed channel over any stream (TCP in practice).
/// Mutual authentication with static P-256 keys, forward secrecy from ephemeral ECDH,
/// AES-256-GCM records with per-direction counters.
/// </summary>
public sealed class SecureChannel : IDisposable
{
    private readonly Stream _stream;
    private readonly AesGcm _send;
    private readonly AesGcm _receive;
    private ulong _sendCounter;
    private ulong _receiveCounter;
    private readonly SemaphoreSlim _sendLock = new(1, 1);
    private readonly SemaphoreSlim _receiveLock = new(1, 1);

    /// <summary>The other side's static public key (65 bytes).</summary>
    public byte[] PeerStaticKey { get; }

    private SecureChannel(Stream stream, byte[] sendKey, byte[] receiveKey, byte[] peerStaticKey)
    {
        _stream = stream;
        _send = new AesGcm(sendKey, 16);
        _receive = new AesGcm(receiveKey, 16);
        PeerStaticKey = peerStaticKey;
    }

    // MARK: Handshake

    /// <summary>Phone side. Throws ProtocolException if the host isn't the one in the pairing code.</summary>
    public static async Task<SecureChannel> ConnectAsync(Stream stream, ECDsa deviceKey, byte[] expectedHostKey, CancellationToken ct = default)
    {
        using var eph = P256.NewAgreementKey();
        var devicePub = P256.PublicKey(deviceKey);
        var ephPub = P256.PublicKey(eph);
        var nonce = RandomNumberGenerator.GetBytes(32);
        var clientHello = Handshake.Concat(Handshake.Magic, devicePub, ephPub, nonce);
        await WriteFrameAsync(stream, clientHello, ct);

        var serverHello = await ReadFrameAsync(stream, ct);
        if (serverHello.Length != Handshake.ServerHelloLength) throw new ProtocolException("Bad ServerHello");
        var hostEph = serverHello[..65];
        var hostNonce = serverHello[65..97];
        var hostSig = serverHello[97..];

        var th1 = Handshake.Th1(clientHello, expectedHostKey, hostEph, hostNonce);
        if (!P256.Verify(expectedHostKey, th1, hostSig)) throw new ProtocolException("This isn't the paired computer (host key mismatch)");

        var th2 = Handshake.Th2(th1, hostSig);
        await WriteFrameAsync(stream, P256.Sign(deviceKey, th2), ct);

        var (p2h, h2p) = Handshake.Keys(P256.Agree(eph, hostEph), th2);
        return new SecureChannel(stream, p2h, h2p, expectedHostKey);
    }

    /// <summary>Host side. Authenticates the device's key; the caller decides whether that device is allowed.</summary>
    public static async Task<SecureChannel> AcceptAsync(Stream stream, ECDsa hostKey, CancellationToken ct = default)
    {
        var clientHello = await ReadFrameAsync(stream, ct, maxLength: 1024);
        if (clientHello.Length != Handshake.ClientHelloLength || !clientHello.AsSpan(0, 4).SequenceEqual(Handshake.Magic))
            throw new ProtocolException("Bad ClientHello");
        var devicePub = clientHello[4..69];
        var deviceEph = clientHello[69..134];
        using (P256.VerifyKey(devicePub)) { } // rejects points not on the curve

        using var eph = P256.NewAgreementKey();
        var ephPub = P256.PublicKey(eph);
        var nonce = RandomNumberGenerator.GetBytes(32);
        var th1 = Handshake.Th1(clientHello, P256.PublicKey(hostKey), ephPub, nonce);
        var hostSig = P256.Sign(hostKey, th1);
        await WriteFrameAsync(stream, Handshake.Concat(ephPub, nonce, hostSig), ct);

        var deviceSig = await ReadFrameAsync(stream, ct, maxLength: 1024);
        var th2 = Handshake.Th2(th1, hostSig);
        if (deviceSig.Length != P256.SignatureLength || !P256.Verify(devicePub, th2, deviceSig))
            throw new ProtocolException("Device signature invalid");

        var (p2h, h2p) = Handshake.Keys(P256.Agree(eph, deviceEph), th2);
        return new SecureChannel(stream, h2p, p2h, devicePub);
    }

    // MARK: Records

    public static byte[] Nonce(ulong counter)
    {
        var nonce = new byte[12];
        BinaryPrimitives.WriteUInt64BigEndian(nonce.AsSpan(4), counter);
        return nonce;
    }

    public async Task SendAsync(MessageKind kind, ReadOnlyMemory<byte> payload, CancellationToken ct = default)
    {
        var plaintext = new byte[payload.Length + 1];
        plaintext[0] = (byte)kind;
        payload.Span.CopyTo(plaintext.AsSpan(1));
        var record = new byte[plaintext.Length + 16];

        await _sendLock.WaitAsync(ct);
        try
        {
            _send.Encrypt(Nonce(_sendCounter++), plaintext, record.AsSpan(0, plaintext.Length), record.AsSpan(plaintext.Length));
            await WriteFrameAsync(_stream, record, ct);
        }
        finally { _sendLock.Release(); }
    }

    public async Task<(MessageKind Kind, byte[] Payload)> ReceiveAsync(CancellationToken ct = default)
    {
        await _receiveLock.WaitAsync(ct);
        try
        {
            var record = await ReadFrameAsync(_stream, ct);
            if (record.Length < 17) throw new ProtocolException("Record too short");
            var plaintext = new byte[record.Length - 16];
            try
            {
                _receive.Decrypt(Nonce(_receiveCounter++), record.AsSpan(0, plaintext.Length), record.AsSpan(plaintext.Length), plaintext);
            }
            catch (CryptographicException)
            {
                throw new ProtocolException("Record failed authentication");
            }
            return ((MessageKind)plaintext[0], plaintext[1..]);
        }
        finally { _receiveLock.Release(); }
    }

    // MARK: Framing

    public static async Task WriteFrameAsync(Stream stream, ReadOnlyMemory<byte> body, CancellationToken ct)
    {
        var header = new byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(header, (uint)body.Length);
        await stream.WriteAsync(header, ct);
        await stream.WriteAsync(body, ct);
        await stream.FlushAsync(ct);
    }

    public static async Task<byte[]> ReadFrameAsync(Stream stream, CancellationToken ct, int maxLength = Wire.MaxFrame)
    {
        var header = new byte[4];
        await stream.ReadExactlyAsync(header, ct);
        var length = BinaryPrimitives.ReadUInt32BigEndian(header);
        if (length > maxLength) throw new ProtocolException("Frame too large");
        var body = new byte[length];
        await stream.ReadExactlyAsync(body, ct);
        return body;
    }

    public void Dispose()
    {
        _send.Dispose();
        _receive.Dispose();
        _stream.Dispose();
    }
}
