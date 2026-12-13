using System.Diagnostics;
using System.Net.Sockets;
using System.Security.Cryptography;
using Deskport.Core;

// Pretends to be the iPhone app, to test a Deskport host end to end.
//   Deskport.TestClient pair "<deskport://pair?d=...>"   pair, then run the test
//   Deskport.TestClient test                            reconnect as the paired device and run the test
// The test: prints ServerInfo, saves 5 seconds of video to deskport-test.h264 (play it with ffplay or VLC),
// moves the mouse in a small circle, and reports frame rate and round-trip time.

var stateDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Deskport.TestClient");
Directory.CreateDirectory(stateDir);
var keyPath = Path.Combine(stateDir, "device.key");
var codePath = Path.Combine(stateDir, "pairing.txt");

using var deviceKey = P256.NewSigningKey();
if (File.Exists(keyPath)) deviceKey.ImportPkcs8PrivateKey(File.ReadAllBytes(keyPath), out _);
else File.WriteAllBytes(keyPath, deviceKey.ExportPkcs8PrivateKey());

var pairing = args.Length >= 2 && args[0] == "pair";
if (!pairing && !(args.Length >= 1 && args[0] == "test"))
{
    Console.WriteLine("Usage: Deskport.TestClient pair \"deskport://pair?d=...\"   |   Deskport.TestClient test");
    return 1;
}
var codeText = pairing ? args[1] : File.Exists(codePath) ? File.ReadAllText(codePath) : null;
var code = codeText is null ? null : PairingCode.Parse(codeText);
if (code is null) { Console.WriteLine("No valid pairing link. Copy it from the host's pairing window."); return 1; }
if (pairing) File.WriteAllText(codePath, codeText!);

Console.WriteLine($"Host: {code.Name} ({code.Os}), addresses: {string.Join(", ", code.Hosts)}, port {code.Port}");
TcpClient? tcp = null;
foreach (var host in code.Hosts.Prepend("127.0.0.1").Distinct())
{
    try
    {
        var t = new TcpClient { NoDelay = true };
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        await t.ConnectAsync(host, code.Port, cts.Token);
        tcp = t;
        Console.WriteLine($"TCP connected to {host}");
        break;
    }
    catch (Exception e) when (e is SocketException or OperationCanceledException) { Console.WriteLine($"  {host}: unreachable"); }
}
if (tcp is null) { Console.WriteLine("Can't reach the host. Is Deskport running and sharing? Firewall allowed?"); return 1; }

SecureChannel channel;
try
{
    channel = await DeviceGate.ConnectAsync(tcp.GetStream(), deviceKey, code, "Test client", pairing, default);
}
catch (ProtocolException e) { Console.WriteLine($"Refused: {e.Message}"); return 1; }
Console.WriteLine(pairing ? "✓ Paired and authenticated (encrypted channel up)" : "✓ Authenticated (encrypted channel up)");

var output = File.Create("deskport-test.h264");
var frames = 0; var keyframes = 0; long bytes = 0; var rtts = new List<double>();
var clock = Stopwatch.StartNew();
var done = new CancellationTokenSource(TimeSpan.FromSeconds(5));

var receive = Task.Run(async () =>
{
    try
    {
        while (!done.IsCancellationRequested)
        {
            var (kind, payload) = await channel.ReceiveAsync(done.Token);
            switch (kind)
            {
                case MessageKind.ServerInfo:
                    Console.WriteLine("ServerInfo: " + System.Text.Encoding.UTF8.GetString(payload)); break;
                case MessageKind.Error:
                    Console.WriteLine("Host error: " + JsonMessage.Decode<ErrorMessage>(payload)?.Message); break;
                case MessageKind.VideoFormat:
                    for (var i = 0; i + 2 <= payload.Length;)
                    {
                        var len = payload[i] << 8 | payload[i + 1]; i += 2;
                        output.Write(new byte[] { 0, 0, 0, 1 }); output.Write(payload, i, len); i += len;
                    }
                    break;
                case MessageKind.VideoFrame:
                    frames++; bytes += payload.Length; if ((payload[0] & 1) == 1) keyframes++;
                    for (var i = 9; i + 4 <= payload.Length;)
                    {
                        var len = payload[i] << 24 | payload[i + 1] << 16 | payload[i + 2] << 8 | payload[i + 3]; i += 4;
                        output.Write(new byte[] { 0, 0, 0, 1 }); output.Write(payload, i, len); i += len;
                    }
                    break;
                case MessageKind.Pong:
                    rtts.Add((Stopwatch.GetTimestamp() - BitConverter.ToInt64(payload)) * 1000.0 / Stopwatch.Frequency); break;
            }
        }
    }
    catch (OperationCanceledException) { }
});

// Mouse circle + pings while video arrives.
for (var step = 0; step < 40 && !done.IsCancellationRequested; step++)
{
    var angle = step * Math.PI / 10;
    await channel.SendAsync(MessageKind.Input, new InputEvent.PointerMove(Math.Cos(angle) * 12, Math.Sin(angle) * 12).ToJson());
    if (step % 8 == 0) await channel.SendAsync(MessageKind.Ping, BitConverter.GetBytes(Stopwatch.GetTimestamp()));
    await Task.Delay(100);
}
await receive;
await channel.SendAsync(MessageKind.Input, new InputEvent.ReleaseAll().ToJson());
output.Dispose();

var seconds = clock.Elapsed.TotalSeconds;
Console.WriteLine($"Video: {frames} frames ({frames / seconds:F0} fps), {keyframes} keyframes, {bytes * 8 / seconds / 1_000_000:F1} Mbit/s");
Console.WriteLine(rtts.Count > 0 ? $"Round trip: {rtts.Average():F1} ms average" : "Round trip: no pongs received");
Console.WriteLine(frames > 0 ? "Saved deskport-test.h264 — open it with VLC or: ffplay deskport-test.h264" : "No video received (check FFmpeg in the tray menu).");
channel.Dispose();
return frames > 0 ? 0 : 2;
