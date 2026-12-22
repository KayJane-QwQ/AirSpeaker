using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Logging;

namespace WinAirAudio;

/// <summary>
/// Coordinates WASAPI loopback capture, UDP native streaming/discovery, and Kestrel HTTP/WebSocket server.
/// </summary>
public sealed class AudioStreamingService : IDisposable
{
    public int WebPort { get; }
    public string HostName { get; } = Environment.MachineName;
    public WasapiLoopbackCapture Capture { get; }
    private readonly CancellationTokenSource _discovery = new();
    public WebAudioHub WebHub { get; }

    private WebApplication? _webApp;
    private Task? _webTask;

    public AudioStreamingService(int webPort = 8080)
    {
        WebPort = webPort;
        WebHub = new WebAudioHub();
        Capture = new WasapiLoopbackCapture(WebHub);
    }

    private async Task AnnounceAsync(CancellationToken ct)
    {
        using var socket = new UdpClient { EnableBroadcast = true };
        var destination = new IPEndPoint(IPAddress.Broadcast, 5556);
        using var timer = new PeriodicTimer(TimeSpan.FromMilliseconds(1200));
        try
        {
            do
            {
                try
                {
                    var data = System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(new
                    {
                        magic = "WAA_DISCOVER", name = HostName, ip = GetPrimaryLanIp(),
                        udpPort = WasapiLoopbackCapture.AudioPort, webPort = WebPort,
                        sampleRate = WasapiLoopbackCapture.TargetSampleRate, channels = WasapiLoopbackCapture.TargetChannels
                    });
                    await socket.SendAsync(data, destination, ct);
                }
                catch (SocketException) { /* Network adapter unavailable; retry next beacon. */ }
                catch (NetworkInformationException) { }
            } while (await timer.WaitForNextTickAsync(ct));
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { }
    }

    public void StartNetworkServers()
    {
        var token = _discovery.Token;
        _ = Task.Run(() => AnnounceAsync(token));

        var wwwrootPath = Path.Combine(AppContext.BaseDirectory, "wwwroot");
        var builder = WebApplication.CreateBuilder(new WebApplicationOptions
        {
            ContentRootPath = AppContext.BaseDirectory,
            WebRootPath = wwwrootPath
        });
        builder.Logging.ClearProviders();
        builder.WebHost.UseUrls($"http://0.0.0.0:{WebPort}");

        var app = builder.Build();
        app.UseWebSockets(new WebSocketOptions { KeepAliveInterval = TimeSpan.FromSeconds(15) });

        if (Directory.Exists(wwwrootPath))
        {
            var provider = new PhysicalFileProvider(wwwrootPath);
            app.UseDefaultFiles(new DefaultFilesOptions { FileProvider = provider });
            app.UseStaticFiles(new StaticFileOptions { FileProvider = provider });
        }

        app.MapGet("/api/status", () => Results.Json(new
        {
            hostName = HostName,
            primaryIp = GetPrimaryLanIp(),
            sampleRate = WasapiLoopbackCapture.TargetSampleRate,
            channels = WasapiLoopbackCapture.TargetChannels,
            udpPort = WasapiLoopbackCapture.AudioPort,
            udpClients = Capture.GetClients().Count,
            webClients = WebHub.ClientCount,
            captureStatus = Capture.Status,
            isStreaming = Capture.IsRunning
        }));

        app.Map("/ws/audio", async context =>
        {
            if (!context.WebSockets.IsWebSocketRequest)
            {
                context.Response.StatusCode = StatusCodes.Status400BadRequest;
                return;
            }
            using var ws = await context.WebSockets.AcceptWebSocketAsync();
            var remoteIp = context.Connection.RemoteIpAddress?.ToString() ?? "unknown";
            await WebHub.HandleWebSocketAsync(ws, remoteIp, context.RequestAborted);
        });

        _webApp = app;
        _webTask = app.StartAsync();
    }

    public List<ConnectedClientInfo> GetAllClients()
    {
        var list = new List<ConnectedClientInfo>();
        list.AddRange(Capture.GetClients());
        list.AddRange(WebHub.GetClients());
        return list;
    }

    public string GetPrimaryLanIp() => GetLanIpAddresses().FirstOrDefault() ?? "127.0.0.1";

    public static List<string> GetLanIpAddresses()
    {
        var list = new List<string>();
        foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (ni.OperationalStatus != OperationalStatus.Up) continue;
            if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            var desc = ni.Description.ToLowerInvariant();
            if (desc.Contains("virtual") || desc.Contains("vmware") || desc.Contains("hyper-v") ||
                desc.Contains("vpn") || desc.Contains("wintun") || desc.Contains("clash") ||
                desc.Contains("mihomo") || desc.Contains("sing-box") || desc.Contains("tailscale"))
                continue;

            foreach (var ua in ni.GetIPProperties().UnicastAddresses)
            {
                if (ua.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ua.Address))
                {
                    var bytes = ua.Address.GetAddressBytes();
                    if (bytes[0] == 169 && bytes[1] == 254) continue;
                    if (bytes[0] == 198 && (bytes[1] == 18 || bytes[1] == 19)) continue;
                    list.Add(ua.Address.ToString());
                }
            }
        }
        return list;
    }

    public void Dispose()
    {
        Capture.Dispose();
        _discovery.Cancel();
        _discovery.Dispose();
        using var cts = new CancellationTokenSource(1000);
        try { _webApp?.StopAsync(cts.Token).GetAwaiter().GetResult(); } catch { }
        try { _webApp?.DisposeAsync().AsTask().GetAwaiter().GetResult(); } catch { }
    }
}
