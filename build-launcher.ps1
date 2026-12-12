#requires -Version 5.1
<#
  Compile silent-launch.exe: a small GUI-subsystem launcher (no console window of its own)
  that starts privacy-screen.ps1 with CreateNoWindow, so no terminal window pops up
  even when Windows Terminal is the default terminal on Windows 11.

  Usage: powershell -NoProfile -ExecutionPolicy Bypass -File .\build-launcher.ps1
  Pass args to main program: silent-launch.exe -Mode black
  Args containing spaces/quotes are quoted correctly before being forwarded.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$code = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Windows.Forms;

public static class PrivacyScreenLauncher
{
    // 按 CommandLineToArgvW 的规则转义：以前直接 string.Join(" ")，
    // 带空格的参数（-Text "hello world"、含空格的图片路径）会被拆成多个参数。
    private static string QuoteArg(string arg)
    {
        if (string.IsNullOrEmpty(arg)) return "\"\"";
        bool needQuote = arg.IndexOf(' ') >= 0 || arg.IndexOf('\t') >= 0 || arg.IndexOf('"') >= 0;
        if (!needQuote) return arg;
        StringBuilder sb = new StringBuilder();
        sb.Append('"');
        int backslashes = 0;
        foreach (char c in arg)
        {
            if (c == '\\') { backslashes++; continue; }
            if (c == '"')
            {
                sb.Append('\\', backslashes * 2 + 1);
                sb.Append('"');
                backslashes = 0;
                continue;
            }
            if (backslashes > 0) { sb.Append('\\', backslashes); backslashes = 0; }
            sb.Append(c);
        }
        if (backslashes > 0) sb.Append('\\', backslashes * 2);
        sb.Append('"');
        return sb.ToString();
    }

    [STAThread]
    public static void Main(string[] args)
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(dir, "privacy-screen.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show("Cannot find privacy-screen.ps1. Place this launcher in the same directory.", "Privacy Screen",
                MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }

        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
            @"WindowsPowerShell\v1.0\powershell.exe");

        string extra = "";
        if (args != null && args.Length > 0) extra = " " + string.Join(" ", Array.ConvertAll(args, QuoteArg));

        ProcessStartInfo psi = new ProcessStartInfo();
        psi.FileName = ps;
        psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\" -HideConsole" + extra;
        psi.WorkingDirectory = dir;
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        Process.Start(psi);
    }
}
'@

$out = Join-Path $PSScriptRoot 'silent-launch.exe'
if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition $code -OutputAssembly $out -OutputType WindowsApplication -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing'

if (Test-Path -LiteralPath $out) {
    Write-Host "OK: Generated $out"
} else {
    Write-Host 'Failed: exe not generated'
    exit 1
}
