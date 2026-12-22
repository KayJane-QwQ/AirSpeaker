using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace WinAirAudio;

public partial class MainWindow : Window
{
    private readonly AppSettings _settings;
    private readonly AudioStreamingService _service;
    private readonly DispatcherTimer _uiTimer;
    private readonly Forms.NotifyIcon _trayIcon;
    private readonly Forms.ToolStripMenuItem _trayMicrophoneStatus = new();
    private readonly Forms.ToolStripMenuItem _trayStopMicrophone = new("关闭 iPad 麦克风");
    private Forms.ToolStripMenuItem? _trayToggleItem;
    private Forms.ToolStripMenuItem? _trayAutoStartItem;
    private bool _initializing = true;
    private bool _reallyExiting;
    private int _clientRefreshTick;
    private List<ConnectedClientInfo> _displayedClients = [];

    public MainWindow(bool startMinimized)
    {
        InitializeComponent();
        MaxHeight = SystemParameters.WorkArea.Height;
        DrawWave();

        _settings = AppSettings.Load();
        _service = new AudioStreamingService(_settings.WebPort);

        LoadAudioDevices();
        GainSlider.Value = Math.Clamp(_settings.Gain * 100.0, 0, 150);
        _service.Capture.Gain = _settings.Gain;
        AutoStartSwitch.IsChecked = StartupManager.IsAutoStartEnabled();
        AutoStreamSwitch.IsChecked = _settings.AutoStreamOnLaunch;
        TrayOnCloseSwitch.IsChecked = _settings.MinimizeToTrayOnClose;

        _trayIcon = CreateTrayIcon();

        _service.StartNetworkServers();
        if (_settings.AutoStreamOnLaunch)
        {
            _service.Capture.Start();
        }

        _initializing = false;
        UpdateStreamingVisuals();
        UpdateLanUrl();

        _uiTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(50) };
        _uiTimer.Tick += UiTimer_Tick;
        _uiTimer.Start();

        if (startMinimized)
        {
            Hide();
        }
    }

    private Forms.NotifyIcon CreateTrayIcon()
    {
        var icon = new Forms.NotifyIcon
        {
            Icon = GenerateSpeakerIcon(isStreaming: _settings.AutoStreamOnLaunch),
            Visible = true,
            Text = "WinAirAudio — iPad 无线音响"
        };

        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("打开主界面", null, (_, _) => RestoreWindow());

        _trayToggleItem = new Forms.ToolStripMenuItem("停止推流", null, (_, _) => Dispatcher.Invoke(ToggleStreaming));
        menu.Items.Add(_trayToggleItem);

        _trayMicrophoneStatus.Click += (_, _) =>
        {
            RestoreWindow();
            ShowMicrophoneCard();
        };
        menu.Items.Add(_trayMicrophoneStatus);
        _trayStopMicrophone.Click += (_, _) => Dispatcher.Invoke(() => MicrophoneComboBox.SelectedIndex = 0);
        menu.Items.Add(_trayStopMicrophone);
        menu.Items.Add(new Forms.ToolStripSeparator());

        _trayAutoStartItem = new Forms.ToolStripMenuItem("Windows 开机自启动")
        {
            CheckOnClick = true,
            Checked = StartupManager.IsAutoStartEnabled()
        };
        _trayAutoStartItem.Click += (_, _) => Dispatcher.Invoke(() =>
        {
            AutoStartSwitch.IsChecked = _trayAutoStartItem.Checked;
        });
        menu.Items.Add(_trayAutoStartItem);

        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("完全退出", null, (_, _) => Dispatcher.Invoke(ExitApplication));

        icon.ContextMenuStrip = menu;
        icon.DoubleClick += (_, _) => Dispatcher.Invoke(RestoreWindow);
        return icon;
    }

    private static Icon GenerateSpeakerIcon(bool isStreaming)
    {
        using var bmp = new Bitmap(32, 32);
        using var g = Graphics.FromImage(bmp);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.Clear(System.Drawing.Color.Transparent);

        var bgColor = isStreaming ? System.Drawing.Color.FromArgb(21, 60, 61) : System.Drawing.Color.FromArgb(24, 41, 95);
        var fgColor = isStreaming ? System.Drawing.Color.FromArgb(116, 225, 205) : System.Drawing.Color.FromArgb(184, 196, 255);

        using var bgBrush = new SolidBrush(bgColor);
        g.FillEllipse(bgBrush, 1, 1, 30, 30);

        using var fgBrush = new SolidBrush(fgColor);
        g.FillRectangle(fgBrush, 8, 12, 5, 8);
        g.FillPolygon(fgBrush, new[] { new PointF(13, 12), new PointF(19, 7), new PointF(19, 25), new PointF(13, 20) });

        using var pen = new System.Drawing.Pen(fgColor, 2f);
        g.DrawArc(pen, 18, 11, 6, 10, -55, 110);

        return System.Drawing.Icon.FromHandle(bmp.GetHicon());
    }

    private void LoadAudioDevices()
    {
        var devices = WasapiLoopbackCapture.GetOutputDevices();
        DeviceComboBox.ItemsSource = devices;

        var selected = devices.FirstOrDefault(d => d.Id == (_settings.SelectedDeviceId ?? "")) ?? devices.First();
        DeviceComboBox.SelectedItem = selected;
        _service.Capture.SelectedDeviceId = selected.Id;

        // A microphone route is an explicit choice for this session only.
        string previousId = (MicrophoneComboBox.SelectedItem as AudioOutputDevice)?.Id ?? "";
        var targets = WasapiLoopbackCapture.GetMicrophoneTargets();
        MicrophoneComboBox.ItemsSource = targets;
        var target = targets.FirstOrDefault(d => d.Id == previousId) ?? targets[0];
        MicrophoneComboBox.SelectedItem = target;
        if (previousId != target.Id) _service.Capture.SetMicrophoneTarget("");
        MicrophoneHint.Text = targets.Count == 1
            ? "未找到虚拟音频线。请安装第三方驱动 VB-CABLE 后刷新设备。"
            : "此处选 CABLE Input，不要选扬声器。在会议软件中将麦克风设为 CABLE Output。";
    }

    private void UpdateMicrophoneStatus()
    {
        bool routed = MicrophoneComboBox.SelectedIndex > 0;
        string status = _service.Capture.MicrophoneStatus;
        MicrophoneStatusText.Text = status;
        MicShortcut.Visibility = routed ? Visibility.Visible : Visibility.Collapsed;
        _trayStopMicrophone.Enabled = routed;
        _trayMicrophoneStatus.Text = $"iPad 麦克风：{status}";
        string tooltip = $"WinAirAudio · {StatusChipText.Text}\n{_trayMicrophoneStatus.Text}";
        _trayIcon.Text = tooltip.Length > 127 ? tooltip[..126] + "…" : tooltip;
    }

    private void UpdateLanUrl()
    {
        var ip = _service.GetPrimaryLanIp();
        WebUrlText.Text = $"http://{ip}:{_service.WebPort}";
    }

    private void DrawWave()
    {
        // Build the ribbon once; only the render transform changes on audio ticks.
        void AddCurve(FormattableString path, double strength)
        {
            var curve = Geometry.Parse(FormattableString.Invariant(path));
            curve.Freeze();
            Wave.Children.Add(new System.Windows.Shapes.Path
            {
                Data = curve,
                Stroke = (System.Windows.Media.Brush)FindResource("MdWave"),
                StrokeThickness = 0.8 + strength,
                Opacity = 0.22 + 0.64 * strength
            });
        }

        for (int i = 0; i <= 20; i++)
        {
            double t = i / 20.0;
            double strength = t * t * t;
            AddCurve($"M0 53 C86 53 115 {118 - 26*t} 206 {54 - 28*t} C293 {-8 - 21*t} 326 {116 - 36*t} 418 {59 - 22*t} Q452 30 480 50", strength);
            AddCurve($"M0 53 C115 56 96 {-6 + 30*t} 211 {47 + 23*t} C326 {105 + 40*t} 326 {-26 + 38*t} 480 {45 + 14*t}", strength);
        }
    }

    private void UiTimer_Tick(object? sender, EventArgs e)
    {
        if (++_clientRefreshTick >= 15) // Keep the tray accurate even when the window is hidden.
        {
            _clientRefreshTick = 0;
            UpdateMicrophoneStatus();
            if (IsVisible)
            {
                if (_service.Capture.IsRunning) HeroSubtitle.Text = _service.Capture.Status;
                RefreshClientsList();
                UpdateLanUrl();
            }
        }

        if (!IsVisible) return;
        LeftLevel.ScaleX = Math.Clamp(_service.Capture.PeakLeft, 0f, 1f);
        RightLevel.ScaleX = Math.Clamp(_service.Capture.PeakRight, 0f, 1f);
        if (SystemParameters.ClientAreaAnimation)
        {
            double level = Math.Sqrt(Math.Max(LeftLevel.ScaleX, RightLevel.ScaleX));
            WaveScale.ScaleY = _service.Capture.IsRunning ? 0.5 + level * 0.6 : 0.9;
        }
    }

    private void RefreshClientsList()
    {
        var clients = _service.GetAllClients();
        // Heartbeats change LastSeen without changing the rows on screen.
        static (string, string, string) Row(ConnectedClientInfo c) => (c.Name, c.Endpoint, c.Type);
        if (clients.Select(Row).SequenceEqual(_displayedClients.Select(Row))) return;
        ClientCountText.Text = $"{clients.Count} 台在线";
        _displayedClients = clients;
        ClientsPanel.ItemsSource = clients;
    }

    private void ToggleStreaming()
    {
        if (_service.Capture.IsRunning)
            _service.Capture.Stop();
        else
            _service.Capture.Start();

        UpdateStreamingVisuals();
    }

    private void UpdateStreamingVisuals()
    {
        bool live = _service.Capture.IsRunning;

        HeroTitle.Text = "Windows 音频";
        HeroSubtitle.Text = live ? _service.Capture.Status : "48 kHz · 16 位立体声 · 5 ms 分包";
        ToggleStreamIcon.Data = Geometry.Parse(live ? "M0 0 H13 V13 H0 Z" : "M0 0 L13 8 0 16 Z");
        ToggleStreamLabel.Text = live ? "停止推流" : "开始推流";
        AutomationProperties.SetName(ToggleStreamBtn, ToggleStreamLabel.Text);
        StatusChip.Background = (System.Windows.Media.Brush)FindResource(live ? "MdTertiaryContainer" : "MdSurfaceContainerHigh");
        StatusDot.Fill = (System.Windows.Media.Brush)FindResource(live ? "MdOnTertiaryContainer" : "MdOutline");
        StatusChipText.Foreground = (System.Windows.Media.Brush)FindResource(live ? "MdOnTertiaryContainer" : "MdOnSurfaceVariant");
        StatusChipText.Text = !live ? "待机" : _service.Capture.Muted ? "已静音" : "推流中";

        if (_trayToggleItem != null) _trayToggleItem.Text = ToggleStreamLabel.Text;
        _trayIcon.Icon = GenerateSpeakerIcon(live);
        UpdateMicrophoneStatus();
    }

    private void RestoreWindow()
    {
        Show();
        WindowState = WindowState.Normal;
        Activate();
    }

    private void ExitApplication()
    {
        if (_reallyExiting) return;
        _reallyExiting = true;

        try { _uiTimer.Stop(); } catch { }
        try { Hide(); } catch { }
        try
        {
            _trayIcon.Visible = false;
            _trayIcon.Dispose();
        }
        catch { }

        // Dispose network & audio capture with a hard 600ms ceiling so Kestrel/WinForms never leave a zombie process
        var disposeTask = Task.Run(() =>
        {
            try { _service.Dispose(); } catch { }
        });
        disposeTask.Wait(600);

        Environment.Exit(0);
    }

    private void TitleBar_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left) DragMove();
    }

    private void MinimizeBtn_Click(object sender, RoutedEventArgs e) => Hide();

    private void CloseBtn_Click(object sender, RoutedEventArgs e) => Close();

    protected override void OnClosing(System.ComponentModel.CancelEventArgs e)
    {
        base.OnClosing(e);
        if (e.Cancel) return;
        if (TrayOnCloseSwitch.IsChecked == true && !_reallyExiting)
        {
            e.Cancel = true;
            Hide();
        }
        else
        {
            ExitApplication();
        }
    }

    private void ToggleStreamBtn_Click(object sender, RoutedEventArgs e) => ToggleStreaming();

    private void RefreshDevicesBtn_Click(object sender, RoutedEventArgs e)
    {
        _initializing = true;
        LoadAudioDevices();
        _initializing = false;
        UpdateMicrophoneStatus();
    }

    private void MicShortcut_Click(object sender, RoutedEventArgs e) => ShowMicrophoneCard();

    private void ShowMicrophoneCard()
    {
        MicrophoneComboBox.Focus();
        MicrophoneCard.BringIntoView();
    }

    private void MicrophoneComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing || MicrophoneComboBox.SelectedItem is not AudioOutputDevice target) return;
        _service.Capture.SetMicrophoneTarget(target.Id);
        UpdateMicrophoneStatus();
    }

    private void DeviceComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        if (DeviceComboBox.SelectedItem is AudioOutputDevice dev)
        {
            _settings.SelectedDeviceId = dev.Id;
            _settings.Save();
            _service.Capture.SelectedDeviceId = dev.Id;
            _service.Capture.Restart();
        }
    }

    private void GainSlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (GainLabel == null) return;
        int pct = (int)Math.Round(e.NewValue);
        GainLabel.Text = $"{pct}%";
        if (_initializing) return;

        _service.Capture.Gain = pct / 100f;
        _settings.Gain = _service.Capture.Gain;
        _settings.Save();
    }

    private void MuteBtn_Click(object sender, RoutedEventArgs e)
    {
        _service.Capture.Muted = !_service.Capture.Muted;
        MuteBtn.Content = _service.Capture.Muted ? "取消静音" : "静音";
        if (_service.Capture.IsRunning) StatusChipText.Text = _service.Capture.Muted ? "已静音" : "推流中";
        UpdateMicrophoneStatus();
        MuteBtn.Background = (System.Windows.Media.Brush)FindResource(_service.Capture.Muted ? "MdErrorContainer" : "MdSecondaryContainer");
        MuteBtn.Foreground = (System.Windows.Media.Brush)FindResource(_service.Capture.Muted ? "MdOnErrorContainer" : "MdOnPrimaryContainer");
    }

    private void CopyUrlBtn_Click(object sender, RoutedEventArgs e)
    {
        System.Windows.Clipboard.SetText(WebUrlText.Text);
        if (sender is System.Windows.Controls.Button btn)
        {
            btn.Content = "已复制";
            var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.5) };
            t.Tick += (_, _) => { btn.Content = "复制"; t.Stop(); };
            t.Start();
        }
    }

    private void ShowSettings_Checked(object sender, RoutedEventArgs e)
    {
        Dispatcher.InvokeAsync(() => SettingsCard.BringIntoView(), DispatcherPriority.Loaded);
    }

    private void AutoStartSwitch_Changed(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        bool enable = AutoStartSwitch.IsChecked == true;
        StartupManager.SetAutoStart(enable);
        if (_trayAutoStartItem != null) _trayAutoStartItem.Checked = enable;
    }

    private void SettingSwitch_Changed(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _settings.AutoStreamOnLaunch = AutoStreamSwitch.IsChecked == true;
        _settings.MinimizeToTrayOnClose = TrayOnCloseSwitch.IsChecked == true;
        _settings.Save();
    }
}
