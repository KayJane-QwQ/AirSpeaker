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
    public UdpAudioServer UdpServer { get; }
    public WebAudioHub WebHub { get; }

    private WebApplication? _webApp;
    private Task? _webTask;

    public AudioStreamingService(int webPort = 8080)
    {
        WebPort = webPort;
        UdpServer = new UdpAudioServer();
        WebHub = new WebAudioHub();
        Capture = new WasapiLoopbackCapture((pcm, len) =>
        {
            UdpServer.BroadcastAudioFrame(pcm, len);
            WebHub.BroadcastPcm(pcm, len);
        });
    }

    public void StartNetworkServers()
    {
        UdpServer.Start(HostName, GetPrimaryLanIp, WebPort);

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
            udpPort = UdpAudioServer.AudioPort,
            udpClients = UdpServer.ClientCount,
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
        list.AddRange(UdpServer.GetClients());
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
        UdpServer.Dispose();
        using var cts = new CancellationTokenSource(1000);
        try { _webApp?.StopAsync(cts.Token).GetAwaiter().GetResult(); } catch { }
        try { _webApp?.DisposeAsync().AsTask().GetAwaiter().GetResult(); } catch { }
    }
}
