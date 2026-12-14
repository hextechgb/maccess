using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.Win32;
using Deskport.Core;

namespace Deskport.Windows;

/// <summary>Settings and paired devices in %APPDATA%\Deskport. The host key is encrypted with DPAPI (this Windows user only).</summary>
internal sealed class Config : IPairedDeviceStore
{
    public sealed class Data
    {
        public string HostId { get; set; } = Guid.NewGuid().ToString();
        public int DisplayIndex { get; set; }
        public string Quality { get; set; } = "balanced";
        public bool AllowInput { get; set; } = true;
        public bool KeepAwake { get; set; } = true;
        public bool TailscaleOnly { get; set; }
        public bool SyncClipboard { get; set; } = true;
        public bool Sharing { get; set; } = true;
        public int Port { get; set; } = Wire.DefaultPort;
        public List<PairedDevice> Devices { get; set; } = new();
    }

    public static string FolderPath => Folder;
    private static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Deskport");
    private static readonly string SettingsPath = Path.Combine(Folder, "settings.json");
    private static readonly string KeyPath = Path.Combine(Folder, "hostkey.bin");
    private static readonly JsonSerializerOptions JsonOptions = new() { WriteIndented = true };

    private readonly object _lock = new();
    public Data Values { get; }
    public ECDsa HostKey { get; }

    public event Action? DevicesChanged;

    public Config()
    {
        Directory.CreateDirectory(Folder);
        Values = Load();
        HostKey = LoadOrCreateKey();
        Save();
    }

    private static Data Load()
    {
        try
        {
            if (File.Exists(SettingsPath))
                return JsonSerializer.Deserialize<Data>(File.ReadAllText(SettingsPath)) ?? new Data();
        }
        catch (JsonException) { }
        return new Data();
    }

    private static ECDsa LoadOrCreateKey()
    {
        var key = P256.NewSigningKey();
        if (File.Exists(KeyPath))
        {
            try
            {
                var pkcs8 = ProtectedData.Unprotect(File.ReadAllBytes(KeyPath), null, DataProtectionScope.CurrentUser);
                key.ImportPkcs8PrivateKey(pkcs8, out _);
                return key;
            }
            catch (CryptographicException) { /* unreadable: make a new key; devices must re-pair */ }
        }
        File.WriteAllBytes(KeyPath, ProtectedData.Protect(key.ExportPkcs8PrivateKey(), null, DataProtectionScope.CurrentUser));
        return key;
    }

    /// <summary>New host key: every paired device has to pair again.</summary>
    public void ResetIdentity()
    {
        lock (_lock)
        {
            File.Delete(KeyPath);
            Values.Devices.Clear();
            Save();
        }
        DevicesChanged?.Invoke();
    }

    public void Save()
    {
        lock (_lock)
        {
            var tmp = SettingsPath + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(Values, JsonOptions));
            File.Move(tmp, SettingsPath, overwrite: true);
        }
    }

    // IPairedDeviceStore
    public IReadOnlyList<PairedDevice> All { get { lock (_lock) return Values.Devices.ToList(); } }
    public bool Contains(string id) { lock (_lock) return Values.Devices.Any(d => d.Id == id); }

    public void Add(PairedDevice device)
    {
        lock (_lock) { Values.Devices.RemoveAll(d => d.Id == device.Id); Values.Devices.Add(device); Save(); }
        DevicesChanged?.Invoke();
    }

    public void Remove(string id)
    {
        lock (_lock) { Values.Devices.RemoveAll(d => d.Id == id); Save(); }
        DevicesChanged?.Invoke();
    }

    // Start with Windows
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    public static bool StartsWithWindows
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey);
            return key?.GetValue("Deskport") is string;
        }
        set
        {
            using var key = Registry.CurrentUser.CreateSubKey(RunKey);
            if (value) key.SetValue("Deskport", $"\"{Environment.ProcessPath}\"");
            else key.DeleteValue("Deskport", throwOnMissingValue: false);
        }
    }
}
