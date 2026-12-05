using System;
using System.IO;
using System.Runtime.Versioning;
using Microsoft.Win32;

namespace CtrlLookup;

[SupportedOSPlatform("windows")]
internal sealed class StartupRegistration
{
    private const string ValueName = "CtrlLookup";
    private readonly string _registryPath;
    private readonly string _command;

    public StartupRegistration(string executablePath, string? assemblyPath = null,
        string registryPath = @"Software\Microsoft\Windows\CurrentVersion\Run")
    {
        _registryPath = registryPath;
        _command = $"\"{Path.GetFullPath(executablePath)}\"";
        // Also support development launches through `dotnet CtrlLookup.dll`.
        if (Path.GetFileNameWithoutExtension(executablePath).Equals("dotnet", StringComparison.OrdinalIgnoreCase))
        {
            ArgumentException.ThrowIfNullOrWhiteSpace(assemblyPath);
            _command += $" \"{Path.GetFullPath(assemblyPath)}\"";
        }
    }

    public bool IsEnabled
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(_registryPath);
            return string.Equals(key?.GetValue(ValueName, null, RegistryValueOptions.DoNotExpandEnvironmentNames) as string,
                _command, StringComparison.OrdinalIgnoreCase);
        }
    }

    public void SetEnabled(bool enabled)
    {
        if (enabled)
        {
            using var key = Registry.CurrentUser.CreateSubKey(_registryPath);
            key.SetValue(ValueName, _command, RegistryValueKind.String);
        }
        else
        {
            using var key = Registry.CurrentUser.OpenSubKey(_registryPath, writable: true);
            key?.DeleteValue(ValueName, throwOnMissingValue: false);
        }
    }
}
