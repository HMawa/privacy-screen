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

        // 以前直接 string.Join(" ", args)：-Text "hello world" 会被拆成两个参数、
        // 带空格的图片路径会解析失败。这里按 Windows 命令行规则逐个加引号转义。
        StringBuilder extra = new StringBuilder();
        if (args != null)
        {
            foreach (string a in args)
            {
                extra.Append(' ');
                extra.Append(Quote(a));
            }
        }

        ProcessStartInfo psi = new ProcessStartInfo();
        psi.FileName = ps;
        psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\" -HideConsole" + extra.ToString();
        psi.WorkingDirectory = dir;
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        Process.Start(psi);
    }

    // Windows 命令行转义：含空格/制表符/引号（或空串）的参数整体加双引号；
    // 参数里原有的反斜杠按"后面跟引号/结尾"加倍，内部引号写成 \"。
    private static string Quote(string s)
    {
        if (s.Length > 0 && s.IndexOfAny(new char[] { ' ', '\t', '"', '\n', '\r' }) < 0) return s;
        StringBuilder sb = new StringBuilder("\"");
        int bs = 0;
        foreach (char c in s)
        {
            if (c == '\\') { sb.Append(c); bs++; }
            else if (c == '"') { sb.Append('\\', bs + 1); sb.Append('"'); bs = 0; }
            else { sb.Append(c); bs = 0; }
        }
        sb.Append('\\', bs);
        sb.Append('"');
        return sb.ToString();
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
