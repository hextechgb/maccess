using System.Diagnostics;

namespace Deskport.Windows;

/// <summary>
/// Using the PC away from home goes through Tailscale: free, peer-to-peer and end-to-end encrypted, so Deskport
/// needs no server of its own. This finds it, installs it (winget) and opens it to sign in.
/// </summary>
internal static class AwayAccess
{
    private static readonly string[] Candidates =
    {
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Tailscale", "tailscale-ipn.exe"),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "Tailscale", "tailscale-ipn.exe"),
    };

    public static string? TailscaleApp => Candidates.FirstOrDefault(File.Exists);
    public static bool Installed => TailscaleApp is not null;
    public static string? Address => HostService.Addresses().FirstOrDefault(a => a.IsTailscale)?.Ip;

    public static void SetUp()
    {
        if (Address is { } ip)
        {
            MessageBox.Show($"Away-from-home access is on. This PC's Tailscale address is {ip}.\n\n" +
                            "On your iPhone, install Tailscale and sign in to the same account. Deskport finds this PC automatically.",
                "Deskport");
            return;
        }
        if (Installed)
        {
            MessageBox.Show("Tailscale is installed but not signed in. It will open now: sign in with the same account you use on your iPhone.",
                "Deskport");
            Process.Start(new ProcessStartInfo(TailscaleApp!) { UseShellExecute = true });
            return;
        }
        var answer = MessageBox.Show(
            "To use this PC away from home, Deskport uses Tailscale: free for personal use, with no ports to open.\n\n" +
            "Install Tailscale now? Windows will ask for permission. Afterwards, sign in, and do the same on your iPhone with the same account.",
            "Set up away-from-home access", MessageBoxButtons.OKCancel, MessageBoxIcon.Information);
        if (answer != DialogResult.OK) return;
        try
        {
            // A visible console, so the person sees progress and the UAC prompt makes sense.
            Process.Start(new ProcessStartInfo("winget",
                "install --id Tailscale.Tailscale --exact --source winget --accept-source-agreements --accept-package-agreements")
            { UseShellExecute = true });
        }
        catch (System.ComponentModel.Win32Exception)
        {
            // No winget (older Windows 10): the official download page instead.
            Process.Start(new ProcessStartInfo("https://tailscale.com/download/windows") { UseShellExecute = true });
        }
    }
}
