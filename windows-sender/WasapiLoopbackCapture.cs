using System.Runtime.InteropServices;

namespace WinAirAudio;

public sealed record AudioOutputDevice(string Id, string Name)
{
    public override string ToString() => Name;
}

/// <summary>
/// Captures Windows system playback audio via WASAPI Loopback (default or selected render device),
/// supports live gain/mute, stereo VU peak metering, and outputs 48kHz Int16 stereo PCM frames.
/// </summary>
public sealed class WasapiLoopbackCapture : IDisposable
{
    public const int TargetSampleRate = 48000;
    public const int TargetChannels = 2;

    private Thread? _captureThread;
    private volatile bool _running;
    private readonly Action<byte[], int> _onPcmData;

    public string? SelectedDeviceId { get; set; }
    public float Gain { get; set; } = 1.0f;
    public bool Muted { get; set; }

    public float PeakLeft { get; private set; }
    public float PeakRight { get; private set; }
    public string Status { get; private set; } = "已停止";
    public bool IsRunning => _running;

    public WasapiLoopbackCapture(Action<byte[], int> onPcmData)
    {
        _onPcmData = onPcmData;
    }

    public static List<AudioOutputDevice> GetOutputDevices()
    {
        var result = new List<AudioOutputDevice>
        {
            new("", "默认系统输出设备 (自动跟随)")
        };

        try
        {
            var enumerator = (IMMDeviceEnumerator)Activator.CreateInstance(
                Type.GetTypeFromCLSID(CLSID_MMDeviceEnumerator)!)!;
            try
            {
                Marshal.ThrowExceptionForHR(enumerator.EnumAudioEndpoints(EDataFlow_Render, DEVICE_STATE_ACTIVE, out var collection));
                try
                {
                    Marshal.ThrowExceptionForHR(collection.GetCount(out uint count));
                    for (uint i = 0; i < count; i++)
                    {
                        Marshal.ThrowExceptionForHR(collection.Item(i, out var dev));
                        try
                        {
                            Marshal.ThrowExceptionForHR(dev.GetId(out var id));
                            string name = GetDeviceFriendlyName(dev) ?? id;
                            result.Add(new AudioOutputDevice(id, name));
                        }
                        finally
                        {
                            Marshal.ReleaseComObject(dev);
                        }
                    }
                }
                finally
                {
                    Marshal.ReleaseComObject(collection);
                }
            }
            finally
            {
                Marshal.ReleaseComObject(enumerator);
            }
        }
        catch { }

        return result;
    }

    public void Start()
    {
        if (_running) return;
        _running = true;
        Status = "正在启动采集...";
        _captureThread = new Thread(CaptureLoop)
        {
            IsBackground = true,
            Name = "WASAPI-Loopback",
            Priority = ThreadPriority.Highest
        };
        _captureThread.SetApartmentState(ApartmentState.MTA);
        _captureThread.Start();
    }

    public void Stop()
    {
        _running = false;
        _captureThread?.Join(1200);
        _captureThread = null;
        PeakLeft = 0f;
        PeakRight = 0f;
        Status = "已停止";
    }

    public void Restart()
    {
        if (!_running) return;
        Stop();
        Start();
    }

    public void Dispose() => Stop();

    private void CaptureLoop()
    {
        while (_running)
        {
            try
            {
                RunCaptureSession();
            }
            catch (Exception ex)
            {
                Status = $"采集异常，重试中: {ex.Message}";
                PeakLeft = 0f;
                PeakRight = 0f;
                Thread.Sleep(1500);
            }
        }
    }

    private unsafe void RunCaptureSession()
    {
        var enumerator = (IMMDeviceEnumerator)Activator.CreateInstance(
            Type.GetTypeFromCLSID(CLSID_MMDeviceEnumerator)!)!;

        IMMDevice device;
        if (!string.IsNullOrWhiteSpace(SelectedDeviceId))
        {
            int hr = enumerator.GetDevice(SelectedDeviceId, out device);
            if (hr != 0)
            {
                Marshal.ThrowExceptionForHR(enumerator.GetDefaultAudioEndpoint(EDataFlow_Render, ERole_Console, out device));
            }
        }
        else
        {
            Marshal.ThrowExceptionForHR(enumerator.GetDefaultAudioEndpoint(EDataFlow_Render, ERole_Console, out device));
        }

        string devName = GetDeviceFriendlyName(device) ?? "系统音频";

        var iidAudioClient = IID_IAudioClient;
        Marshal.ThrowExceptionForHR(device.Activate(ref iidAudioClient, CLSCTX_ALL, IntPtr.Zero, out var audioClientObj));
        var audioClient = (IAudioClient)audioClientObj;

        Marshal.ThrowExceptionForHR(audioClient.GetMixFormat(out var mixFormatPtr));

        try
        {
            var fmt = ParseWaveFormat(mixFormatPtr);
            var sessionGuid = Guid.Empty;
            Marshal.ThrowExceptionForHR(audioClient.Initialize(
                AUDCLNT_SHAREMODE_SHARED,
                AUDCLNT_STREAMFLAGS_LOOPBACK,
                200_000,
                0,
                mixFormatPtr,
                ref sessionGuid));

            var iidCapture = IID_IAudioCaptureClient;
            Marshal.ThrowExceptionForHR(audioClient.GetService(ref iidCapture, out var captureObj));
            var captureClient = (IAudioCaptureClient)captureObj;

            Marshal.ThrowExceptionForHR(audioClient.Start());
            Status = $"正在推流 · {devName} ({fmt.SampleRate / 1000.0:0.#}kHz)";

            const int chunkBytes = 240 * 4; // 5ms @ 48kHz stereo PCM16
            var outRing = new byte[chunkBytes];
            int outOffset = 0;

            double resampleRatio = (double)fmt.SampleRate / TargetSampleRate;
            double resamplePos = 0.0;
            float prevL = 0f, prevR = 0f;

            try
            {
                while (_running)
                {
                    int hr = captureClient.GetNextPacketSize(out uint packetFrames);
                    if (hr == AUDCLNT_E_DEVICE_INVALIDATED) break;
                    Marshal.ThrowExceptionForHR(hr);

                    if (packetFrames == 0)
                    {
                        PeakLeft *= 0.85f;
                        PeakRight *= 0.85f;
                        Thread.Sleep(2);
                        continue;
                    }

                    while (packetFrames > 0 && _running)
                    {
                        hr = captureClient.GetBuffer(out IntPtr dataPtr, out uint numFrames, out uint flags, out _, out _);
                        if (hr == AUDCLNT_E_DEVICE_INVALIDATED) return;
                        Marshal.ThrowExceptionForHR(hr);

                        bool isSilent = (flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0 || Muted;
                        float gain = Muted ? 0f : Gain;
                        float localPeakL = 0f, localPeakR = 0f;

                        if (numFrames > 0 && !isSilent)
                        {
                            if (fmt.SampleRate == TargetSampleRate)
                            {
                                for (uint i = 0; i < numFrames; i++)
                                {
                                    ReadStereoFrame(dataPtr, (int)i, fmt, out float l, out float r);
                                    l *= gain; r *= gain;
                                    float al = MathF.Abs(l), ar = MathF.Abs(r);
                                    if (al > localPeakL) localPeakL = al;
                                    if (ar > localPeakR) localPeakR = ar;
                                    WriteStereoInt16(outRing, ref outOffset, l, r, chunkBytes);
                                }
                            }
                            else
                            {
                                while (resamplePos < numFrames)
                                {
                                    int idx0 = (int)Math.Floor(resamplePos);
                                    double frac = resamplePos - idx0;
                                    float l0, r0, l1, r1;
                                    if (idx0 < 0) { l0 = prevL; r0 = prevR; }
                                    else ReadStereoFrame(dataPtr, idx0, fmt, out l0, out r0);

                                    int idx1 = Math.Min(idx0 + 1, (int)numFrames - 1);
                                    ReadStereoFrame(dataPtr, idx1, fmt, out l1, out r1);

                                    float l = (float)(l0 + (l1 - l0) * frac) * gain;
                                    float r = (float)(r0 + (r1 - r0) * frac) * gain;
                                    float al = MathF.Abs(l), ar = MathF.Abs(r);
                                    if (al > localPeakL) localPeakL = al;
                                    if (ar > localPeakR) localPeakR = ar;
                                    WriteStereoInt16(outRing, ref outOffset, l, r, chunkBytes);
                                    resamplePos += resampleRatio;
                                }
                                ReadStereoFrame(dataPtr, (int)numFrames - 1, fmt, out prevL, out prevR);
                                resamplePos -= numFrames;
                            }
                        }

                        PeakLeft = MathF.Min(1f, MathF.Max(localPeakL, PeakLeft * 0.78f));
                        PeakRight = MathF.Min(1f, MathF.Max(localPeakR, PeakRight * 0.78f));

                        Marshal.ThrowExceptionForHR(captureClient.ReleaseBuffer(numFrames));
                        Marshal.ThrowExceptionForHR(captureClient.GetNextPacketSize(out packetFrames));
                    }
                }
            }
            finally
            {
                audioClient.Stop();
                Marshal.ReleaseComObject(captureClient);
            }
        }
        finally
        {
            Marshal.FreeCoTaskMem(mixFormatPtr);
            Marshal.ReleaseComObject(audioClient);
            Marshal.ReleaseComObject(device);
            Marshal.ReleaseComObject(enumerator);
        }
    }

    private void WriteStereoInt16(byte[] buffer, ref int offset, float l, float r, int chunkBytes)
    {
        short sl = FloatToInt16(l);
        short sr = FloatToInt16(r);
        buffer[offset++] = (byte)(sl & 0xFF);
        buffer[offset++] = (byte)((sl >> 8) & 0xFF);
        buffer[offset++] = (byte)(sr & 0xFF);
        buffer[offset++] = (byte)((sr >> 8) & 0xFF);

        if (offset >= chunkBytes)
        {
            _onPcmData(buffer, chunkBytes);
            offset = 0;
        }
    }

    private static short FloatToInt16(float sample)
    {
        if (sample > 1.0f) sample = 1.0f;
        else if (sample < -1.0f) sample = -1.0f;
        return (short)(sample * 32767.0f);
    }

    private static unsafe void ReadStereoFrame(IntPtr dataPtr, int frameIndex, WaveFormatInfo fmt, out float l, out float r)
    {
        byte* basePtr = (byte*)dataPtr + frameIndex * fmt.BlockAlign;
        int ch = fmt.Channels;

        if (fmt.IsFloat && fmt.BitsPerSample == 32)
        {
            float* f = (float*)basePtr;
            l = f[0];
            r = ch > 1 ? f[1] : f[0];
        }
        else if (!fmt.IsFloat && fmt.BitsPerSample == 16)
        {
            short* s = (short*)basePtr;
            l = s[0] / 32768.0f;
            r = ch > 1 ? s[1] / 32768.0f : l;
        }
        else if (!fmt.IsFloat && fmt.BitsPerSample == 32)
        {
            int* i = (int*)basePtr;
            l = i[0] / 2147483648.0f;
            r = ch > 1 ? i[1] / 2147483648.0f : l;
        }
        else
        {
            l = 0f;
            r = 0f;
        }
    }

    private static unsafe WaveFormatInfo ParseWaveFormat(IntPtr ptr)
    {
        ushort tag = *(ushort*)ptr;
        ushort channels = *(ushort*)((byte*)ptr + 2);
        int sampleRate = *(int*)((byte*)ptr + 4);
        ushort blockAlign = *(ushort*)((byte*)ptr + 12);
        ushort bitsPerSample = *(ushort*)((byte*)ptr + 14);

        bool isFloat = tag == 3;
        if (tag == 0xFFFE)
        {
            var subFormat = Marshal.PtrToStructure<Guid>(IntPtr.Add(ptr, 24));
            isFloat = subFormat == KSDATAFORMAT_SUBTYPE_IEEE_FLOAT;
        }

        return new WaveFormatInfo(sampleRate, channels, bitsPerSample, blockAlign, isFloat);
    }

    private static string? GetDeviceFriendlyName(IMMDevice device)
    {
        try
        {
            Marshal.ThrowExceptionForHR(device.OpenPropertyStore(STGM_READ, out var store));
            try
            {
                var key = PKEY_Device_FriendlyName;
                Marshal.ThrowExceptionForHR(store.GetValue(ref key, out var prop));
                try
                {
                    if (prop.vt == VT_LPWSTR && prop.ptr != IntPtr.Zero)
                        return Marshal.PtrToStringUni(prop.ptr);
                }
                finally
                {
                    PropVariantClear(ref prop);
                }
            }
            finally
            {
                Marshal.ReleaseComObject(store);
            }
        }
        catch { }
        return null;
    }

    private readonly record struct WaveFormatInfo(int SampleRate, int Channels, int BitsPerSample, int BlockAlign, bool IsFloat);

    private const int EDataFlow_Render = 0;
    private const int ERole_Console = 0;
    private const int DEVICE_STATE_ACTIVE = 1;
    private const int STGM_READ = 0;
    private const int CLSCTX_ALL = 23;
    private const int AUDCLNT_SHAREMODE_SHARED = 0;
    private const int AUDCLNT_STREAMFLAGS_LOOPBACK = 0x00020000;
    private const uint AUDCLNT_BUFFERFLAGS_SILENT = 0x2;
    private const int AUDCLNT_E_DEVICE_INVALIDATED = unchecked((int)0x88890004);
    private const ushort VT_LPWSTR = 31;

    private static readonly Guid CLSID_MMDeviceEnumerator = new("BCDE0395-E52F-467C-8E3D-C4579291692E");
    private static readonly Guid IID_IAudioClient = new("1CB9AD4C-DBFA-4C32-B178-C2F568A703B2");
    private static readonly Guid IID_IAudioCaptureClient = new("C8ADBD64-E71E-48A0-A4DE-185C395CD317");
    private static readonly Guid KSDATAFORMAT_SUBTYPE_IEEE_FLOAT = new("00000003-0000-0010-8000-00aa00389b71");
    private static readonly PropertyKey PKEY_Device_FriendlyName = new(new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0"), 14);

    [DllImport("ole32.dll")]
    private static extern int PropVariantClear(ref PropVariant pvar);

    [StructLayout(LayoutKind.Sequential)]
    private struct PropertyKey
    {
        public Guid fmtid;
        public uint pid;
        public PropertyKey(Guid fmtid, uint pid) { this.fmtid = fmtid; this.pid = pid; }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PropVariant
    {
        public ushort vt;
        public ushort r1, r2, r3;
        public IntPtr ptr;
        public IntPtr ptr2;
    }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int dwStateMask, out IMMDeviceCollection ppDevices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppEndpoint);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string pwstrId, out IMMDevice ppDevice);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceCollection
    {
        [PreserveSig] int GetCount(out uint pcDevices);
        [PreserveSig] int Item(uint nDevice, out IMMDevice ppDevice);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
        [PreserveSig] int OpenPropertyStore(int stgmAccess, out IPropertyStore ppProperties);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string ppstrId);
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint cProps);
        [PreserveSig] int GetAt(uint iProp, out PropertyKey pkey);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant pv);
    }

    [ComImport, Guid("1CB9AD4C-DBFA-4C32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioClient
    {
        [PreserveSig] int Initialize(int shareMode, int streamFlags, long hnsBufferDuration, long hnsPeriodicity, IntPtr pFormat, [In] ref Guid audioSessionGuid);
        [PreserveSig] int GetBufferSize(out uint pNumBufferFrames);
        [PreserveSig] int GetStreamLatency(out long phnsLatency);
        [PreserveSig] int GetCurrentPadding(out uint pNumPaddingFrames);
        [PreserveSig] int IsFormatSupported(int shareMode, IntPtr pFormat, out IntPtr ppClosestMatch);
        [PreserveSig] int GetMixFormat(out IntPtr ppDeviceFormat);
        [PreserveSig] int GetDevicePeriod(out long phnsDefaultDevicePeriod, out long phnsMinimumDevicePeriod);
        [PreserveSig] int Start();
        [PreserveSig] int Stop();
        [PreserveSig] int Reset();
        [PreserveSig] int SetEventHandle(IntPtr eventHandle);
        [PreserveSig] int GetService(ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object ppv);
    }

    [ComImport, Guid("C8ADBD64-E71E-48A0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioCaptureClient
    {
        [PreserveSig] int GetBuffer(out IntPtr ppData, out uint pNumFramesToRead, out uint pdwFlags, out ulong pu64DevicePosition, out ulong pu64QPCPosition);
        [PreserveSig] int ReleaseBuffer(uint numFramesRead);
        [PreserveSig] int GetNextPacketSize(out uint pNumFramesInNextPacket);
    }
}
