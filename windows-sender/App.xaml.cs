using System.Windows;

namespace WinAirAudio;

public partial class App : System.Windows.Application
{
    private Mutex? _singleInstanceMutex;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _singleInstanceMutex = new Mutex(true, "WinAirAudio_SingleInstance_Mutex", out bool isNew);
        if (!isNew)
        {
            _singleInstanceMutex.Dispose();
            _singleInstanceMutex = null;
            System.Windows.MessageBox.Show("WinAirAudio 已在后台运行，请检查右下角系统托盘图标。", "WinAirAudio", MessageBoxButton.OK, MessageBoxImage.Information);
            Shutdown();
            return;
        }

        bool startMinimized = e.Args.Any(a => a.Equals("--minimized", StringComparison.OrdinalIgnoreCase));
        MainWindow mainWindow;
        try
        {
            mainWindow = new MainWindow(startMinimized);
        }
        catch (Exception ex) when (ex is DllNotFoundException or BadImageFormatException or EntryPointNotFoundException or InvalidOperationException)
        {
            string message = ex is InvalidOperationException ? ex.Message : "请确保同版本的 airspeaker.dll 与 WinAirAudio.exe 位于同一目录。";
            System.Windows.MessageBox.Show(message, "WinAirAudio 启动失败", MessageBoxButton.OK, MessageBoxImage.Error);
            Shutdown(1);
            return;
        }
        MainWindow = mainWindow;

        if (!startMinimized)
        {
            mainWindow.Show();
        }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _singleInstanceMutex?.ReleaseMutex();
        _singleInstanceMutex?.Dispose();
        base.OnExit(e);
    }
}
