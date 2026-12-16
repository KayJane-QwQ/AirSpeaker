using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows;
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
    private Forms.ToolStripMenuItem? _trayToggleItem;
    private Forms.ToolStripMenuItem? _trayAutoStartItem;
    private bool _initializing = true;
    private bool _reallyExiting;
    private int _clientRefreshTick;

    public MainWindow(bool startMinimized)
    {
        InitializeComponent();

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

        var bgColor = isStreaming ? System.Drawing.Color.FromArgb(0, 74, 119) : System.Drawing.Color.FromArgb(40, 42, 48);
        var fgColor = isStreaming ? System.Drawing.Color.FromArgb(168, 199, 250) : System.Drawing.Color.FromArgb(170, 175, 185);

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
    }

    private void UpdateLanUrl()
    {
        var ip = _service.GetPrimaryLanIp();
        WebUrlText.Text = $"http://{ip}:{_service.WebPort}";
    }

    private void UiTimer_Tick(object? sender, EventArgs e)
    {
        double maxBarWidth = 370;
        VuLeftBar.Width = Math.Clamp(_service.Capture.PeakLeft, 0f, 1f) * maxBarWidth;
        VuRightBar.Width = Math.Clamp(_service.Capture.PeakRight, 0f, 1f) * maxBarWidth;

        _clientRefreshTick++;
        if (_clientRefreshTick >= 15) // ~0.75s
        {
            _clientRefreshTick = 0;
            HeroSubtitle.Text = _service.Capture.IsRunning
                ? _service.Capture.Status
                : "48 kHz · 16-bit 立体声 · 5ms UDP";
            RefreshClientsList();
            UpdateLanUrl();
        }
    }

    private void RefreshClientsList()
    {
        var clients = _service.GetAllClients();
        ClientCountText.Text = $"{clients.Count} 台在线";
        ClientsPanel.Children.Clear();

        if (clients.Count == 0)
        {
            ClientsPanel.Children.Add(new Border
            {
                Background = (System.Windows.Media.Brush)FindResource("MdSurfaceContainerHigh"),
                CornerRadius = new CornerRadius(16),
                Padding = new Thickness(14, 12, 14, 12),
                Child = new TextBlock
                {
                    Text = "等待 iPad 连接... 请在 iPad 打开 AirSpeaker App 自动发现配对，或用 Safari 访问下方地址。",
                    FontSize = 12,
                    Foreground = (System.Windows.Media.Brush)FindResource("MdOnSurfaceVariant"),
                    TextWrapping = TextWrapping.Wrap
                }
            });
            return;
        }

        foreach (var c in clients)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var info = new StackPanel();
            info.Children.Add(new TextBlock
            {
                Text = c.Name,
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Foreground = (System.Windows.Media.Brush)FindResource("MdOnSurface")
            });
            info.Children.Add(new TextBlock
            {
                Text = c.Endpoint,
                FontSize = 11,
                Foreground = (System.Windows.Media.Brush)FindResource("MdOnSurfaceVariant"),
                Margin = new Thickness(0, 2, 0, 0)
            });

            var badge = new Border
            {
                Background = (System.Windows.Media.Brush)FindResource("MdTertiaryContainer"),
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(10, 4, 10, 4),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = c.Type,
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = (System.Windows.Media.Brush)FindResource("MdOnTertiaryContainer")
                }
            };
            Grid.SetColumn(badge, 1);

            grid.Children.Add(info);
            grid.Children.Add(badge);

            ClientsPanel.Children.Add(new Border
            {
                Background = (System.Windows.Media.Brush)FindResource("MdSurfaceContainerHigh"),
                CornerRadius = new CornerRadius(16),
                Padding = new Thickness(14, 10, 14, 10),
                Margin = new Thickness(0, 0, 0, 8),
                Child = grid
            });
        }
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

        HeroCard.Background = (System.Windows.Media.Brush)FindResource(live ? "MdPrimaryContainer" : "MdSurfaceContainer");
        HeroTitle.Text = live ? "正在向局域网实时推流" : "点击开始向 iPad 推送音频";
        ToggleStreamIcon.Text = live ? "■" : "▶";
        StatusChip.Background = (System.Windows.Media.Brush)FindResource(live ? "MdTertiaryContainer" : "MdSurfaceContainerHigh");
        StatusDot.Fill = (System.Windows.Media.Brush)FindResource(live ? "MdOnTertiaryContainer" : "MdOutline");
        StatusChipText.Foreground = (System.Windows.Media.Brush)FindResource(live ? "MdOnTertiaryContainer" : "MdOnSurfaceVariant");
        StatusChipText.Text = live ? "推流中" : "待机中";

        if (_trayToggleItem != null) _trayToggleItem.Text = live ? "停止推流" : "开始推流";
        _trayIcon.Icon = GenerateSpeakerIcon(live);
        _trayIcon.Text = live ? "WinAirAudio — 正在推流" : "WinAirAudio — 待机中";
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

    private void CloseBtn_Click(object sender, RoutedEventArgs e)
    {
        if (TrayOnCloseSwitch.IsChecked == true && !_reallyExiting)
        {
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
        MuteBtn.Content = _service.Capture.Muted ? "已静音" : "静音";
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
