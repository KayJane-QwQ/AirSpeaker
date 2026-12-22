using System.Collections.Concurrent;
using System.Net.WebSockets;
using System.Threading.Channels;

namespace WinAirAudio;

public sealed class WebAudioHub
{
    private readonly ConcurrentDictionary<Guid, (Channel<byte[]> Channel, string RemoteIp, DateTime ConnectedAt)> _clients = new();

    public int ClientCount => _clients.Count;

    public IReadOnlyList<ConnectedClientInfo> GetClients() =>
        _clients.Values.Select(v => new ConnectedClientInfo("Safari 网页音响", v.RemoteIp, "WebSocket", v.ConnectedAt)).ToList();

    public void BroadcastPcm(IntPtr pcmData, int length)
    {
        if (_clients.IsEmpty) return;

        var copy = new byte[length];
        System.Runtime.InteropServices.Marshal.Copy(pcmData, copy, 0, length);

        foreach (var entry in _clients.Values)
        {
            entry.Channel.Writer.TryWrite(copy);
        }
    }

    public async Task HandleWebSocketAsync(WebSocket ws, string remoteIp, CancellationToken ct)
    {
        var id = Guid.NewGuid();
        var channel = Channel.CreateBounded<byte[]>(new BoundedChannelOptions(12)
        {
            FullMode = BoundedChannelFullMode.DropOldest,
            SingleReader = true,
            SingleWriter = false
        });

        _clients[id] = (channel, remoteIp, DateTime.UtcNow);
        using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(ct);

        var readTask = Task.Run(async () =>
        {
            var recvBuf = new byte[256];
            try
            {
                while (ws.State == WebSocketState.Open && !linkedCts.IsCancellationRequested)
                {
                    var res = await ws.ReceiveAsync(recvBuf, linkedCts.Token);
                    if (res.MessageType == WebSocketMessageType.Close) break;
                }
            }
            catch { }
            finally { linkedCts.Cancel(); }
        });

        try
        {
            var batch = new byte[1920];
            int batchOffset = 0;

            await foreach (var chunk in channel.Reader.ReadAllAsync(linkedCts.Token))
            {
                if (ws.State != WebSocketState.Open) break;
                if (batchOffset + chunk.Length <= batch.Length)
                {
                    Buffer.BlockCopy(chunk, 0, batch, batchOffset, chunk.Length);
                    batchOffset += chunk.Length;
                }
                if (batchOffset >= batch.Length)
                {
                    await ws.SendAsync(new ArraySegment<byte>(batch, 0, batchOffset), WebSocketMessageType.Binary, true, linkedCts.Token);
                    batchOffset = 0;
                }
            }
        }
        catch { }
        finally
        {
            _clients.TryRemove(id, out _);
            linkedCts.Cancel();
            try { await readTask; } catch { }
        }
    }
}
