using System.Runtime.InteropServices;

namespace WinAirAudio;

public sealed record AudioOutputDevice(string Id, string Name)
{
    public override string ToString() => Name;
}

public sealed record ConnectedClientInfo(string Name, string Endpoint, string Type, DateTime LastSeen);

/// Managed lifetime for the single Rust WASAPI/UDP engine. Callback buffers are borrowed.
public sealed class WasapiLoopbackCapture : IDisposable
{
    public const int TargetSampleRate = 48000, TargetChannels = 2, AudioPort = 5555;
    private const string Library = "airspeaker";
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void Pcm(IntPtr data, int length);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void Pair([MarshalAs(UnmanagedType.LPUTF8Str)] string first,
                               [MarshalAs(UnmanagedType.LPUTF8Str)] string second);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern int air_open(ushort port, Pcm callback);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void air_close();
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void air_select([MarshalAs(UnmanagedType.LPUTF8Str)] string? id, int microphone);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void air_gain(float gain);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern float air_peak(nuint channel);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void air_devices(int virtualOnly, Pair callback);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void air_snapshot(int clients, Pair callback);

    private readonly Pcm _onWebFrame;
    private float _gain = 1;
    private bool _muted;
    public string? SelectedDeviceId { get; set; }
    public float Gain { get => _gain; set { _gain = value; air_gain(_muted ? 0 : value); } }
    public bool Muted { get => _muted; set { _muted = value; air_gain(value ? 0 : _gain); } }
    public bool IsRunning { get; private set; }
    public float PeakLeft => IsRunning ? air_peak(0) : 0;
    public float PeakRight => IsRunning ? air_peak(1) : 0;
    public string Status => IsRunning ? Snapshot().Capture : "已停止";
    public string MicrophoneStatus => Snapshot().Mic;

    public WasapiLoopbackCapture(WebAudioHub web)
    {
        _onWebFrame = web.BroadcastPcm;
        if (air_open(AudioPort, _onWebFrame) == 0)
            throw new InvalidOperationException("无法打开 UDP 5555，请确认端口未被占用。");
        air_gain(_gain);
    }

    private static (string Capture, string Mic) Snapshot()
    {
        (string Capture, string Mic) result = ("正在启动", "已关闭");
        air_snapshot(0, (capture, mic) => result = (capture, mic.Length > 0 ? mic : "已关闭"));
        return result;
    }

    public List<ConnectedClientInfo> GetClients()
    {
        var list = new List<ConnectedClientInfo>();
        air_snapshot(1, (name, ip) => list.Add(new(name, ip, "原生 UDP", DateTime.UtcNow)));
        return list;
    }

    private static List<AudioOutputDevice> Devices(bool virtualOnly)
    {
        var result = new List<AudioOutputDevice> { new("", virtualOnly ? "关闭电脑麦克风" : "跟随系统默认输出") };
        air_devices(virtualOnly ? 1 : 0, (id, name) => result.Add(new(id, name)));
        return result;
    }

    public static List<AudioOutputDevice> GetOutputDevices() => Devices(false);
    public static List<AudioOutputDevice> GetMicrophoneTargets() => Devices(true);
    public void SetMicrophoneTarget(string id) => air_select(id, 1);
    public void Start() { air_select(SelectedDeviceId ?? "", 0); IsRunning = true; }
    public void Stop() { air_select(null, 0); IsRunning = false; }
    public void Restart() { if (IsRunning) Start(); }

    public void Dispose()
    {
        air_close();
        GC.KeepAlive(_onWebFrame);
    }
}
