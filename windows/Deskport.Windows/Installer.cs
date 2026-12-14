using System.Diagnostics;
using Microsoft.Win32;

namespace Deskport.Windows;

/// <summary>
/// Installs the app from wherever it was unzipped into %LocalAppData%\Programs\Deskport (no admin needed):
/// Start menu shortcut, start with Windows, and an entry in Settings → Apps so it can be uninstalled normally.
/// </summary>
internal static class Installer
{
    public static readonly string InstallDir =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Deskport");
    private static string InstalledExe => Path.Combine(InstallDir, "Deskport.exe");
    private static string ShortcutPath =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Deskport.lnk");
    private const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\Deskport";

    public static bool IsInstalled =>
        string.Equals(Path.GetFullPath(AppContext.BaseDirectory).TrimEnd('\\'), InstallDir, StringComparison.OrdinalIgnoreCase);

    /// <summary>Copies this folder into place, registers it and starts the installed copy. Returns false on failure.</summary>
    public static bool Install()
    {
        try
        {
            Directory.CreateDirectory(InstallDir);
            var source = AppContext.BaseDirectory;
            foreach (var file in Directory.GetFiles(source, "*", SearchOption.AllDirectories))
            {
                var target = Path.Combine(InstallDir, Path.GetRelativePath(source, file));
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                File.Copy(file, target, overwrite: true);
            }
            CreateShortcut();
            Register();
            using (var run = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"))
                run.SetValue("Deskport", $"\"{InstalledExe}\"");
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            MessageBox.Show("Couldn't install Deskport: " + e.Message, "Deskport", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return false;
        }
    }

    public static void LaunchInstalled() => Process.Start(new ProcessStartInfo(InstalledExe) { UseShellExecute = true });

    private static void CreateShortcut()
    {
        // WScript.Shell is in every Windows; using it late-bound avoids a COM interop reference.
        var type = Type.GetTypeFromProgID("WScript.Shell");
        if (type is null) return;
        dynamic shell = Activator.CreateInstance(type)!;
        dynamic link = shell.CreateShortcut(ShortcutPath);
        link.TargetPath = InstalledExe;
        link.WorkingDirectory = InstallDir;
        link.Description = "Control this PC from your iPhone or iPad";
        link.Save();
    }

    private static void Register()
    {
        using var key = Registry.CurrentUser.CreateSubKey(UninstallKey);
        var version = typeof(Installer).Assembly.GetName().Version;
        key.SetValue("DisplayName", "Deskport");
        key.SetValue("DisplayVersion", version is null ? "0" : $"{version.Major}.{version.Minor}.{version.Build}");
        key.SetValue("Publisher", "Deskport");
        key.SetValue("DisplayIcon", InstalledExe);
        key.SetValue("InstallLocation", InstallDir);
        key.SetValue("UninstallString", $"\"{InstalledExe}\" --uninstall");
        key.SetValue("NoModify", 1, RegistryValueKind.DWord);
        key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
        var bytes = Directory.GetFiles(InstallDir, "*", SearchOption.AllDirectories).Sum(f => new FileInfo(f).Length);
        key.SetValue("EstimatedSize", (int)(bytes / 1024), RegistryValueKind.DWord);
    }

    /// <summary>Stops every other running copy, removes shortcuts and registry entries, then deletes the folder.</summary>
    public static bool Uninstall()
    {
        if (MessageBox.Show("Uninstall Deskport from this PC?", "Deskport", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK)
            return false;
        var removeData = MessageBox.Show("Also delete Deskport's settings and paired devices?", "Deskport",
            MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;

        var self = Environment.ProcessId;
        foreach (var p in Process.GetProcessesByName("Deskport"))
        {
            try { if (p.Id != self) p.Kill(entireProcessTree: true); } catch (Exception) { /* already gone */ }
        }

        if (SecureService.IsInstalled) SecureService.RunElevated("--uninstall-service");

        using (var run = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run", writable: true))
            run?.DeleteValue("Deskport", throwOnMissingValue: false);
        Registry.CurrentUser.DeleteSubKeyTree(UninstallKey, throwOnMissingSubKey: false);
        try { File.Delete(ShortcutPath); } catch (IOException) { }

        var folders = new List<string> { InstallDir };
        if (removeData) folders.Add(Config.FolderPath);
        // This exe is still running, so let cmd delete the folder a moment after we exit.
        var commands = string.Join(" & ", folders.Select(f => $"rmdir /s /q \"{f}\""));
        // `ping` rather than `timeout`: timeout fails when there's no console to read from.
        Process.Start(new ProcessStartInfo("cmd.exe", $"/c ping -n 4 127.0.0.1 >nul & {commands}")
        { CreateNoWindow = true, UseShellExecute = false });
        MessageBox.Show("Deskport has been uninstalled.", "Deskport");
        return true;
    }
}
