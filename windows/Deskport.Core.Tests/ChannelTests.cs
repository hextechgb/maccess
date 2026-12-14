using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using Deskport.Core;

namespace Deskport.Core.Tests;

public class ChannelTests
{
    private sealed class Host : IAsyncDisposable
    {
        public readonly ECDsa Key = P256.NewSigningKey();
        public readonly InMemoryDeviceStore Devices = new();
        public readonly PairingWindow Pairing = new();
        public readonly TcpListener Listener = new(IPAddress.Loopback, 0);
        public int Port => ((IPEndPoint)Listener.LocalEndpoint).Port;
        public Host() => Listener.Start();

        public PairingCode Code(byte[]? token = null) => new(2, "host-1", "Test PC", "windows", Port,
            Convert.ToBase64String(P256.PublicKey(Key)), Convert.ToBase64String(token ?? new byte[16]), new[] { "127.0.0.1" });

        public async Task<AuthorizedClient?> AcceptOnce()
        {
            var socket = await Listener.AcceptTcpClientAsync();
            try { return await HostGate.AcceptAsync(socket.GetStream(), Key, Devices, Pairing, CancellationToken.None); }
            catch (ProtocolException) { return null; }
            catch (IOException) { return null; }
        }

        public ValueTask DisposeAsync() { Listener.Stop(); Key.Dispose(); return ValueTask.CompletedTask; }
    }

    private static async Task<Stream> Dial(int port)
    {
        var client = new TcpClient();
        await client.ConnectAsync(IPAddress.Loopback, port);
        return client.GetStream();
    }

    [Fact]
    public async Task PairThenReconnectThenExchangeMessages()
    {
        await using var host = new Host();
        using var device = P256.NewSigningKey();
        var code = host.Code(host.Pairing.Open(TimeSpan.FromMinutes(2)));

        // 1. Pair.
        var accept = host.AcceptOnce();
        using (var phone = await DeviceGate.ConnectAsync(await Dial(host.Port), device, code, "Test iPhone", pair: true, default))
        {
            var authorized = await accept;
            Assert.NotNull(authorized);
            Assert.True(authorized!.NewlyPaired);
            Assert.Equal("Test iPhone", authorized.Device.Name);
            authorized.Channel.Dispose();
        }
        Assert.Single(host.Devices.All);
        Assert.False(host.Pairing.IsOpen);

        // 2. Reconnect with hello, then talk both ways.
        accept = host.AcceptOnce();
        using var channel = await DeviceGate.ConnectAsync(await Dial(host.Port), device, code, "Test iPhone", pair: false, default);
        var session = await accept;
        Assert.NotNull(session);
        Assert.False(session!.NewlyPaired);

        var move = new InputEvent.PointerMove(3.5, -2);
        await channel.SendAsync(MessageKind.Input, move.ToJson());
        var (kind, payload) = await session.Channel.ReceiveAsync();
        Assert.Equal(MessageKind.Input, kind);
        Assert.Equal(move, InputEvent.Parse(payload));

        var frame = RandomNumberGenerator.GetBytes(300_000);
        await session.Channel.SendAsync(MessageKind.VideoFrame, frame);
        var received = await channel.ReceiveAsync();
        Assert.Equal(MessageKind.VideoFrame, received.Kind);
        Assert.Equal(frame, received.Payload);
        session.Channel.Dispose();
    }

    [Fact]
    public async Task WrongHostKeyIsRejectedByPhone()
    {
        await using var host = new Host();
        using var impostorKey = P256.NewSigningKey();
        using var device = P256.NewSigningKey();
        var code = host.Code() with { HostKey = Convert.ToBase64String(P256.PublicKey(impostorKey)) };

        _ = host.AcceptOnce();
        await Assert.ThrowsAsync<ProtocolException>(() =>
            DeviceGate.ConnectAsync(Dial(host.Port).Result, device, code, "Phone", pair: false, default));
    }

    [Fact]
    public async Task UnknownDeviceWithoutPairingWindowIsRefused()
    {
        await using var host = new Host();
        using var device = P256.NewSigningKey();
        var accept = host.AcceptOnce();
        using var channel = await DeviceGate.ConnectAsync(await Dial(host.Port), device, host.Code(), "Phone", pair: false, default);
        Assert.Null(await accept);
        var (kind, payload) = await channel.ReceiveAsync();
        Assert.Equal(MessageKind.Error, kind);
        Assert.Contains("isn't paired", JsonMessage.Decode<ErrorMessage>(payload)!.Message);
    }

    [Fact]
    public async Task PairingTokenIsSingleUseAndMustMatch()
    {
        await using var host = new Host();
        var token = host.Pairing.Open(TimeSpan.FromMinutes(2));

        using var stranger = P256.NewSigningKey();
        var accept = host.AcceptOnce();
        await Assert.ThrowsAsync<ProtocolException>(() =>
            DeviceGate.ConnectAsync(Dial(host.Port).Result, stranger, host.Code(new byte[16]), "Stranger", pair: true, default));
        Assert.Null(await accept);

        using var first = P256.NewSigningKey();
        accept = host.AcceptOnce();
        using (await DeviceGate.ConnectAsync(await Dial(host.Port), first, host.Code(token), "First", pair: true, default)) { }
        (await accept)?.Channel.Dispose();

        using var second = P256.NewSigningKey();
        accept = host.AcceptOnce();
        await Assert.ThrowsAsync<ProtocolException>(() =>
            DeviceGate.ConnectAsync(Dial(host.Port).Result, second, host.Code(token), "Second", pair: true, default));
        Assert.Null(await accept);
        Assert.Single(host.Devices.All);
    }

    [Fact]
    public void PairingWindowExpires()
    {
        var now = DateTime.UtcNow;
        var window = new PairingWindow(() => now);
        var token = window.Open(TimeSpan.FromMinutes(2));
        now += TimeSpan.FromMinutes(3);
        Assert.False(window.IsOpen);
        Assert.False(window.TryConsume(token));
    }

    [Fact]
    public async Task RevokedDeviceIsRefused()
    {
        await using var host = new Host();
        using var device = P256.NewSigningKey();
        var code = host.Code(host.Pairing.Open(TimeSpan.FromMinutes(2)));
        var accept = host.AcceptOnce();
        using (await DeviceGate.ConnectAsync(await Dial(host.Port), device, code, "Phone", pair: true, default)) { }
        (await accept)?.Channel.Dispose();

        host.Devices.Remove(P256.DeviceId(P256.PublicKey(device)));
        accept = host.AcceptOnce();
        using var channel = await DeviceGate.ConnectAsync(await Dial(host.Port), device, code, "Phone", pair: false, default);
        Assert.Null(await accept);
        Assert.Equal(MessageKind.Error, (await channel.ReceiveAsync()).Kind);
    }

    [Fact]
    public async Task TamperedRecordIsRejected()
    {
        // Run a handshake through an in-memory pipe, then flip one ciphertext bit.
        using var hostKey = P256.NewSigningKey();
        using var deviceKey = P256.NewSigningKey();
        var (a, b) = await LoopbackPair();
        var hostTask = SecureChannel.AcceptAsync(a, hostKey);
        using var phone = await SecureChannel.ConnectAsync(b, deviceKey, P256.PublicKey(hostKey));
        using var host = await hostTask;

        // A forged record written straight to the wire must fail authentication.
        await SecureChannel.WriteFrameAsync(b, RandomNumberGenerator.GetBytes(40), default);
        await Assert.ThrowsAsync<ProtocolException>(() => host.ReceiveAsync());
    }

    private static async Task<(Stream, Stream)> LoopbackPair()
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var accept = listener.AcceptTcpClientAsync();
        var client = new TcpClient();
        await client.ConnectAsync(IPAddress.Loopback, ((IPEndPoint)listener.LocalEndpoint).Port);
        var server = await accept;
        listener.Stop();
        return (server.GetStream(), client.GetStream());
    }

    [Fact]
    public void RecordNonceLayout()
    {
        Assert.Equal(Convert.FromHexString("000000000000000000000001"), SecureChannel.Nonce(1));
        Assert.Equal(Convert.FromHexString("00000000000000000000ffff"), SecureChannel.Nonce(0xffff));
    }
}

public class JsonCompatibilityTests
{
    // These strings are exactly what Swift's JSONEncoder produces for the same values.
    [Theory]
    [InlineData("{\"pointerMove\":{\"dx\":1.5,\"dy\":-2}}")]
    [InlineData("{\"pointerAbsolute\":{\"x\":0.5,\"y\":0.25}}")]
    [InlineData("{\"mouseDown\":{\"button\":\"left\"}}")]
    [InlineData("{\"click\":{\"button\":\"right\",\"count\":2,\"modifiers\":9}}")]
    [InlineData("{\"scroll\":{\"dx\":0,\"dy\":12}}")]
    [InlineData("{\"key\":{\"hid\":4,\"down\":true}}")]
    [InlineData("{\"keyPress\":{\"hid\":29,\"modifiers\":4}}")]
    [InlineData("{\"text\":{\"string\":\"héllo \\\"world\\\"\"}}")]
    [InlineData("{\"releaseAll\":{}}")]
    public void InputEventsRoundTrip(string json)
    {
        var parsed = InputEvent.Parse(Encoding.UTF8.GetBytes(json));
        Assert.NotNull(parsed);
        var again = InputEvent.Parse(parsed!.ToJson());
        Assert.Equal(parsed, again);
    }

    [Fact]
    public void ClickDecodesModifiers()
    {
        var e = (InputEvent.Click)InputEvent.Parse("{\"click\":{\"button\":\"left\",\"count\":1,\"modifiers\":5}}"u8)!;
        Assert.Equal(Modifiers.Command | Modifiers.Control, e.Modifiers);
    }

    [Theory]
    [InlineData("{\"selectDisplay\":{\"id\":1}}")]
    [InlineData("{\"setQuality\":{\"quality\":\"sharp\"}}")]
    [InlineData("{\"requestKeyframe\":{}}")]
    [InlineData("{\"lock\":{}}")]
    [InlineData("{\"unlock\":{\"password\":\"p@ss\"}}")]
    public void ControlCommandsRoundTrip(string json)
    {
        var parsed = ControlCommand.Parse(Encoding.UTF8.GetBytes(json));
        Assert.NotNull(parsed);
        Assert.Equal(parsed, ControlCommand.Parse(parsed!.ToJson()));
    }

    [Theory]
    [InlineData("not json")]
    [InlineData("{}")]
    [InlineData("{\"pointerMove\":{\"dx\":\"x\"}}")]
    [InlineData("{\"nope\":{}}")]
    public void GarbageIsIgnored(string json) => Assert.Null(InputEvent.Parse(Encoding.UTF8.GetBytes(json)));

    [Fact]
    public void ServerInfoUsesSwiftFieldNames()
    {
        var json = Encoding.UTF8.GetString(JsonMessage.Encode(new ServerInfo("PC", "windows",
            new[] { new DisplayInfo(0, "Display 1", 1920, 1080) }, 0, true, "balanced")));
        Assert.Contains("\"macName\":\"PC\"", json);
        Assert.Contains("\"activeDisplayID\":0", json);
        Assert.Contains("\"inputAllowed\":true", json);
    }

    [Fact]
    public void CursorMessagesShape()
    {
        var json = Encoding.UTF8.GetString(JsonMessage.Encode(new CursorPosition(0.5, 0.25, true, 1440, 900)));
        Assert.Equal("{\"x\":0.5,\"y\":0.25,\"visible\":true,\"w\":1440,\"h\":900}", json);
        var c = Assert.IsType<ControlCommand.LocalCursor>(ControlCommand.Parse(Encoding.UTF8.GetBytes("{\"localCursor\":{\"enabled\":true}}")));
        Assert.True(c.Enabled);
    }

    [Fact]
    public void AudioPacketAndCommand()
    {
        Assert.Equal(new byte[] { 1, 2, 0x00, 0x00, 0xBB, 0x80, 0x01, 0x00, 0xFE, 0xFF }, AudioPacket.Encode(2, 48_000, new short[] { 1, -2 }));
        Assert.Equal("{\"audio\":{\"enabled\":false}}", Encoding.UTF8.GetString(new ControlCommand.Audio(false).ToJson()));
        Assert.True(Assert.IsType<ControlCommand.Audio>(ControlCommand.Parse(Encoding.UTF8.GetBytes("{\"audio\":{\"enabled\":true}}"))).Enabled);
    }

    [Fact]
    public void ZoomEventRoundTrips()
    {
        var json = "{\"zoom\":{\"delta\":-1}}";
        var e = Assert.IsType<InputEvent.Zoom>(InputEvent.Parse(Encoding.UTF8.GetBytes(json)));
        Assert.Equal(-1, e.Delta);
        Assert.Equal(json, Encoding.UTF8.GetString(e.ToJson()));
    }

    [Fact]
    public void ClipboardMessageShape()
    {
        var json = Encoding.UTF8.GetString(JsonMessage.Encode(new ClipboardMessage("hi", true)));
        Assert.Equal("{\"text\":\"hi\",\"paste\":true}", json);
        var parsed = JsonMessage.Decode<ClipboardMessage>(Encoding.UTF8.GetBytes("{\"text\":\"yo\"}"))!;
        Assert.Equal("yo", parsed.Text);
        Assert.False(parsed.Paste);
    }

    [Fact]
    public void PairingCodeRoundTripsThroughUrl()
    {
        var code = new PairingCode(2, "id", "PC", "windows", 52700, "a2V5", "dG9rZW4=", new[] { "10.0.0.2", "100.64.1.1" });
        var url = code.ToUrl();
        Assert.StartsWith("deskport://pair?d=", url);
        var parsed = PairingCode.Parse(url)!;
        Assert.Equal(code.Hosts, parsed.Hosts);
        Assert.Equal(code with { Hosts = parsed.Hosts }, parsed);
    }
}

public class H264Tests
{
    private static byte[] Nal(int type, byte second = 0x80, int size = 8)
    {
        var n = new byte[size];
        n[0] = (byte)(0x60 | type);
        n[1] = second;
        for (var i = 2; i < size; i++) n[i] = (byte)(i + 1); // no zero runs
        return n;
    }

    private static byte[] Stream(params byte[][] nals) =>
        nals.SelectMany((n, i) => (i % 2 == 0 ? new byte[] { 0, 0, 0, 1 } : new byte[] { 0, 0, 1 }).Concat(n)).ToArray();

    [Fact]
    public void ParsesAndGroupsFrames()
    {
        var sps = Nal(7); var pps = Nal(8); var idr = Nal(5); var p1 = Nal(1); var p2 = Nal(1);
        var bytes = Stream(Nal(9), sps, pps, idr, Nal(9), p1, Nal(9), p2, Nal(9));

        var parser = new AnnexBParser();
        var nals = new List<byte[]>();
        foreach (var chunk in bytes.Chunk(5)) nals.AddRange(parser.Push(chunk)); // arbitrary pipe chunking
        Assert.Equal(8, nals.Count); // last AUD is still pending

        var assembler = new AccessUnitAssembler();
        var frames = nals.Select(assembler.Add).Where(f => f is not null).ToList();
        Assert.Equal(2, frames.Count);
        Assert.True(frames[0]!.IsKeyframe);
        Assert.Equal(sps, frames[0]!.Sps);
        Assert.Equal(pps, frames[0]!.Pps);
        Assert.False(frames[1]!.IsKeyframe);

        var avcc = frames[0]!.ToAvcc();
        Assert.Equal(4 + idr.Length, avcc.Length);
        Assert.Equal(new byte[] { 0, 0, 0, (byte)idr.Length }, avcc[..4]);
        Assert.Equal(idr, avcc[4..]);

        var final = assembler.Flush();
        Assert.NotNull(final);
        Assert.Equal(p2, final!.Nals.Single());
    }

    [Fact]
    public void MultiSliceFrameStaysTogether()
    {
        var assembler = new AccessUnitAssembler();
        Assert.Null(assembler.Add(Nal(5, 0x80)));   // first slice
        Assert.Null(assembler.Add(Nal(5, 0x40)));   // second slice (first_mb != 0)
        var done = assembler.Add(Nal(1, 0x80));     // next frame
        Assert.Equal(2, done!.Nals.Count);
    }

    [Fact]
    public void FormatPayloadLayout()
    {
        var payload = H264.FormatPayload(new byte[] { 0x67, 1, 2 }, new byte[] { 0x68, 9 });
        Assert.Equal(new byte[] { 0, 3, 0x67, 1, 2, 0, 2, 0x68, 9 }, payload);
    }
}

public class KeyMapTests
{
    [Fact]
    public void LettersDigitsAndModifiers()
    {
        Assert.Equal(((ushort)'A', false), WindowsKeys.FromHid(Hid.A));
        Assert.Equal(((ushort)'Z', false), WindowsKeys.FromHid(Hid.Z));
        Assert.Equal(((ushort)'1', false), WindowsKeys.FromHid(Hid.One));
        Assert.Equal(((ushort)'0', false), WindowsKeys.FromHid(Hid.Zero));
        Assert.Equal(((ushort)0x5B, true), WindowsKeys.FromHid(Hid.LeftGui));
        Assert.Equal(((ushort)0x25, true), WindowsKeys.FromHid(Hid.Left));
        Assert.Equal(Modifiers.Command, Hid.ModifierFor(Hid.RightGui));
        Assert.Null(WindowsKeys.FromHid(0x99));
    }
}

public class RateControllerTests
{
    private static double Second(RateController rate, ref double t, int late)
    {
        for (var i = 0; i < 60; i++) { t += 1.0 / 60; rate.Frame(i < late, t); }
        return rate.Level;
    }

    [Fact]
    public void CutsFastRaisesSlowly()
    {
        double t = 0;
        var rate = new RateController(t);
        Assert.Equal(0.7, Second(rate, ref t, 20), 3);
        Assert.Equal(0.49, Second(rate, ref t, 20), 3);
        for (var i = 0; i < 10; i++) Second(rate, ref t, 30);
        Assert.Equal(RateController.Floor, rate.Level, 3);
        for (var i = 0; i < 3; i++) Assert.Equal(RateController.Floor, Second(rate, ref t, 0), 3);
        Second(rate, ref t, 0); Second(rate, ref t, 0);
        Assert.True(rate.Level > RateController.Floor);
        for (var i = 0; i < 20; i++) Second(rate, ref t, 0);
        Assert.Equal(1, rate.Level, 3);
    }

    [Fact]
    public void OccasionalLateFrameIsFineAndRestartKeepsHalf()
    {
        double t = 0;
        var rate = new RateController(t);
        Assert.Equal(1, Second(rate, ref t, 3), 3);
        for (var i = 0; i < 10; i++) Second(rate, ref t, 30);
        rate.Restart(t);
        Assert.Equal(0.5, rate.Level, 3);
    }
}

public class FileTransferTests
{
    [Theory]
    [InlineData("../../etc/passwd", "passwd")]
    [InlineData("C:\\Windows\\evil.exe", "evil.exe")]
    [InlineData(".hidden", "hidden")]
    [InlineData("a:b*c?.txt", "abc.txt")]
    [InlineData("CON.txt", "_CON.txt")]
    [InlineData("", "File")]
    public void SafeNames(string raw, string expected) => Assert.Equal(expected, FileTransfer.SafeName(raw));

    [Fact]
    public void ChunkRoundTripsAndMatchesSwiftLayout()
    {
        var chunk = FileTransfer.Chunk(0x01020304, new byte[] { 9, 8 });
        Assert.Equal(new byte[] { 1, 2, 3, 4, 9, 8 }, chunk);
        Assert.True(FileTransfer.TryParseChunk(chunk, out var id, out var bytes));
        Assert.Equal(0x01020304u, id);
        Assert.Equal(new byte[] { 9, 8 }, bytes.ToArray());
    }

    [Fact]
    public void OfferJsonShape() =>
        Assert.Equal("{\"id\":7,\"name\":\"a.png\",\"size\":12}",
            System.Text.Encoding.UTF8.GetString(JsonMessage.Encode(new FileOffer(7, "a.png", 12))));

    [Fact]
    public async Task SendAndReceiveAFile()
    {
        var dir = Directory.CreateTempSubdirectory("deskport-test").FullName;
        var source = Path.Combine(dir, "report.bin");
        var data = new byte[FileTransfer.ChunkBytes * 2 + 123];
        new Random(1).NextBytes(data);
        File.WriteAllBytes(source, data);
        var outFolder = Path.Combine(dir, "in");
        FileResult? result = null;
        var receiver = new FileReceiver(outFolder, r => result = r);

        await FileTransfer.SendAsync(source, 5, (kind, payload) => { receiver.Handle(kind, payload); return Task.CompletedTask; }, null, default);
        Assert.Equal(new FileResult(5, true, "report.bin"), result);
        Assert.Equal(data, File.ReadAllBytes(Path.Combine(outFolder, "report.bin")));

        await FileTransfer.SendAsync(source, 6, (kind, payload) => { receiver.Handle(kind, payload); return Task.CompletedTask; }, null, default);
        Assert.Equal("report 2.bin", result!.Message);
        Directory.Delete(dir, true);
    }
}

public class DisplayFitTests
{
    private static readonly DisplayModeInfo[] Modes =
    {
        new(3840, 2160, 60), new(2560, 1440, 60), new(1920, 1080, 60), new(1920, 1080, 30),
        new(1600, 900, 60), new(1366, 768, 60), new(1280, 720, 60), new(1280, 1024, 60), new(1024, 768, 60), new(640, 480, 60),
    };

    [Fact]
    public void PicksSameShapeNearTarget()
    {
        // iPhone landscape long side 932 pt -> target 1304 pt; 1080p at 100%: 1280x720 or 1366x768.
        var i = DisplayFit.Pick(new(1920, 1080, 60), Modes, 1.0, 932);
        Assert.Contains(Modes[i], new[] { new DisplayModeInfo(1280, 720, 60), new DisplayModeInfo(1366, 768, 60) });
        Assert.Equal(16.0 / 9, (double)Modes[i].Width / Modes[i].Height, 2);
    }

    [Fact]
    public void ScaledDisplayUsesLogicalWidth()
    {
        // 4K at 150% is 2560 pt wide; target 1304 pt -> ~1956 px: 1920x1080 at the same refresh rate.
        var i = DisplayFit.Pick(new(3840, 2160, 60), Modes, 1.5, 932);
        Assert.Equal(new DisplayModeInfo(1920, 1080, 60), Modes[i]);
    }

    [Fact]
    public void LeavesSmallDisplaysAlone()
    {
        Assert.Equal(-1, DisplayFit.Pick(new(1366, 768, 60), Modes, 1.0, 932));
        Assert.Equal(-1, DisplayFit.Pick(new(1920, 1080, 60), Modes, 1.5, 932));   // 1280 pt already
    }

    [Fact]
    public void FitDisplayCommandShape()
    {
        var json = "{\"fitDisplay\":{\"enabled\":true,\"longSide\":932}}";
        Assert.Equal(json, Encoding.UTF8.GetString(new ControlCommand.FitDisplay(true, 932).ToJson()));
        var c = Assert.IsType<ControlCommand.FitDisplay>(ControlCommand.Parse(Encoding.UTF8.GetBytes(json)));
        Assert.True(c.Enabled);
        Assert.Equal(932, c.LongSide);
    }
}
