namespace Tether.Windows;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        using var single = new Mutex(true, @"Local\Tether.Host", out var first);
        if (!first)
        {
            MessageBox.Show("Tether is already running. Look for its icon in the system tray.", "Tether");
            return;
        }
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2); // real pixel coordinates for capture and input
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new TrayApp());
    }
}
