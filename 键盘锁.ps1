# 只锁键盘、不动鼠标（2026-12-03）
# 原理：装一个 WH_KEYBOARD_LL 低级键盘钩子，把真人按键全部吞掉，鼠标事件完全不碰。
# 解锁：直接在键盘上打出密码（键被吞但钩子能看到），输对自动退出。
# 兜底：Ctrl+Alt+Del 不受任何钩子影响；也可 -MaxMinutes 设定自动解锁时长。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File "键盘锁.ps1"                  # 用 password.txt 里的密码
#   powershell -ExecutionPolicy Bypass -File "键盘锁.ps1" -MaxMinutes 30    # 最多锁 30 分钟
#   powershell -ExecutionPolicy Bypass -File "键盘锁.ps1" -Password abc123  # 指定密码
#   powershell -ExecutionPolicy Bypass -File "键盘锁.ps1" -TestSeconds 5    # 自检：吞 5 秒按键后自动放行

[CmdletBinding()]
param(
    [string]$Password = '',
    [int]$MaxMinutes = 0,
    [int]$TestSeconds = 0
)

$ErrorActionPreference = 'Stop'

$src = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class KeyboardLock
{
    private const int WH_KEYBOARD_LL = 13;
    private const int WM_KEYDOWN = 0x0100;
    private const int WM_SYSKEYDOWN = 0x0104;
    private const int WM_KEYUP = 0x0101;
    private const int WM_SYSKEYUP = 0x0105;
    private const uint LLKHF_INJECTED = 0x00000010;

    private delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    private struct KBDLLHOOKSTRUCT
    {
        public uint vkCode;
        public uint scanCode;
        public uint flags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int idHook, HookProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnhookWindowsHookEx(IntPtr hhk);

    [DllImport("user32.dll")]
    private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Auto)]
    private static extern IntPtr GetModuleHandle(string lpModuleName);

    [DllImport("user32.dll")]
    private static extern int GetMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax);

    [DllImport("user32.dll")]
    private static extern bool TranslateMessage(ref MSG lpMsg);

    [DllImport("user32.dll")]
    private static extern IntPtr DispatchMessage(ref MSG lpMsg);

    [DllImport("user32.dll")]
    private static extern void PostQuitMessage(int nExitCode);

    [DllImport("kernel32.dll")]
    private static extern uint GetTickCount();

    [StructLayout(LayoutKind.Sequential)]
    private struct MSG
    {
        public IntPtr hwnd;
        public uint message;
        public IntPtr wParam;
        public IntPtr lParam;
        public uint time;
        public int ptX;
        public int ptY;
    }

    private static HookProc _proc;          // 必须持有引用，否则被 GC 回收钩子就失效
    private static IntPtr _hook = IntPtr.Zero;
    private static string _pwd = "";
    private static string _buf = "";
    private static int _maxMs = 0;
    private static uint _startTick = 0;
    private static long _swallowed = 0;

    public static long Swallowed { get { return _swallowed; } }
    public static bool Installed { get { return _hook != IntPtr.Zero; } }

    public static bool Install(string password, int maxMs)
    {
        _pwd = password == null ? "" : password.Trim().ToLowerInvariant();
        _buf = "";
        _maxMs = maxMs;
        _startTick = GetTickCount();
        _proc = HookCallback;
        _hook = SetWindowsHookEx(WH_KEYBOARD_LL, _proc, GetModuleHandle(null), 0);
        return _hook != IntPtr.Zero;
    }

    public static void Run()
    {
        MSG msg;
        while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0)
        {
            TranslateMessage(ref msg);
            DispatchMessage(ref msg);
        }
    }

    public static void Uninstall()
    {
        if (_hook != IntPtr.Zero)
        {
            UnhookWindowsHookEx(_hook);
            _hook = IntPtr.Zero;
        }
    }

    private static char? VkToChar(uint vk)
    {
        if (vk >= 0x30 && vk <= 0x39) return (char)('0' + (vk - 0x30));   // 0-9
        if (vk >= 0x41 && vk <= 0x5A) return (char)('a' + (vk - 0x41));   // A-Z
        if (vk >= 0x60 && vk <= 0x69) return (char)('0' + (vk - 0x60));   // 小键盘 0-9
        return null;
    }

    private static IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            int msg = (int)wParam;
            if (msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN || msg == WM_KEYUP || msg == WM_SYSKEYUP)
            {
                KBDLLHOOKSTRUCT k = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
                bool injected = (k.flags & LLKHF_INJECTED) != 0;
                bool down = (msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN);

                // 超时保护：到点自动放行
                if (_maxMs > 0 && (int)(GetTickCount() - _startTick) >= _maxMs)
                {
                    PostQuitMessage(0);
                    return CallNextHookEx(_hook, nCode, wParam, lParam);
                }

                // 注入输入（自动化/远程工具）一律放行，免得把自己也拦住
                if (injected) return CallNextHookEx(_hook, nCode, wParam, lParam);

                if (down && _pwd.Length > 0)
                {
                    char? c = VkToChar(k.vkCode);
                    if (c.HasValue)
                    {
                        _buf += c.Value;
                        if (_buf.Length > _pwd.Length) _buf = _buf.Substring(_buf.Length - _pwd.Length);
                        if (_buf == _pwd)
                        {
                            _buf = "";
                            PostQuitMessage(0);   // 输对密码，退出消息循环，随后卸载钩子
                        }
                    }
                }

                _swallowed++;
                return (IntPtr)1;   // 吞掉，不往下传
            }
        }
        return CallNextHookEx(_hook, nCode, wParam, lParam);
    }
}
'@

Add-Type -TypeDefinition $src -Language CSharp | Out-Null

# 密码优先命令行，其次同目录 password.txt（和隐私屏共用一份），否则拒绝启动
if ([string]::IsNullOrWhiteSpace($Password)) {
    $pwdFile = Join-Path $PSScriptRoot 'password.txt'
    if (Test-Path -LiteralPath $pwdFile) { $Password = (Get-Content -LiteralPath $pwdFile -Raw) }
}
$Password = ([string]$Password) -replace '[^0-9A-Za-z]', ''
$Password = $Password.ToLowerInvariant()

if ($Password.Length -eq 0) {
    Write-Host '[键盘锁] 没有可用密码：请先在 password.txt 里写一个（只能数字和字母），或加 -Password。' -ForegroundColor Yellow
    Write-Host '[键盘锁] 已退出，键盘没有被锁。'
    exit 1
}

$maxMs = 0
if ($TestSeconds -gt 0) { $maxMs = $TestSeconds * 1000 }
elseif ($MaxMinutes -gt 0) { $maxMs = $MaxMinutes * 60000 }

if (-not [KeyboardLock]::Install($Password, $maxMs)) {
    Write-Host '[键盘锁] 键盘钩子安装失败，已退出（键盘没有被锁）。' -ForegroundColor Red
    exit 2
}

if ($maxMs -gt 0) {
    Write-Host "[键盘锁] 已生效：键盘被吞，鼠标正常。$([math]::Round($maxMs/1000)) 秒后自动放行。" -ForegroundColor Green
} else {
    Write-Host '[键盘锁] 已生效：键盘被吞，鼠标正常。打出密码即可解锁。' -ForegroundColor Green
}
Write-Host '[键盘锁] 紧急退出：Ctrl+Alt+Del -> 任务管理器 -> 结束 Windows PowerShell。'

try {
    [KeyboardLock]::Run()
}
finally {
    [KeyboardLock]::Uninstall()
    Write-Host '[键盘锁] 已解锁，键盘恢复正常。'
}
