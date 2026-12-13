using System.Security.Cryptography;
using System.Text;
using Tether.Core;

namespace Tether.Core.Tests;

/// <summary>
/// Fixed inputs so every implementation (Swift, C#) can prove it computes the same bytes.
/// Private keys are SHA256 of a label. ECDSA signatures are randomized, so the host signature is a fixed blob here:
/// it only feeds the transcript hash. The Swift test suite asserts the same hex strings.
/// </summary>
public class Vectors
{
    public static byte[] Scalar(string label) => SHA256.HashData(Encoding.UTF8.GetBytes(label));

    public static readonly byte[] DeviceStatic = Scalar("tether vector device static");
    public static readonly byte[] DeviceEph = Scalar("tether vector device ephemeral");
    public static readonly byte[] HostStatic = Scalar("tether vector host static");
    public static readonly byte[] HostEph = Scalar("tether vector host ephemeral");
    public static readonly byte[] DeviceNonce = Enumerable.Repeat((byte)0x11, 32).ToArray();
    public static readonly byte[] HostNonce = Enumerable.Repeat((byte)0x22, 32).ToArray();
    public static readonly byte[] HostSig = Enumerable.Repeat((byte)0x33, 64).ToArray();

    public static Dictionary<string, string> Compute()
    {
        using var deviceStatic = P256.SigningKeyFromPrivate(DeviceStatic);
        using var deviceEph = P256.AgreementKeyFromPrivate(DeviceEph);
        using var hostStatic = P256.SigningKeyFromPrivate(HostStatic);
        using var hostEph = P256.AgreementKeyFromPrivate(HostEph);

        var clientHello = Handshake.Concat(Handshake.Magic, P256.PublicKey(deviceStatic), P256.PublicKey(deviceEph), DeviceNonce);
        var th1 = Handshake.Th1(clientHello, P256.PublicKey(hostStatic), P256.PublicKey(hostEph), HostNonce);
        var th2 = Handshake.Th2(th1, HostSig);
        var shared = P256.Agree(deviceEph, P256.PublicKey(hostEph));
        var (p2h, h2p) = Handshake.Keys(shared, th2);

        // First phone→host record: kind=input, payload={"releaseAll":{}}
        var plaintext = Handshake.Concat(new[] { (byte)MessageKind.Input }, "{\"releaseAll\":{}}"u8.ToArray());
        var record = new byte[plaintext.Length + 16];
        using (var gcm = new AesGcm(p2h, 16))
            gcm.Encrypt(SecureChannel.Nonce(0), plaintext, record.AsSpan(0, plaintext.Length), record.AsSpan(plaintext.Length));

        string Hex(byte[] b) => Convert.ToHexString(b).ToLowerInvariant();
        return new()
        {
            ["deviceStaticPub"] = Hex(P256.PublicKey(deviceStatic)),
            ["deviceEphPub"] = Hex(P256.PublicKey(deviceEph)),
            ["hostStaticPub"] = Hex(P256.PublicKey(hostStatic)),
            ["hostEphPub"] = Hex(P256.PublicKey(hostEph)),
            ["deviceId"] = P256.DeviceId(P256.PublicKey(deviceStatic)),
            ["th1"] = Hex(th1),
            ["th2"] = Hex(th2),
            ["shared"] = Hex(shared),
            ["phoneToHostKey"] = Hex(p2h),
            ["hostToPhoneKey"] = Hex(h2p),
            ["firstRecord"] = Hex(record),
        };
    }

    /// <summary>Independently confirmed with Python's `cryptography` package. Must never change.</summary>
    public static readonly Dictionary<string, string> Expected = new()
    {
        ["deviceStaticPub"] = "042d7a1ba1651f1f5317d4d02ec4b10efe3f56a4ce78ea1b8737338d5c1e17e305124081e10ba638fa98b573db874869c79a10ba8cd8379a3e4da0cd8d1f23e9b8",
        ["deviceEphPub"] = "041461460ecf400d27ca3db4d9f31ef2ce5baa8fdcf8856a73001163f3b9b2a09ab025d979c3780948088f4d767b1a3e6ea1ff392119a9cdada0ec3a946eef6e3a",
        ["hostStaticPub"] = "04c199d40a42ffd2e82d655e28675fdfb08210654746618103a49f98a24299fedb365dcfcd8765eb8928013e518e2f0f9fdacfef8633a6596aeca2dc4f860ae844",
        ["hostEphPub"] = "0429e5dc63803d096d061273a4ba7f7e57bbcd2c8feffb635d70c57c4fd2d96bad1936f7f38e0462511c60388b443bc752c1dc52bcf8933228006f1312fa1c78cd",
        ["deviceId"] = "c5476473f0067fa676e55feb334d6daf",
        ["th1"] = "97a644a0d1431d2dbfcb8e43e3daa24d3780ef38c9a0a82f104e9c0a7b5bf3df",
        ["th2"] = "4f1e065ce16275e2ea58a7c4c3b18a164e277ab445577bb86e05c5771fda95c8",
        ["shared"] = "d470c675796ac1de95cb716b3685160584e84b96b9f3e249e5627aed95ea6111",
        ["phoneToHostKey"] = "1b879541e705a143a702f09472ee69b7b48aead63a83bf4931881f96ccd31689",
        ["hostToPhoneKey"] = "54d97e438016ed807b5b968a7897791914193cc52a9bcd17b70907aaf00b5ae1",
        ["firstRecord"] = "ec7161beb01ebe7f05693d427e7aae00a75d4df73f657487570263bfcc43a79094be",
    };

    [Fact]
    public void MatchesPinnedVectors()
    {
        var actual = Compute();
        foreach (var (k, v) in Expected) Assert.Equal(v, actual[k]);
    }
}
