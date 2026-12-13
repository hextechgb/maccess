using System.Security.Cryptography;
using System.Text;
using Deskport.Core;

namespace Deskport.Core.Tests;

/// <summary>
/// Fixed inputs so every implementation (Swift, C#) can prove it computes the same bytes.
/// Private keys are SHA256 of a label. ECDSA signatures are randomized, so the host signature is a fixed blob here:
/// it only feeds the transcript hash. The Swift test suite asserts the same hex strings.
/// </summary>
public class Vectors
{
    public static byte[] Scalar(string label) => SHA256.HashData(Encoding.UTF8.GetBytes(label));

    public static readonly byte[] DeviceStatic = Scalar("deskport vector device static");
    public static readonly byte[] DeviceEph = Scalar("deskport vector device ephemeral");
    public static readonly byte[] HostStatic = Scalar("deskport vector host static");
    public static readonly byte[] HostEph = Scalar("deskport vector host ephemeral");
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
        ["deviceStaticPub"] = "04251bc924f64a6ea6c7e1c54cdb8bfbd3b5416fc1e2ab38aee08106055640a4e860aa7ed2334ce2075fe55616071de8e47c2535fbcd3f2bb8fceaa5fa3b17e3c6",
        ["deviceEphPub"] = "045e456dd6618ecf13cf4f365e49233596c36762e790e6a8e9dd4de9c43d2564533558632a3233f1f35d772460c3412daae6daadf0e674136d8e5ef04b21f34ff7",
        ["hostStaticPub"] = "0409458c266743d16640a800d908bac8edf7fe7d684a2e96b699aaff839630ec3b52985ba18cd7367bf51d61304dee04ad07bc27f52cd0d015cf784f29ea7508fb",
        ["hostEphPub"] = "04cf3d6e9623542c57b00631a87076bdb43d74e952539bbdbec1bd5d395078851964c25d4795389cefef9f02aff51770d626b8081150217d9ac50907ddc3cbce0a",
        ["deviceId"] = "35541f5789d9202b3cc77995f70fe759",
        ["th1"] = "b804f8986cc29153279a35c20c1cd2c3bbc81d777ba8a6850537a20d7ce2cb14",
        ["th2"] = "0be214c3043f27d409286b1308cbc8ccc19de825fa79ecddddbd45124f81c28b",
        ["shared"] = "822785b177f5dbaa59ce7370e1a56693b2befcd5274f8bd4e38694ecf3323174",
        ["phoneToHostKey"] = "b4040e3a0f54ee1ea493ff59e31ea4fa86bf6478286bc554165cfe7783de5bc2",
        ["hostToPhoneKey"] = "aed7ed8d3014d30a7a04a35676dab03c37f72b55650e47100f4589494c93eac4",
        ["firstRecord"] = "218442c43b2e3d92fa3c47766db63bcbd9641eebd3c0b1a6679af159d83fe055b26a",
    };

    [Fact]
    public void MatchesPinnedVectors()
    {
        var actual = Compute();
        foreach (var (k, v) in Expected) Assert.Equal(v, actual[k]);
    }
}
