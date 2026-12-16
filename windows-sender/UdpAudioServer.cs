using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;

namespace WinAirAudio;

public sealed record ConnectedClientInfo(string Name, string Endpoint, string Type, DateTime LastSeen);

public sealed class UdpAudioServer : IDisposable
{
    public const int AudioPort = 5555;
    public const int DiscoveryPort = 5556;

    private const int HeaderSize = 16;
    private static readonly byte[] Magic = Encoding.ASCII.GetBytes("WAA1");

    private readonly UdpClient _audioSocket;
    private readonly UdpClient _discoverySocket;
    private readonly ConcurrentDictionary<IPEndPoint, (string Name, DateTime LastSeen)> _clients = new();
    private readonly CancellationTokenSource _cts = new();
    private readonly byte[] _packetBuffer = new byte[HeaderSize + 4096];

    private uint _sequence;
    private readonly long _startTimestamp = Stopwatch.GetTimestamp();

    public int ClientCount => _clients.Count;
    public long PacketsSent { get; private set; }

    public IReadOnlyList<ConnectedClientInfo> GetClients() =>
        _clients.Select(kv => new ConnectedClientInfo(kv.Value.Name, kv.Key.Address.ToString(), "原生 UDP", kv.Value.LastSeen)).ToList();

    public UdpAudioServer()
    {
        _audioSocket = new UdpClient(AudioPort);
        const int SIO_UDP_CONNRESET = -1744830452;
        _audioSocket.Client.IOControl((IOControlCode)SIO_UDP_CONNRESET, new byte[] { 0 }, null);

        _discoverySocket = new UdpClient();
        _discoverySocket.EnableBroadcast = true;

        Buffer.BlockCopy(Magic, 0, _packetBuffer, 0, 4);
    }

    public void Start(string hostName, Func<string> primaryIpProvider, int webPort)
    {
        _ = Task.Run(() => ReceiveControlLoopAsync(_cts.Token));
        _ = Task.Run(() => DiscoveryBeaconLoopAsync(hostName, primaryIpProvider, webPort, _cts.Token));
        _ = Task.Run(() => CleanupLoopAsync(_cts.Token));
    }

    public void BroadcastAudioFrame(byte[] pcmData, int length)
    {
        if (_clients.IsEmpty) return;

        uint seq = Interlocked.Increment(ref _sequence);
        ulong timestampUs = (ulong)((Stopwatch.GetTimestamp() - _startTimestamp) * 1_000_000.0 / Stopwatch.Frequency);

        BinaryPrimitives.WriteUInt32LittleEndian(_packetBuffer.AsSpan(4, 4), seq);
        BinaryPrimitives.WriteUInt64LittleEndian(_packetBuffer.AsSpan(8, 8), timestampUs);
        Buffer.BlockCopy(pcmData, 0, _packetBuffer, HeaderSize, length);

        int totalLen = HeaderSize + length;

        foreach (var kv in _clients)
        {
            try
            {
                _audioSocket.Send(_packetBuffer, totalLen, kv.Key);
                PacketsSent++;
            }
            catch { }
        }
    }

    private async Task ReceiveControlLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var result = await _audioSocket.ReceiveAsync(ct);
                var msg = Encoding.UTF8.GetString(result.Buffer).Trim();
                if (msg.StartsWith("HELLO", StringComparison.Ordinal))
                {
                    string name = "iPad 设备";
                    int sep = msg.IndexOf('|');
                    if (sep > 0 && sep + 1 < msg.Length)
                    {
                        name = msg[(sep + 1)..].Trim();
                    }
                    _clients[result.RemoteEndPoint] = (name, DateTime.UtcNow);
                    var ack = Encoding.ASCII.GetBytes("ACK");
                    await _audioSocket.SendAsync(ack, ack.Length, result.RemoteEndPoint);
                }
                else if (msg == "BYE")
                {
                    _clients.TryRemove(result.RemoteEndPoint, out _);
                }
            }
            catch (OperationCanceledException) { break; }
            catch { await Task.Delay(50, ct); }
        }
    }

    private async Task DiscoveryBeaconLoopAsync(string hostName, Func<string> primaryIpProvider, int webPort, CancellationToken ct)
    {
        var broadcastEp = new IPEndPoint(IPAddress.Broadcast, DiscoveryPort);
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var payload = JsonSerializer.SerializeToUtf8Bytes(new
                {
                    magic = "WAA_DISCOVER",
                    name = hostName,
                    ip = primaryIpProvider(),
                    udpPort = AudioPort,
                    webPort,
                    sampleRate = WasapiLoopbackCapture.TargetSampleRate,
                    channels = WasapiLoopbackCapture.TargetChannels
                });
                await _discoverySocket.SendAsync(payload, payload.Length, broadcastEp);
            }
            catch { }

            try { await Task.Delay(1200, ct); } catch { break; }
        }
    }

    private async Task CleanupLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            var now = DateTime.UtcNow;
            foreach (var kv in _clients)
            {
                if ((now - kv.Value.LastSeen).TotalSeconds > 30)
                {
                    _clients.TryRemove(kv.Key, out _);
                }
            }
            try { await Task.Delay(2000, ct); } catch { break; }
        }
    }

    public void Dispose()
    {
        _cts.Cancel();
        _audioSocket.Dispose();
        _discoverySocket.Dispose();
        _cts.Dispose();
    }
}
