namespace Deskport.Windows;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2); // real pixel coordinates for capture and input
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);

        if (args.Contains("--uninstall")) { _ = Installer.Uninstall(); return; }
        // Lock screen / UAC support (see SecureDesktop.cs).
        if (args.Contains("--service")) { System.ServiceProcess.ServiceBase.Run(new SecureServiceHost()); return; }
        if (args.Contains("--secure-agent")) { SecureAgent.Run(); return; }
        if (args.Contains("--install-service")) { Environment.Exit(SecureService.Install()); }
        if (args.Contains("--uninstall-service")) { Environment.Exit(SecureService.Uninstall()); }

        var single = new Mutex(true, @"Local\Deskport.Host", out var first);
        if (!first)
        {
            MessageBox.Show("Deskport is already running. Look for its icon in the system tray.", "Deskport");
            return;
        }

        // Run from the download folder: offer to install properly (Start menu, start with Windows, Settings → Apps).
        if (!Installer.IsInstalled && !args.Contains("--portable"))
        {
            var answer = MessageBox.Show(
                "Install Deskport on this PC?\n\nIt adds Deskport to the Start menu, starts it with Windows, and can be removed in Settings → Apps. No admin rights needed.\n\nChoose No to just run it from this folder.",
                "Deskport", MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question);
            if (answer == DialogResult.Cancel) return;
            if (answer == DialogResult.Yes && Installer.Install())
            {
                single.ReleaseMutex();
                single.Dispose();
                Installer.LaunchInstalled();
                return;
            }
        }

        try { Application.Run(new TrayApp()); }
        finally { single.ReleaseMutex(); single.Dispose(); }
    }
}
