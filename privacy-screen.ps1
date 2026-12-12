#requires -Version 5.1
<#
=============================================================================
 隐私屏 (Privacy Screen)
 ----------------------------------------------------------------------------
 场景：人离开宿舍，项目/AI 继续在电脑上跑。锁屏会中断 AI 的截图调试，
      不锁屏屏幕内容会被看到。
 方案：全屏置顶遮罩 + SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)。
      - 物理屏幕上：别人看到的是"系统维护中"遮罩（看不到你的桌面）；
      - 软件截图里：Windows 会把遮罩从所有截图/录屏中剔除，
        AI 截图看到的是遮罩背后的真实桌面，调试不受影响；
      - 鼠标点击穿透遮罩（AI 的键鼠自动化不受影响）。
      - 设置 -Password 后，遮罩显示时直接键入密码即可静默解锁：
        全程无任何提示，且会吞掉真人按键（密码不会打进你的项目）；
        AI 的注入式键盘输入则被放行，调试不受影响。
       - 默认屏蔽真人鼠标/触控板（-BlockMouse），AI 注入的鼠标输入放行。
       - 默认开启防烧屏（-AntiBurn）：文字/画面每 20 秒轻微漂移 + 背景亮度微变。
       - -HideConsole 可隐藏控制台窗口（配合 启动-静默.cmd 可完全无窗口运行）。

 用法示例：
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -HideConsole
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -BlockMouse:$false
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -AntiBurn:$false
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Password 1234
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Password ''
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Mode lockstyle
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Mode image -ImagePath C:\wall.jpg
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Text '正在跑实验|请勿动电脑|回来找我'
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -ScreenOff -DimBrightness
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -SelfTest
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -CompileOnly

 退出：托盘图标右键"退出"；紧急时 Ctrl+Alt+Del -> 任务管理器结束 powershell。
 建议先用 selfcheck.ps1 实测你机器上 AI 用的截图路径是否豁免成功。
 需要 Windows 10 2004 (build 19041) 及以上。
=============================================================================
#>

[CmdletBinding()]
param(
    [ValidateSet('maintenance', 'black', 'image', 'lockstyle')]
    [string]$Mode = 'maintenance',

    [string]$ImagePath = '',

    [string]$Text = '',

    [string]$Password = '1234',

    [string]$Hotkey = 'Ctrl+Shift+Alt+F12',

    [switch]$ScreenOff,
    [switch]$DimBrightness,
    [switch]$EatClicks,
    # 只屏蔽键盘、放行鼠标：等价于 -BlockMouse:$false -BlockTouchpad:$false -EatClicks:$false
    # 前提是必须设了密码，否则键盘根本不会被吞（见 InputBlocker.KbProc 的防呆兜底）
    [switch]$KeyboardOnly,
    [switch]$StartHidden,
    [switch]$SelfTest,
    [switch]$CompileOnly,
    [switch]$HideConsole,
    [switch]$FixTouchpad,
    [switch]$ScanRemote,
    [switch]$Replace,
    [switch]$SetupTouchpadDevice,
    [switch]$RemoveTouchpadDevice,
    [ValidateSet('auto', 'registry', 'device', 'off')]
    [string]$TouchpadMode = 'auto',
    [string]$TouchpadInstanceId = '',
    [bool]$BlockMouse = $true,
    [bool]$BlockTouchpad = $true,
    [bool]$AntiBurn = $true,
    [bool]$RemoteDetect = $true,
    [bool]$RemoteHideOverlay = $true,
    [int]$RemoteEndDelaySec = 15,
    [string]$RemoteProcesses = 'AweSun,awesun_guard,SunloginClient,SunloginRemote',
    [string]$RemoteSessionClasses = 'OrayPrivacy',
    [int]$DemoMs = 0
)

$ErrorActionPreference = 'Stop'

$src = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

public static class Native
{
    public const uint WDA_NONE = 0;
    public const uint WDA_MONITOR = 1;
    public const uint WDA_EXCLUDEFROMCAPTURE = 0x11;

    public const int WM_HOTKEY = 0x0312;
    public const int WM_SYSCOMMAND = 0x0112;
    public const int SC_MONITORPOWER = 0xF170;

    public const int WS_EX_TOPMOST = 0x00000008;
    public const int WS_EX_TRANSPARENT = 0x00000020;
    public const int WS_EX_TOOLWINDOW = 0x00000080;
    public const int WS_EX_NOACTIVATE = 0x08000000;

    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();

    [DllImport("user32.dll")]
    public static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint dwAffinity);

    [DllImport("user32.dll")]
    public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll")]
    public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    [DllImport("user32.dll")]
    public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll")]
    public static extern IntPtr SetWindowsHookEx(int idHook, LowLevelMouseProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll")]
    public static extern bool UnhookWindowsHookEx(IntPtr hhk);

    [DllImport("user32.dll")]
    public static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

    public delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

    public delegate IntPtr LowLevelMouseProc(int nCode, IntPtr wParam, IntPtr lParam);

    public const int WH_KEYBOARD_LL = 13;
    public const int WH_MOUSE_LL = 14;
    public const int WM_KEYDOWN = 0x0100;
    public const int WM_KEYUP = 0x0101;
    public const int WM_SYSKEYDOWN = 0x0104;
    public const int WM_SYSKEYUP = 0x0105;
    public const uint LLKHF_INJECTED = 0x10;
    public const uint LLMHF_INJECTED = 0x01;

    [StructLayout(LayoutKind.Sequential)]
    public struct KBDLLHOOKSTRUCT
    {
        public uint vkCode;
        public uint scanCode;
        public uint flags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MSLLHOOKSTRUCT
    {
        public int ptX;
        public int ptY;
        public uint mouseData;
        public uint flags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [DllImport("kernel32.dll")]
    public static extern IntPtr GetConsoleWindow();

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    public static extern bool DestroyIcon(IntPtr hIcon);

    public const int SPI_GETDESKWALLPAPER = 0x0073;

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool SystemParametersInfo(int uiAction, int uiParam, StringBuilder pvParam, int fWinIni);

    public const int WM_SETTINGCHANGE = 0x001A;
    public const uint SMTO_ABORTIFHUNG = 0x0002;

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr SendMessageTimeout(IntPtr hWnd, int msg, IntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);

    // 广播给所有顶层窗口时用这个（带超时，避免某个窗口卡住把调用线程一起拖死）
    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW")]
    public static extern IntPtr SendMessageTimeoutPtr(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);

    // 显示器电源优先发给桌面 shell（通常几毫秒返回），广播只做兜底
    [DllImport("user32.dll")]
    public static extern IntPtr GetShellWindow();

    // 远程会话检测用
    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumWindowsProc proc, IntPtr data);

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr data);

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetClassName(IntPtr hWnd, StringBuilder text, int max);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int max);

    public const int AF_INET = 2;
    public const int TCP_TABLE_OWNER_PID_ALL = 5;

    [DllImport("iphlpapi.dll", SetLastError = true)]
    public static extern uint GetExtendedTcpTable(IntPtr pTcpTable, ref int pdwSize, bool bOrder, int ulAf, int tableClass, uint reserved);

    [StructLayout(LayoutKind.Sequential)]
    public struct MIB_TCPROW_OWNER_PID
    {
        public uint state;
        public uint localAddr;
        public uint localPort;
        public uint remoteAddr;
        public uint remotePort;
        public uint owningPid;
    }

    // 查询设备节点真实状态（用来确认"触控板到底禁用成功没有"）
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    public static extern int CM_Locate_DevNodeW(out uint pdnDevInst, string pDeviceID, uint ulFlags);

    [DllImport("cfgmgr32.dll")]
    public static extern int CM_Get_DevNode_Status(out uint pulStatus, out uint pulProblemNumber, uint dnDevInst, uint ulFlags);

    [DllImport("user32.dll")]
    public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc proc, IntPtr data);

    public delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdc, ref NativeRect rect, IntPtr data);

    [StructLayout(LayoutKind.Sequential)]
    public struct NativeRect
    {
        public int left;
        public int top;
        public int right;
        public int bottom;
    }

    [DllImport("dxva2.dll", EntryPoint = "GetNumberOfPhysicalMonitorsFromHMONITOR")]
    public static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, ref uint count);

    [DllImport("dxva2.dll", EntryPoint = "GetPhysicalMonitorsFromHMONITOR")]
    public static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, uint dwPhysicalMonitorArraySize, [Out] PhysicalMonitor[] pPhysicalMonitorArray);

    [DllImport("dxva2.dll", EntryPoint = "SetMonitorBrightness")]
    public static extern bool SetMonitorBrightness(IntPtr hMonitor, uint dwNewBrightness);

    [DllImport("dxva2.dll", EntryPoint = "GetMonitorBrightness")]
    public static extern bool GetMonitorBrightness(IntPtr hMonitor, ref uint pdwMinimumBrightness, ref uint pdwCurrentBrightness, ref uint pdwMaximumBrightness);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Auto)]
    public struct PhysicalMonitor
    {
        public IntPtr hPhysicalMonitor;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string szPhysicalMonitorDescription;
    }
}

public class OverlayForm : Form
{
    private string _mode;
    private bool _eatClicks;
    private string _customText;
    private bool _antiBurn;
    private Image _image;
    private System.Windows.Forms.Timer _timer;
    private System.Windows.Forms.Timer _driftTimer;
    private Font _font;
    private int _progress;
    private int _driftIndex;
    private Point _textOffset = Point.Empty;
    private string _lastText = "";
    private Rectangle _lastTextRect = Rectangle.Empty;

    private static readonly Color TextColor = Color.FromArgb(232, 236, 240);
    private const TextFormatFlags TextLayoutFlags =
        TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter |
        TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix;

    private static readonly int[,] DriftOffsets = new int[,] {
        {0,0}, {3,2}, {-2,4}, {4,-3}, {-4,-2}, {2,-4}, {-3,3}, {5,0}, {0,5}, {-5,0}, {0,-5}, {1,1}
    };

    private static readonly Color[] BgShades = new Color[] {
        Color.FromArgb(9, 12, 16), Color.FromArgb(11, 14, 19), Color.FromArgb(8, 11, 14),
        Color.FromArgb(12, 16, 21), Color.FromArgb(10, 13, 17)
    };

    public OverlayForm(Rectangle bounds, string mode, string imagePath, bool eatClicks, string customText, bool antiBurn)
    {
        _mode = mode;
        _eatClicks = eatClicks;
        _customText = NormalizeText(customText);
        // 防烧屏只在有文字/壁纸的模式下有意义：纯黑屏（OLED 黑像素本身不发光）和图片模式
        // 位移只会破坏画面，统一在这里忽略（引擎侧 NormalizeConflicts 也会联动关掉并记日志）
        _antiBurn = antiBurn && (mode == "maintenance" || mode == "lockstyle");
        Bounds = bounds;
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        TopMost = true;
        BackColor = (mode == "black") ? Color.Black : BgShades[0];
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint, true);
        DoubleBuffered = true;
        ResizeRedraw = true;

        // 图片只属于 image 模式；lockstyle 用当前壁纸做背景；black/maintenance 一律不加载图片。
        // （以前无论什么模式都会加载 ImagePath，导致"选了纯黑屏却显示图片/自定义文字"的串台）
        string imgPath = "";
        if (mode == "image") imgPath = imagePath;
        else if (mode == "lockstyle") imgPath = GetCurrentWallpaper();
        try
        {
            if (!string.IsNullOrEmpty(imgPath) && File.Exists(imgPath)) _image = Image.FromFile(imgPath);
        }
        catch { }

        // 不再使用子控件（Panel + 全屏透明 Label）：透明 Label 每次改字都要父面板重画整张拉伸壁纸，
        // 而 Panel 默认没有双缓冲 → 每秒文字跳动就整屏一闪。改为 OverlayForm 自己双缓冲绘制全部内容。
        _font = CreateFont(mode == "lockstyle" ? 34f : 26f, mode == "lockstyle");

        if (mode == "lockstyle")
        {
            _timer = new System.Windows.Forms.Timer();
            _timer.Interval = 1000;     // 每秒检查一次，但只有 HH:mm 变化（每分钟一次）才重绘
            _timer.Tick += delegate { TickUpdate(); };
            _timer.Start();
        }
        else if (mode == "maintenance")
        {
            _progress = 7;
            _timer = new System.Windows.Forms.Timer();
            _timer.Interval = 900;
            _timer.Tick += delegate { TickUpdate(); };
            _timer.Start();
        }

        if (_antiBurn)
        {
            _driftTimer = new System.Windows.Forms.Timer();
            _driftTimer.Interval = 20000;
            _driftTimer.Tick += delegate { Drift(); };
            _driftTimer.Start();
        }
    }

    // 防烧屏：文字/画面每隔一段时间轻微位移，背景亮度微变
    private void Drift()
    {
        _driftIndex = (_driftIndex + 1) % (DriftOffsets.Length / 2);
        int dx = DriftOffsets[_driftIndex, 0];
        int dy = DriftOffsets[_driftIndex, 1];
        _textOffset = new Point(dx * 2, dy * 2);
        BackColor = BgShades[_driftIndex % BgShades.Length];
        _lastTextRect = Rectangle.Empty;
        Invalidate();
    }

    private static string GetCurrentWallpaper()
    {
        try
        {
            StringBuilder sb = new StringBuilder(1024);
            if (Native.SystemParametersInfo(Native.SPI_GETDESKWALLPAPER, sb.Capacity, sb, 0))
            {
                string p = sb.ToString();
                if (!string.IsNullOrEmpty(p) && File.Exists(p)) return p;
            }
        }
        catch { }
        return "";
    }

    private static string NormalizeText(string s)
    {
        if (string.IsNullOrEmpty(s)) return s;
        return s.Replace("\\r\\n", "\r\n").Replace("\\n", "\r\n").Replace("|", "\r\n");
    }

    private static Font CreateFont(float size, bool bold)
    {
        try { return new Font("Microsoft YaHei UI", size, bold ? FontStyle.Bold : FontStyle.Regular); }
        catch { return new Font(FontFamily.GenericSansSerif, size); }
    }

    // 当前要显示的文字（锁屏时钟只到分钟，和真实锁屏一致，避免每秒重绘）
    private string BuildText()
    {
        if (_mode == "lockstyle")
        {
            DateTime n = DateTime.Now;
            string s = n.ToString("HH:mm") + "\r\n" + n.ToString("yyyy年M月d日 dddd") + "\r\n\r\n";
            s += string.IsNullOrEmpty(_customText) ? "已锁定 · 请勿操作" : _customText;
            return s;
        }
        if (_mode == "black" || _mode == "image") return "";   // 纯黑屏/图片模式不叠任何文字
        if (!string.IsNullOrEmpty(_customText)) return _customText;
        return "系统维护中 · 请勿操作\r\n\r\n后台任务正在运行\r\n请勿触碰键盘与鼠标\r\n\r\n维护进度 " + _progress + "%";
    }

    private void TickUpdate()
    {
        if (_mode == "lockstyle")
        {
            // 文字没变（同一分钟内的秒跳）就什么都不做 —— 不重绘，自然不会闪
            if (BuildText() == _lastText) return;
        }
        else
        {
            _progress += 3;
            if (_progress > 98) _progress = 8;
        }
        InvalidateText();
    }

    // 只让文字所在的横条区域失效重绘（不整屏重画壁纸）
    private void InvalidateText()
    {
        string t = BuildText();
        _lastText = t;
        Rectangle r = ComputeTextRect(t);
        Rectangle inv = r;
        if (!_lastTextRect.IsEmpty) inv = Rectangle.Union(inv, _lastTextRect);
        _lastTextRect = r;
        inv.Inflate(16, 16);
        inv.Intersect(ClientRectangle);
        if (inv.Width <= 0 || inv.Height <= 0) Invalidate();
        else Invalidate(inv);
    }

    private Rectangle ComputeTextRect(string text)
    {
        Size sz = TextRenderer.MeasureText(text, _font, new Size(ClientSize.Width, ClientSize.Height), TextLayoutFlags);
        int y = (ClientSize.Height - sz.Height) / 2 + _textOffset.Y;
        return new Rectangle(_textOffset.X, y, ClientSize.Width, sz.Height);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        Rectangle client = ClientRectangle;

        if (_image != null)
        {
            g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBilinear;
            g.PixelOffsetMode = System.Drawing.Drawing2D.PixelOffsetMode.HighQuality;
            g.DrawImage(_image, new Rectangle(_textOffset.X, _textOffset.Y, client.Width, client.Height));
        }
        else
        {
            using (SolidBrush b = new SolidBrush(BackColor)) g.FillRectangle(b, client);
        }

        string text = BuildText();
        if (!string.IsNullOrEmpty(text))
        {
            Rectangle r = client;
            r.Offset(_textOffset);
            TextRenderer.DrawText(g, text, _font, r, TextColor, TextLayoutFlags);
        }
    }

    protected override CreateParams CreateParams
    {
        get
        {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= Native.WS_EX_TOPMOST | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE;
            if (!_eatClicks) cp.ExStyle |= Native.WS_EX_TRANSPARENT;
            return cp;
        }
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        bool ok = Native.SetWindowDisplayAffinity(Handle, Native.WDA_EXCLUDEFROMCAPTURE);
        if (!ok)
        {
            Native.SetWindowDisplayAffinity(Handle, Native.WDA_MONITOR);
        }
    }

    // 每次 Hide() 都会 Dispose 遮罩窗口：这里必须停掉计时器、释放壁纸和字体，
    // 否则每切换一次模式就漏掉一张整屏壁纸（4K 约 30MB）+ 两个还在跑的计时器。
    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            try { if (_timer != null) { _timer.Stop(); _timer.Dispose(); _timer = null; } } catch { }
            try { if (_driftTimer != null) { _driftTimer.Stop(); _driftTimer.Dispose(); _driftTimer = null; } } catch { }
            try { if (_image != null) { _image.Dispose(); _image = null; } } catch { }
            try { if (_font != null) { _font.Dispose(); _font = null; } } catch { }
        }
        base.Dispose(disposing);
    }
}

public class InputBlocker : IDisposable
{
    private IntPtr _kbHook = IntPtr.Zero;
    private IntPtr _mouseHook = IntPtr.Zero;
    private Native.LowLevelKeyboardProc _kbProc;
    private Native.LowLevelMouseProc _mouseProc;
    private string _password;
    private string _buffer = "";
    private Action _onUnlock;
    private Action _onRemoteToggle;
    private bool _ctrl = false, _shift = false, _alt = false;

    public bool KeyboardInstalled { get { return _kbHook != IntPtr.Zero; } }
    public bool MouseInstalled { get { return _mouseHook != IntPtr.Zero; } }

    // true = 放行模式（远程控制期间）：不吞输入，但密码检测仍然工作
    public bool PassThrough = false;

    // 远程模式热键：默认 Ctrl+Shift+Alt+R，在钩子内部处理，所以被屏蔽时也有效
    public uint RemoteHotkeyVk = 0x52; // R

    public InputBlocker(string password, bool blockMouse, Action onUnlock, Action onRemoteToggle)
    {
        _password = SanitizePassword(password);
        _onUnlock = onUnlock;
        _onRemoteToggle = onRemoteToggle;
        _kbProc = KbProc;
        _kbHook = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, _kbProc, IntPtr.Zero, 0);
        if (blockMouse && _kbHook != IntPtr.Zero)
        {
            _mouseProc = MouseProc;
            _mouseHook = Native.SetWindowsHookEx(Native.WH_MOUSE_LL, _mouseProc, IntPtr.Zero, 0);
        }
    }

    private IntPtr KbProc(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            int msg = (int)wParam;
            if (msg == Native.WM_KEYDOWN || msg == Native.WM_SYSKEYDOWN ||
                msg == Native.WM_KEYUP || msg == Native.WM_SYSKEYUP)
            {
                Native.KBDLLHOOKSTRUCT k = (Native.KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(Native.KBDLLHOOKSTRUCT));
                bool injected = (k.flags & Native.LLKHF_INJECTED) != 0;
                bool down = (msg == Native.WM_KEYDOWN || msg == Native.WM_SYSKEYDOWN);

                if (down)
                {
                    TrackModifiers(k.vkCode, true);
                    // 远程模式热键（真人和远程输入都算，注入输入不算）
                    if (!injected && k.vkCode == RemoteHotkeyVk && _ctrl && _shift && _alt)
                    {
                        if (_onRemoteToggle != null) _onRemoteToggle();
                        return (IntPtr)1;
                    }
                    // 密码缓冲：屏蔽状态只计真人按键；放行状态（远程控制中）计入所有按键，便于远程打字解锁
                    if (!injected || PassThrough)
                    {
                        char? c = KeyToChar(k.vkCode);
                        if (c.HasValue)
                        {
                            _buffer += c.Value;
                            int n = _password.Length;
                            if (n > 0 && _buffer.Length > n) _buffer = _buffer.Substring(_buffer.Length - n);
                            if (_buffer == _password && n > 0)
                            {
                                _buffer = "";
                                if (_onUnlock != null) _onUnlock();
                            }
                        }
                    }
                }
                else
                {
                    TrackModifiers(k.vkCode, false);
                }

                // Num Lock 放行（不屏蔽数字键盘锁开关）
                if (!injected && !PassThrough && k.vkCode == 0x90)
                    return Native.CallNextHookEx(_kbHook, nCode, wParam, lParam);
                // 只在"确实设了密码"时才吞键盘：没密码还吞，就再也没有任何解锁途径（防呆兜底）
                if (!injected && !PassThrough && _password.Length > 0) return (IntPtr)1; // 屏蔽真人按键，全程无反馈
            }
        }
        return Native.CallNextHookEx(_kbHook, nCode, wParam, lParam);
    }

    private void TrackModifiers(uint vk, bool down)
    {
        if (vk == 0x11 || vk == 0xA2 || vk == 0xA3) _ctrl = down;
        else if (vk == 0x10 || vk == 0xA0 || vk == 0xA1) _shift = down;
        else if (vk == 0x12 || vk == 0xA4 || vk == 0xA5) _alt = down;
    }

    private IntPtr MouseProc(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            Native.MSLLHOOKSTRUCT m = (Native.MSLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(Native.MSLLHOOKSTRUCT));
            if ((m.flags & Native.LLMHF_INJECTED) == 0 && !PassThrough)
            {
                return (IntPtr)1; // 吞掉真人鼠标/触控板（移动、点击、滚轮）
            }
        }
        return Native.CallNextHookEx(_mouseHook, nCode, wParam, lParam);
    }

    private static char? KeyToChar(uint vk)
    {
        if (vk >= 0x30 && vk <= 0x39) return (char)('0' + (vk - 0x30));
        if (vk >= 0x41 && vk <= 0x5A) return (char)('a' + (vk - 0x41));
        if (vk >= 0x60 && vk <= 0x69) return (char)('0' + (vk - 0x60));
        return null;
    }

    /// <summary>
    /// 密码只保留真正能键入的字符（数字/英文字母，统一小写）：遮罩期间键盘被吞、没有输入法，
    /// 带符号或大写的密码永远无法匹配，会把人锁在外面。
    /// </summary>
    public static string SanitizePassword(string s)
    {
        if (string.IsNullOrEmpty(s)) return "";
        StringBuilder sb = new StringBuilder(s.Length);
        foreach (char c in s.ToLowerInvariant())
        {
            if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z')) sb.Append(c);
        }
        return sb.ToString();
    }

    public void UpdatePassword(string newPassword)
    {
        _password = SanitizePassword(newPassword);
        _buffer = "";
    }

    public void Dispose()
    {
        if (_mouseHook != IntPtr.Zero)
        {
            Native.UnhookWindowsHookEx(_mouseHook);
            _mouseHook = IntPtr.Zero;
        }
        if (_kbHook != IntPtr.Zero)
        {
            Native.UnhookWindowsHookEx(_kbHook);
            _kbHook = IntPtr.Zero;
        }
    }
}

// 精密触控板总开关（HKCU，无需管理员）。
// 三指/四指手势由系统手势引擎处理，不经过键鼠钩子，只能靠这个开关关闭整个触控板。
public static class Touchpad
{
    private const string StatusPath = @"Software\Microsoft\Windows\CurrentVersion\PrecisionTouchPad\Status";
    private const string RootPath = @"Software\Microsoft\Windows\CurrentVersion\PrecisionTouchPad";

    private static bool _saved = false;
    private static int _savedValue = 1;

    private static readonly string[] GestureValues = new string[] {
        "ThreeFingerSlideEnabled", "ThreeFingerTapEnabled",
        "FourFingerSlideEnabled", "FourFingerTapEnabled"
    };

    private static Dictionary<string, object> _savedGestures = new Dictionary<string, object>();

    public static bool Available
    {
        get
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(StatusPath, false)) return k != null;
            }
            catch { return false; }
        }
    }

    // 关闭整个精密触控板；同时把三指/四指手势开关写 0（双保险，防总开关不是实时生效）
    public static bool Disable()
    {
        bool ok = false;
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(StatusPath, true))
            {
                if (k != null)
                {
                    object v = k.GetValue("Enabled");
                    if (v != null) { _savedValue = Convert.ToInt32(v); _saved = true; }
                    k.SetValue("Enabled", 0, RegistryValueKind.DWord);
                    ok = true;
                }
            }
        }
        catch { }

        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RootPath, true))
            {
                if (k != null)
                {
                    _savedGestures.Clear();
                    foreach (string name in GestureValues)
                    {
                        object old = k.GetValue(name);
                        if (old != null) _savedGestures[name] = old;
                        k.SetValue(name, 0, RegistryValueKind.DWord);
                    }
                    ok = true;
                }
            }
        }
        catch { }

        if (ok) Broadcast();
        return ok;
    }

    public static void Restore()
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(StatusPath, true))
            {
                if (k != null) k.SetValue("Enabled", _saved ? _savedValue : 1, RegistryValueKind.DWord);
            }
            _saved = false;
        }
        catch { }

        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RootPath, true))
            {
                if (k != null)
                {
                    foreach (string name in GestureValues)
                    {
                        if (_savedGestures.ContainsKey(name)) k.SetValue(name, _savedGestures[name]);
                        else k.DeleteValue(name, false);
                    }
                }
            }
            _savedGestures.Clear();
        }
        catch { }

        Broadcast();
    }

    private static void Broadcast()
    {
        try
        {
            IntPtr result;
            Native.SendMessageTimeout((IntPtr)0xFFFF, Native.WM_SETTINGCHANGE, IntPtr.Zero, RootPath, Native.SMTO_ABORTIFHUNG, 1000, out result);
        }
        catch { }
    }

    // ---------- 设备级禁用（注册表开关对手势无效时的正解）----------
    // 一次性用管理员权限建好两个计划任务（禁用/启用触控板），运行时用 schtasks /run 触发，无需再提权。

    public static string DeviceIdFile = "";
    public static string DeviceId = "";
    public static bool UseDeviceMode = false;

    public static bool DeviceModeConfigured()
    {
        try
        {
            return !string.IsNullOrEmpty(DeviceIdFile) && File.Exists(DeviceIdFile);
        }
        catch { return false; }
    }

    // 真实查询设备节点状态：usable=true 表示设备正常工作
    public static bool DeviceUsable(out string detail)
    {
        detail = "";
        uint devInst;
        int hr = Native.CM_Locate_DevNodeW(out devInst, DeviceId, 0);
        if (hr != 0) { detail = "找不到设备节点 hr=" + hr; return false; }
        uint status, problem;
        hr = Native.CM_Get_DevNode_Status(out status, out problem, devInst, 0);
        if (hr != 0) { detail = "查询状态失败 hr=" + hr; return false; }
        bool hasProblem = (status & 0x00000400) != 0; // DN_HAS_PROBLEM
        detail = "status=0x" + status.ToString("X") + " problem=" + problem;
        return !hasProblem;
    }

    // 触发任务并等待设备状态真正变化（schtasks 返回成功不代表 pnputil 生效）
    private static bool DeviceAct(string task, bool wantUsable)
    {
        RunTask(task);
        for (int i = 0; i < 20; i++)
        {
            string detail;
            bool usable = DeviceUsable(out detail);
            if (usable == wantUsable) return true;
            Thread.Sleep(400);
        }
        return false;
    }

    public static bool DeviceDisable() { return DeviceAct("PrivacyScreen-TouchpadOff", false); }
    public static bool DeviceEnable() { return DeviceAct("PrivacyScreen-TouchpadOn", true); }

    /// <summary>退出时用：只触发启用任务、不等待校验，避免拖慢进程退出。</summary>
    public static bool DeviceEnableFast() { return RunTask("PrivacyScreen-TouchpadOn"); }

    private static bool RunTask(string name)
    {
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "schtasks.exe");
            psi.Arguments = "/run /tn \"" + name + "\"";
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            Process p = Process.Start(psi);
            p.WaitForExit(8000);
            return p.ExitCode == 0;
        }
        catch { return false; }
    }
}

// 远程控制会话检测（向日葵 / AweSun / SunloginClient 等）
// 判据（很重要）：只有"被控标志窗口"出现才算正在被远控。
//   - 本机自己打开向日葵主窗口（FlutterMultiWindow 等）**不算**被控，否则会误判→遮罩被自动收起/反复切换
//   - 实测真正被远控时出现的标志窗口 class 是 OrayPrivacyWnd
public static class RemoteSession
{
    public static string ProcessList = "AweSun,awesun_guard,SunloginClient,SunloginRemote";

    // 被控标志窗口类名（子串匹配，小写比较）；用 -RemoteSessionClasses 可改
    public static string SessionWindowClasses = "orayprivacy";

    // 远程工具自己的界面窗口：出现这些说明是本机在用向日葵，不是被控
    private const string IgnoreWindowClasses = "fluttermultiwindow;flutter_runner_win32_window;mbtooltip;miniblinktimerwindowclass;default ime;msctfime ui;gdi+ hook window class";

    private static bool MatchesAny(string s, string list, bool ignoreCase)
    {
        if (string.IsNullOrEmpty(s) || string.IsNullOrEmpty(list)) return false;
        string low = s.ToLowerInvariant();
        foreach (string part in list.Split(';'))
        {
            string t = part.Trim().ToLowerInvariant();
            if (t.Length > 0 && low.Contains(t)) return true;
        }
        return false;
    }

    // 最后一个被忽略的可见窗口（用于日志，避免刷屏）
    public static string LastIgnored = "";

    private static string[] Names()
    {
        List<string> list = new List<string>();
        foreach (string s in ProcessList.Split(','))
        {
            string t = s.Trim();
            if (t.Length > 0) list.Add(t);
        }
        return list.ToArray();
    }

    public static List<int> ToolPids()
    {
        List<int> pids = new List<int>();
        foreach (string name in Names())
        {
            try
            {
                Process[] arr = Process.GetProcessesByName(name);
                foreach (Process p in arr)
                {
                    try { pids.Add(p.Id); } catch { }
                    try { p.Dispose(); } catch { }
                }
            }
            catch { }
        }
        return pids;
    }

    private static List<string> WindowList(List<int> pids, bool onlyVisible)
    {
        List<string> res = new List<string>();
        if (pids.Count == 0) return res;
        Native.EnumWindows(delegate(IntPtr h, IntPtr data)
        {
            uint pid;
            Native.GetWindowThreadProcessId(h, out pid);
            if (!pids.Contains((int)pid)) return true;
            bool vis = Native.IsWindowVisible(h);
            if (onlyVisible && !vis) return true;
            StringBuilder cls = new StringBuilder(256);
            Native.GetClassName(h, cls, 256);
            StringBuilder title = new StringBuilder(256);
            Native.GetWindowText(h, title, 256);
            res.Add("pid=" + pid + " visible=" + vis + " class='" + cls.ToString() + "' title='" + title.ToString() + "'");
            return true;
        }, IntPtr.Zero);
        return res;
    }

    public static List<string> EstablishedRemote(List<int> pids, out int count)
    {
        count = 0;
        List<string> res = new List<string>();
        if (pids.Count == 0) return res;
        try
        {
            int size = 0;
            Native.GetExtendedTcpTable(IntPtr.Zero, ref size, false, Native.AF_INET, Native.TCP_TABLE_OWNER_PID_ALL, 0);
            if (size <= 0) return res;
            IntPtr buf = Marshal.AllocHGlobal(size);
            try
            {
                if (Native.GetExtendedTcpTable(buf, ref size, false, Native.AF_INET, Native.TCP_TABLE_OWNER_PID_ALL, 0) != 0) return res;
                int rows = Marshal.ReadInt32(buf);
                int rowSize = Marshal.SizeOf(typeof(Native.MIB_TCPROW_OWNER_PID));
                long baseAddr = buf.ToInt64() + 4;
                for (int i = 0; i < rows; i++)
                {
                    Native.MIB_TCPROW_OWNER_PID row = (Native.MIB_TCPROW_OWNER_PID)Marshal.PtrToStructure(
                        new IntPtr(baseAddr + i * rowSize), typeof(Native.MIB_TCPROW_OWNER_PID));
                    if (row.state != 5) continue; // ESTABLISHED
                    if (!pids.Contains((int)row.owningPid)) continue;
                    uint ra = row.remoteAddr;
                    int b1 = (int)(ra & 0xFF), b2 = (int)((ra >> 8) & 0xFF), b3 = (int)((ra >> 16) & 0xFF), b4 = (int)((ra >> 24) & 0xFF);
                    if (b1 == 127) continue; // 回环不算
                    int port = (int)(((row.remotePort & 0xFF) << 8) | ((row.remotePort >> 8) & 0xFF));
                    count++;
                    res.Add("pid=" + row.owningPid + " -> " + b1 + "." + b2 + "." + b3 + "." + b4 + ":" + port);
                }
            }
            finally { Marshal.FreeHGlobal(buf); }
        }
        catch { }
        return res;
    }

    public static bool IsActive(out string why)
    {
        why = "";
        List<int> pids = ToolPids();
        if (pids.Count == 0) { why = "远程控制工具未运行"; return false; }

        List<string[]> vis = VisibleWindowInfo(pids);
        if (vis.Count > 0)
        {
            foreach (string[] w in vis)
            {
                string cls = w[1];
                if (MatchesAny(cls, IgnoreWindowClasses, true)) continue;      // 工具自己的界面窗口
                if (MatchesAny(cls, SessionWindowClasses, true))               // 被控标志窗口
                {
                    why = "被控标志窗口 -> pid=" + w[0] + " class='" + cls + "' title='" + w[2] + "'";
                    return true;
                }
            }
            why = "远程工具有可见窗口但不是被控标志（已忽略，例如本机自己开的向日葵窗口）class='" + vis[0][1] + "'";
            LastIgnored = why;
            return false;
        }

        int connCount;
        EstablishedRemote(pids, out connCount);
        why = "远程工具在运行但无可见窗口（连接数 " + connCount + "，属空闲常驻）";
        return false;
    }

    /// <summary>可见窗口的 (pid, class, title)，供判据使用。</summary>
    private static List<string[]> VisibleWindowInfo(List<int> pids)
    {
        List<string[]> res = new List<string[]>();
        if (pids.Count == 0) return res;
        Native.EnumWindows(delegate(IntPtr h, IntPtr data)
        {
            uint pid;
            Native.GetWindowThreadProcessId(h, out pid);
            if (!pids.Contains((int)pid)) return true;
            if (!Native.IsWindowVisible(h)) return true;
            StringBuilder cls = new StringBuilder(256);
            Native.GetClassName(h, cls, 256);
            StringBuilder title = new StringBuilder(256);
            Native.GetWindowText(h, title, 256);
            res.Add(new string[] { pid.ToString(), cls.ToString(), title.ToString() });
            return true;
        }, IntPtr.Zero);
        return res;
    }

    public static string Scan()
    {
        StringBuilder sb = new StringBuilder();
        List<int> pids = ToolPids();
        sb.AppendLine("远程工具进程名配置 : " + ProcessList);
        sb.AppendLine("匹配到的 PID       : " + (pids.Count == 0 ? "(无)" : string.Join(", ", pids.ConvertAll(delegate(int p) { return p.ToString(); }).ToArray())));
        sb.AppendLine("");
        List<string> all = WindowList(pids, false);
        sb.AppendLine("远程工具的全部顶层窗口（含隐藏）: " + all.Count + " 个");
        foreach (string w in all) sb.AppendLine("  " + w);
        sb.AppendLine("");
        List<string> vis = WindowList(pids, true);
        sb.AppendLine("其中【可见】窗口: " + vis.Count + " 个   <-- 这是判定被控的依据");
        foreach (string w in vis) sb.AppendLine("  " + w);
        sb.AppendLine("");
        int connCount;
        List<string> conns = EstablishedRemote(pids, out connCount);
        sb.AppendLine("非回环已建立 TCP 连接: " + connCount + " 条（空闲时也有，仅作参考）");
        foreach (string c in conns) sb.AppendLine("  " + c);
        sb.AppendLine("");
        string why;
        bool active = IsActive(out why);
        sb.AppendLine("判定: " + (active ? "【正在被远程控制】" : "【未在控制中】") + "  " + why);
        return sb.ToString();
    }
}

public class HotkeyHost : NativeWindow
{
    private Action _action;

    public HotkeyHost(Action action)
    {
        _action = action;
        CreateHandle(new CreateParams());
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == Native.WM_HOTKEY && (int)m.WParam == 1 && _action != null)
        {
            _action();
        }
        base.WndProc(ref m);
    }
}

public static class HotkeyParser
{
    public static bool TryParse(string spec, out uint mods, out uint vk)
    {
        mods = 0; vk = 0;
        if (string.IsNullOrEmpty(spec)) return false;
        string[] parts = spec.Split('+');
        bool haveKey = false;
        foreach (string raw in parts)
        {
            string t = raw.Trim().ToLowerInvariant();
            if (t.Length == 0) continue;
            if (t == "ctrl" || t == "control") { mods |= 0x2; continue; }
            if (t == "shift") { mods |= 0x4; continue; }
            if (t == "alt") { mods |= 0x1; continue; }
            if (t == "win") { mods |= 0x8; continue; }
            uint k = 0;
            if (t.Length >= 2 && t[0] == 'f')
            {
                int n = 0;
                if (int.TryParse(t.Substring(1), out n) && n >= 1 && n <= 24) k = (uint)(0x70 + n - 1);
            }
            if (k == 0)
            {
                switch (t)
                {
                    case "esc": case "escape": k = 0x1B; break;
                    case "space": k = 0x20; break;
                    case "pause": k = 0x13; break;
                    case "home": k = 0x24; break;
                    case "end": k = 0x23; break;
                    case "insert": k = 0x2D; break;
                    case "delete": k = 0x2E; break;
                    case "pageup": k = 0x21; break;
                    case "pagedown": k = 0x22; break;
                    case "up": k = 0x26; break;
                    case "down": k = 0x28; break;
                    case "left": k = 0x25; break;
                    case "right": k = 0x27; break;
                    default:
                        if (t.Length == 1)
                        {
                            char c = t[0];
                            if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) k = (uint)char.ToUpperInvariant(c);
                        }
                        break;
                }
            }
            if (k == 0) return false;
            if (haveKey) return false;   // 主键只能有一个，避免 "Ctrl+F12+F11" 被静默当成 F11
            haveKey = true;
            vk = k;
        }
        if (mods == 0 || vk == 0) return false;
        return true;
    }
}

public static class PrivacyEngine
{
    public static string Mode = "maintenance";
    public static string ImagePath = "";
    public static string CustomText = "";
    public static string Password = "";
    public static string Hotkey = "Ctrl+Shift+Alt+F12";
    public static string AppDir = "";
    public static bool ScreenOff = false;
    public static bool DimBrightness = false;
    public static bool EatClicks = false;
    public static bool BlockMouse = true;
    public static bool BlockTouchpad = true;
    public static bool AntiBurn = true;
    public static bool RemoteDetect = true;
    public static bool RemoteHideOverlay = true;
    public static int RemoteEndPolls = 10;
    public static string RemoteProcesses = "AweSun,awesun_guard,SunloginClient,SunloginRemote";

    private static System.Windows.Forms.Timer _remoteTimer;
    private static Control _uiInvoker;
    private static bool _remoteActive = false;
    private static bool _remoteForced = false;
    private static bool _hiddenByRemote = false;
    private static int _inactiveStreak = 0;
    private static bool? _antiBurnBeforeScreenOff = null;
    private static bool? _dimBrightnessBeforeScreenOff = null;

    private static List<OverlayForm> _overlays = new List<OverlayForm>();
    private static List<object[]> _brightness = new List<object[]>();
    private static NotifyIcon _tray;
    private static bool _saveSettingsWarned = false;
    private static HotkeyHost _hotkeyHost;
    private static InputBlocker _inputBlocker;
    private static Mutex _mutex;

    public static bool IsShown { get { return _overlays.Count > 0; } }

    public static string LogPath = "";

    private static readonly object _logLock = new object();

    public static void Log(string msg)
    {
        try { Console.WriteLine("[隐私屏] " + msg); } catch { }
        if (string.IsNullOrEmpty(LogPath)) return;
        string line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + msg + "\r\n";
        // 后台线程（触控板/远程检测/看门狗）与 UI 线程会同时写日志，串行化避免"文件被占用"丢行
        lock (_logLock)
        {
            for (int i = 0; i < 2; i++)
            {
                try { File.AppendAllText(LogPath, line, Encoding.UTF8); return; }
                catch (IOException) { if (i == 0) Thread.Sleep(20); }
                catch { return; }
            }
        }
    }

    public static bool TryAcquireSingleInstance()
    {
        bool createdNew;
        _mutex = new Mutex(true, "Local\\PrivacyScreenOverlay_7c91e3", out createdNew);
        return createdNew;
    }

    /// <summary>
    /// UI 心跳看门狗：UI 线程一旦长时间不响应（Application Hang 的前兆），
    /// 由后台线程写进日志，便于事后定位是谁卡了。
    /// </summary>
    private static volatile int _uiTick = 0;

    public static void StartUiWatchdog()
    {
        try
        {
            System.Windows.Forms.Timer hb = new System.Windows.Forms.Timer();
            hb.Interval = 1000;
            hb.Tick += delegate { _uiTick++; };
            hb.Start();

            Thread wd = new Thread(delegate()
            {
                int last = -1;
                int stall = 0;
                bool warned = false;
                while (true)
                {
                    Thread.Sleep(2000);
                    int cur = _uiTick;
                    if (cur == last)
                    {
                        stall++;
                        if (stall >= 2 && !warned)
                        {
                            warned = true;
                            Log("警告：UI 线程已约 " + (stall * 2) + " 秒无响应（可能被耗时操作或异常弹窗阻塞）。");
                        }
                    }
                    else
                    {
                        if (warned) Log("UI 线程已恢复响应。");
                        warned = false;
                        stall = 0;
                        last = cur;
                    }
                }
            });
            wd.IsBackground = true;
            wd.Start();
        }
        catch { }
    }

    public static void Start(bool startHidden)
    {
        Application.EnableVisualStyles();
        InstallExceptionLogging();
        StartUiWatchdog();
        try { _uiInvoker = new Control(); IntPtr h = _uiInvoker.Handle; } catch { }   // 供后台线程切回 UI 线程用
        Stopwatch swAll = Stopwatch.StartNew();
        if (startHidden) Log("-StartHidden 已不再需要：启动后一律先不遮罩，由托盘『开始遮罩…』手动开始。");
        // 进程退出兜底：无论怎么退出，都把触控板恢复回来；并等排队中的操作收敛，避免"刚恢复又被禁用做完"
        AppDomain.CurrentDomain.ProcessExit += delegate
        {
            try
            {
                _exitRequested = true;    // 退出阶段 TouchpadApply 只允许恢复
                DeviceWorkAsync(true);    // 排在正在跑的禁用操作之后，最终一定执行恢复
                if (Touchpad.UseDeviceMode && Touchpad.DeviceModeConfigured()) Touchpad.DeviceEnableFast();
                else Touchpad.Restore();
                int spins = 0;
                while (Volatile.Read(ref _touchpadWorker) != 0 && spins++ < 30) Thread.Sleep(50);   // 最多 1.5s
            }
            catch { }
        };
        StepTime("设置托盘图标", delegate { SetupTray(); });
        StepTime("注册热键", delegate { SetupHotkey(Hotkey); });
        StepTime("远程检测初始化", delegate { StartRemoteWatch(); });
        Log("启动流程完成，共 " + swAll.ElapsedMilliseconds + "ms（当前未遮罩，等待托盘『开始遮罩…』）。");
        Log("提示：开始遮罩前会要求确认一次密码并显示解锁方式；遮罩后只能靠输入密码解锁。");
        Application.Run();
    }

    /// <summary>启动步骤耗时统计：超过 300ms 记进日志，便于定位"启动就卡"。</summary>
    private static void StepTime(string name, Action act)
    {
        Stopwatch sw = Stopwatch.StartNew();
        try { act(); }
        finally
        {
            long ms = sw.ElapsedMilliseconds;
            if (ms >= 300) Log("启动步骤耗时: " + name + " " + ms + "ms");
        }
    }

    /// <summary>
    /// 未处理异常改成写日志：默认行为是弹模态错误框，而它在全屏遮罩后面看不见，
    /// 表现就是"程序卡死"。这里统一记进 隐私屏日志.txt。
    /// </summary>
    public static void InstallExceptionLogging()
    {
        try
        {
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
            Application.ThreadException += delegate(object sender, System.Threading.ThreadExceptionEventArgs e)
            {
                Log("未处理异常(UI线程)：" + e.Exception.GetType().Name + " " + e.Exception.Message
                    + " @ " + (e.Exception.StackTrace == null ? "" : e.Exception.StackTrace.Replace("\r\n", " | ")));
            };
            AppDomain.CurrentDomain.UnhandledException += delegate(object sender, UnhandledExceptionEventArgs e)
            {
                try { Log("未处理异常(进程)：" + (e.ExceptionObject == null ? "null" : e.ExceptionObject.ToString())); } catch { }
            };
        }
        catch { }
    }

    // ---------- 远程控制会话检测：被控时放行鼠标键盘，断开后恢复屏蔽 ----------

    private static void StartRemoteWatch()
    {
        if (!RemoteDetect) return;
        RemoteSession.ProcessList = RemoteProcesses;
        _remoteTimer = new System.Windows.Forms.Timer();
        _remoteTimer.Interval = 1500;
        _remoteTimer.Tick += delegate { PollRemote(); };
        _remoteTimer.Start();
        Log("远程控制检测已开启（进程名：" + RemoteProcesses + "；动作：" + (RemoteHideOverlay ? "被控时收起遮罩" : "被控时放行输入")
            + "；手动切换热键 Ctrl+Shift+Alt+R）。");
        PollRemote();
    }

    private static volatile bool _pollBusy = false;

    /// <summary>
    /// 远程检测放到后台线程执行：IsActive 要枚举进程+窗口+TCP 表，实测首次可能耗时数秒，
    /// 放在 UI 线程上会让程序"停止响应"(Application Hang)。结果再回 UI 线程处理。
    /// </summary>
    private static void PollRemote()
    {
        if (_pollBusy) return;
        _pollBusy = true;
        ThreadPool.QueueUserWorkItem(delegate
        {
            bool detected = false;
            string why = "";
            long ms = 0;
            try
            {
                Stopwatch sw = Stopwatch.StartNew();
                try { detected = RemoteSession.IsActive(out why); }
                catch (Exception ex) { why = "检测异常：" + ex.Message; }
                ms = sw.ElapsedMilliseconds;
            }
            finally { _pollBusy = false; }

            bool d = detected;
            string w = why;
            long m = ms;
            OnUiThread(delegate
            {
                try
                {
                    if (m >= 500) Log("远程检测单次耗时 " + m + "ms（已在后台执行，不影响界面）。"
                        + (m > 60000 ? " 超过 60 秒的通常把系统休眠时间也算进去了，可忽略。" : ""));
                    HandleDetection(d, w);
                }
                catch (Exception ex) { Log("远程状态处理异常：" + ex.Message); }
            });
        });
    }

    /// <summary>把动作切回 UI 线程执行（窗口操作必须在 UI 线程）。</summary>
    private static void OnUiThread(Action act)
    {
        try
        {
            if (_uiInvoker != null && _uiInvoker.IsHandleCreated) _uiInvoker.BeginInvoke(act);
            else act();
        }
        catch { try { act(); } catch { } }
    }

    private static void HandleDetection(bool detected, string why)
    {
        if (_remoteForced || detected)
        {
            _inactiveStreak = 0;
            ApplyRemoteState(true, _remoteForced ? "手动切换到远程模式（热键）" : why);
            return;
        }

        // 消抖：判据短暂消失（例如被控提示条窗口自动隐藏）不立即恢复，连续 N 次无信号才算结束
        if (!_remoteActive) return;
        _inactiveStreak++;
        if (_inactiveStreak >= RemoteEndPolls)
        {
            _inactiveStreak = 0;
            ApplyRemoteState(false, why);
        }
    }

    // 由键盘钩子内部调用（被屏蔽时热键依然有效）
    public static void ToggleRemoteMode()
    {
        _remoteForced = !_remoteForced;
        if (_remoteForced)
        {
            Log("收到热键：切换为远程模式。");
            PollRemote();
        }
        else
        {
            Log("收到热键：退出远程模式，恢复自动检测。");
            _inactiveStreak = RemoteEndPolls;
            ApplyRemoteState(false, "手动退出远程模式（热键）");
        }
    }

    private static void ApplyRemoteState(bool active, string why)
    {
        if (active == _remoteActive) return;
        _remoteActive = active;

        if (RemoteHideOverlay)
        {
            if (active)
            {
                if (IsShown)
                {
                    _hiddenByRemote = true;
                    Log("检测到远程控制 -> 收起遮罩（远控可看到真实画面，输入与触控板同时恢复）。原因：" + why);
                    Hide();
                }
                else
                {
                    Log("检测到远程控制（遮罩本来就未显示）。原因：" + why);
                }
            }
            else if (_hiddenByRemote)
            {
                _hiddenByRemote = false;
                Log("远程控制已结束 -> 重新盖上遮罩并恢复屏蔽。原因：" + why);
                Show();
            }
            else
            {
                Log("远程控制已结束（遮罩不是被本功能收起的，保持原状）。原因：" + why);
            }
            return;
        }

        if (_inputBlocker != null) _inputBlocker.PassThrough = active;
        if (active)
        {
            Log("检测到远程控制在操作 -> 已放行鼠标键盘（遮罩仍在，密码仍可解锁）。原因：" + why);
        }
        else
        {
            Log("远程控制已结束 -> 已恢复屏蔽鼠标键盘。原因：" + why);
        }
    }

    public static void Demo(int ms)
    {
        Application.EnableVisualStyles();
        InstallExceptionLogging();
        Show();
        System.Windows.Forms.Timer t = new System.Windows.Forms.Timer();
        t.Interval = ms;
        t.Tick += delegate { t.Stop(); t.Dispose(); Shutdown(); };
        t.Start();
        Application.Run();
    }

    public static void Show()
    {
        if (IsShown) return;
        NormalizeConflicts();   // 灭屏/鼠标屏蔽/防烧屏/图片缺图等冲突在这里一次性校正（会写日志）
        // 先装输入钩子，再显示遮罩：确保遮罩出现的那一刻密码解锁就已经可用
        bool needBlocker = BlockMouse || !string.IsNullOrEmpty(Password);
        Stopwatch swBlocker = Stopwatch.StartNew();
        if (needBlocker && _inputBlocker == null)
        {
            try
            {
                _inputBlocker = new InputBlocker(Password, BlockMouse,
                    delegate { RunDeferred(UnlockByPassword); },
                    delegate { RunDeferred(ToggleRemoteMode); });
                _inputBlocker.PassThrough = _remoteActive;
                if (!_inputBlocker.KeyboardInstalled)
                {
                    Log("键盘监听安装失败：密码解锁不可用，紧急退出请用 Ctrl+Alt+Del -> 任务管理器。");
                }
                if (BlockMouse)
                {
                    if (_inputBlocker.MouseInstalled) Log("鼠标屏蔽已生效（真人鼠标指针/点击被吞，AI 注入输入放行）。");
                    else Log("鼠标屏蔽未生效（鼠标钩子安装失败）。");
                }
            }
            catch (Exception ex)
            {
                Log("输入屏蔽初始化异常：" + ex.Message);
            }
        }
        long msBlocker = swBlocker.ElapsedMilliseconds;
        if (msBlocker >= 500) Log("输入钩子安装耗时 " + msBlocker + "ms。");
        // 有密码却装不上键盘钩子：绝不能盖上遮罩，否则人会被锁在外面
        if (!string.IsNullOrEmpty(Password) && (_inputBlocker == null || !_inputBlocker.KeyboardInstalled))
        {
            Log("键盘钩子不可用，已取消显示遮罩（否则无法用密码解锁）。");
            if (_inputBlocker != null) { try { _inputBlocker.Dispose(); } catch { } _inputBlocker = null; }
            return;
        }

        Stopwatch swShow = Stopwatch.StartNew();
        List<OverlayForm> created = new List<OverlayForm>();
        try
        {
            foreach (Screen s in Screen.AllScreens)
            {
                OverlayForm f = new OverlayForm(s.Bounds, Mode, ImagePath, EatClicks, CustomText, AntiBurn);
                created.Add(f);
                f.Show();
            }
            _overlays = created;
        }
        catch (Exception ex)
        {
            // 某块屏幕创建失败：把已经显示的那几块收掉，别留下"点不到也关不掉"的残留遮罩
            Log("显示遮罩失败：" + ex.Message);
            foreach (OverlayForm f in created) { try { f.Dispose(); } catch { } }
            if (_inputBlocker != null) { try { _inputBlocker.Dispose(); } catch { } _inputBlocker = null; }
            return;
        }
        long msOverlay = swShow.ElapsedMilliseconds;
        if (msOverlay >= 500) Log("遮罩窗口创建与显示耗时 " + msOverlay + "ms。");

        if (ScreenOff) MonitorPower(true);
        if (DimBrightness) DimToZero(true);
        if (BlockTouchpad) DeviceWorkAsync(false);
        Log("遮罩已显示（模式=" + Mode + "，防烧屏=" + (AntiBurn ? "开" : "关") + "）。");
        UpdateTrayState();
    }

    public static void Hide()
    {
        if (_inputBlocker != null)
        {
            try { _inputBlocker.Dispose(); } catch { }
            _inputBlocker = null;
        }
        if (BlockTouchpad) DeviceWorkAsync(true);
        foreach (OverlayForm f in _overlays)
        {
            try { f.Dispose(); } catch { }
        }
        _overlays.Clear();
        if (DimBrightness) DimToZero(false);
        if (ScreenOff) MonitorPower(false);
        Log("遮罩已隐藏，输入与触控板已恢复。");
        UpdateTrayState();
    }

    private static void UnlockByPassword()
    {
        _hiddenByRemote = false;   // 用户主动解锁：远控结束后不再自动盖回
        Hide();
    }

    // ---------- 开始遮罩前的确认流程：先验一遍密码，再提示解锁方式，最后才盖遮罩 ----------

    private static bool _confirmDialogBusy;   // 防止热键连按/菜单重复触发叠出多个对话框

    /// <summary>（托盘/热键/双击）用户主动开始遮罩：确认密码 → 显示解锁方式 → 盖遮罩。</summary>
    public static void StartWithConfirm()
    {
        if (IsShown || _confirmDialogBusy) return;
        _confirmDialogBusy = true;
        try
        {
            if (_remoteActive && RemoteHideOverlay) { Log("远控进行中，已忽略开始遮罩请求。"); return; }
            Log("开始遮罩：等待输入确认密码…");
            if (!ConfirmPasswordForStart()) { Log("已取消开始遮罩（未通过密码确认或主动取消）。"); return; }
            Log("开始遮罩：密码确认通过，显示解锁方式提示。");
            if (!ShowUnlockHint()) { Log("已取消开始遮罩（看到解锁提示后没有确认）。"); return; }
            if (_remoteActive && RemoteHideOverlay) { Log("对话框期间检测到远控已连接，取消本次开始遮罩。"); return; }
            Log("开始遮罩：用户已确认，开始显示遮罩。");
            Show();
        }
        finally { _confirmDialogBusy = false; }
    }

    /// <summary>（托盘）停止遮罩：先输入密码确认，避免旁人点一下就关掉。</summary>
    public static void StopWithConfirm()
    {
        if (!IsShown || _confirmDialogBusy) return;
        _confirmDialogBusy = true;
        try
        {
            Log("停止遮罩：等待输入密码…");
            if (!AskPassword("停止遮罩 - 输入密码", "请输入解锁密码以停止遮罩：")) { Log("已取消停止遮罩（密码未通过）。"); return; }
            _hiddenByRemote = false;
            Hide();
        }
        finally { _confirmDialogBusy = false; }
    }

    /// <summary>开始前让用户输入一遍密码，防止遮罩后忘了密码被锁在外面；未设密码直接通过。</summary>
    public static bool ConfirmPasswordForStart()
    {
        string what = BlockMouse
            ? "遮罩后会屏蔽鼠标和键盘，只能靠这个密码解锁。"
            : "遮罩后会屏蔽键盘，鼠标仍可用，键盘只认这个密码。";
        return AskPassword("开始遮罩 - 确认密码",
            what + "\n请先输入一遍，确认你还记得它：");
    }

    private static bool AskPassword(string title, string intro)
    {
        if (string.IsNullOrEmpty(Password)) return true;
        Form dlg = CreateDialog(title, 440, 215);
        Label lbl = new Label();
        lbl.Text = intro;
        lbl.Location = new Point(20, 15);
        lbl.Size = new Size(390, 45);
        TextBox txt = new TextBox();
        txt.Location = new Point(20, 65);
        txt.Size = new Size(390, 20);
        txt.UseSystemPasswordChar = true;
        txt.MaxLength = 64;
        Button ok = new Button();
        ok.Text = "确定";
        ok.Location = new Point(240, 110);
        ok.Size = new Size(80, 26);
        Button cancel = new Button();
        cancel.Text = "取消";
        cancel.Location = new Point(330, 110);
        cancel.Size = new Size(75, 26);
        cancel.DialogResult = DialogResult.Cancel;
        ok.Click += delegate
        {
            if (InputBlocker.SanitizePassword(txt.Text.Trim()) == Password)
            {
                dlg.DialogResult = DialogResult.OK;
                dlg.Close();
            }
            else
            {
                MessageBox.Show(dlg, "密码不正确，请再试一次。\n（遮罩期间只能输入这个密码解锁，务必确认无误。）",
                    title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                txt.Clear();
                txt.Focus();
            }
        };
        dlg.Controls.Add(lbl);
        dlg.Controls.Add(txt);
        dlg.Controls.Add(ok);
        dlg.Controls.Add(cancel);
        dlg.AcceptButton = ok;
        dlg.CancelButton = cancel;
        bool result;
        try { result = (dlg.ShowDialog() == DialogResult.OK); }
        finally { dlg.Dispose(); }
        return result;
    }

    /// <summary>开始前提示解锁方式（密码怎么打、热键是什么），返回 false 表示用户取消。</summary>
    public static bool ShowUnlockHint()
    {
        string hot = string.IsNullOrEmpty(Hotkey) ? "（未设置）" : Hotkey;
        string unlock = string.IsNullOrEmpty(Password)
            ? "· 解锁：未设置密码 —— 直接按热键 " + hot + " 收起遮罩。\n"
            : "· 解锁：直接在键盘上输入密码（不区分大小写），输入正确后遮罩立即消失，没有任何提示窗口。\n";
        string text = "遮罩即将覆盖全部屏幕，鼠标/键盘会被屏蔽。开始前请记住怎么回来：\n\n"
            + unlock
            + "· 热键：" + hot + " 用于显示/收起切换（设置了密码时，遮罩中按它不会收起，防止旁人误关）。\n"
            + "· 遮罩期间看不到托盘、点不了任何窗口，唯一的解锁方式就是上面这条。\n\n"
            + "确认开始遮罩吗？";
        DialogResult r = MessageBox.Show(text, "开始遮罩 - 解锁方式",
            MessageBoxButtons.OKCancel, MessageBoxIcon.Information, MessageBoxDefaultButton.Button1);
        return r == DialogResult.OK;
    }

    /// <summary>遮罩状态一变就刷新托盘文字和菜单（状态行/主操作会跟着变）。</summary>
    private static void UpdateTrayState()
    {
        try
        {
            if (_tray != null) _tray.Text = "隐私屏 - " + (IsShown ? "遮罩中" : "未遮罩") + "（" + Mode + "）";
            RebuildMenu();
        }
        catch (Exception ex) { Log("刷新托盘状态异常：" + ex.Message); }
    }

    /// <summary>用系统默认程序打开日志或程序目录。</summary>
    private static void OpenPath(string path)
    {
        try
        {
            if (string.IsNullOrEmpty(path)) return;
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
        }
        catch (Exception ex) { Log("打开路径失败：" + path + "：" + ex.Message); }
    }

    /// <summary>托盘切到"图片伪装"时选图；返回 null 表示用户取消。</summary>
    private static string ChooseImageFile()
    {
        try
        {
            OpenFileDialog dlg = new OpenFileDialog();
            dlg.Title = "选择遮罩图片";
            dlg.Filter = "图片文件|*.jpg;*.jpeg;*.png;*.bmp;*.gif|所有文件|*.*";
            dlg.CheckFileExists = true;
            try
            {
                if (!string.IsNullOrEmpty(ImagePath) && File.Exists(ImagePath))
                    dlg.InitialDirectory = Path.GetDirectoryName(ImagePath);
            }
            catch { }
            if (dlg.ShowDialog() != DialogResult.OK) return null;
            return dlg.FileName;
        }
        catch (Exception ex) { Log("选择图片失败：" + ex.Message); return null; }
    }


    /// <summary>
    /// 把耗时动作丢回消息循环执行：键盘/鼠标钩子回调里绝对不能做耗时操作，
    /// 否则系统输入会一起卡住，程序还会被 Windows 判定为"停止响应"(Application Hang)。
    /// </summary>
    private static void RunDeferred(Action act)
    {
        try
        {
            System.Windows.Forms.Timer t = new System.Windows.Forms.Timer();
            t.Interval = 1;
            t.Tick += delegate
            {
                t.Stop();
                t.Dispose();
                try { act(); }
                catch (Exception ex) { Log("延迟执行异常：" + ex.Message); }
            };
            t.Start();
        }
        catch (Exception ex) { Log("延迟调度失败：" + ex.Message); }
    }

    // ---------- 触控板设备操作：单消费者 + 最新目标 ----------
    // 以前每次 Show/Hide 都起一条新线程，禁用/恢复两条线程的执行顺序没有保证：
    // 快速 Show→Hide→Show 时，恢复可能先于禁用完成，最后触控板停在禁用态。
    // 现在统一排队：后到的请求覆盖先到的，执行完最终状态一定与界面一致。
    private static int _touchpadPending = 0;   // 0 无；1 待禁用；2 待恢复
    private static int _touchpadWorker = 0;    // 是否已有消费者在跑
    private static volatile bool _exitRequested = false;

    /// <summary>触控板设备操作放到后台线程，绝不阻塞 UI/钩子线程。</summary>
    private static void DeviceWorkAsync(bool enable)
    {
        _touchpadPending = enable ? 2 : 1;
        if (Interlocked.CompareExchange(ref _touchpadWorker, 1, 0) != 0) return;   // 已有消费者，它会捡起最新目标
        ThreadPool.QueueUserWorkItem(delegate { TouchpadLoop(); });
    }

    private static void TouchpadLoop()
    {
        while (true)
        {
            int target = Interlocked.Exchange(ref _touchpadPending, 0);
            if (target == 0) break;
            try { TouchpadApply(target == 1); }
            catch (Exception ex) { Log("触控板设备操作异常：" + ex.Message); }
        }
        Interlocked.Exchange(ref _touchpadWorker, 0);
        // 退出竞态兜底：正要收尾时又来了新目标且没有其他线程接手 → 再拉起一个消费者
        if (Volatile.Read(ref _touchpadPending) != 0 &&
            Interlocked.CompareExchange(ref _touchpadWorker, 1, 0) == 0)
            ThreadPool.QueueUserWorkItem(delegate { TouchpadLoop(); });
    }

    private static void TouchpadApply(bool enable)
    {
        if (_exitRequested) enable = true;   // 正在退出：只允许"恢复"，别把触控板留在禁用态
        if (!Touchpad.UseDeviceMode || !Touchpad.DeviceModeConfigured())
        {
            if (enable) Touchpad.Restore();
            else if (Touchpad.Available && Touchpad.Disable()) Log("触控板总开关已关闭（注册表方式，对三指手势可能无效）。");
            return;
        }
        if (enable)
        {
            if (Touchpad.DeviceEnable()) Log("触控板设备已恢复可用。");
            else Log("触控板设备恢复未确认成功，请运行 恢复触控板.cmd。");
        }
        else
        {
            if (Touchpad.DeviceDisable()) Log("已禁用触控板设备并确认生效（指针 + 三指/四指手势全部失效），解锁后自动启用。");
            else
            {
                string st;
                Touchpad.DeviceUsable(out st);
                Log("触控板设备禁用未确认生效（" + st + "），回退到注册表开关。");
                if (Touchpad.Disable()) Log("已回退：注册表开关已关闭触控板。");
            }
        }
    }

    /// <summary>显示器电源开关：广播 SendMessage 可能被卡住的窗口拖死，这里改成带超时。</summary>
    private static readonly object _powerLock = new object();
    private static int _powerWant = -1;      // -1 无请求；0 亮屏；1 灭屏
    private static bool _powerWorker;

    private static void MonitorPower(bool off)
    {
        // 只排队，绝不在 UI 线程等待：曾因广播被无响应窗口拖住 2 分多钟，
        // 期间 UI 线程不响应（键盘钩子回调无法执行，表现为"按密码没反应"）。
        lock (_powerLock)
        {
            _powerWant = off ? 1 : 0;
            if (_powerWorker) return;      // 已有后台循环，它会捡起最新的目标状态
            _powerWorker = true;
        }
        ThreadPool.QueueUserWorkItem(delegate { PowerLoop(); });
    }

    private static void PowerLoop()
    {
        while (true)
        {
            int want;
            lock (_powerLock)
            {
                want = _powerWant;
                _powerWant = -1;
                if (want < 0) { _powerWorker = false; return; }
            }
            ApplyMonitorPower(want == 1);
        }
    }

    private static void ApplyMonitorPower(bool off)
    {
        Stopwatch sw = Stopwatch.StartNew();
        try
        {
            IntPtr r;
            IntPtr shell = Native.GetShellWindow();
            IntPtr ok = IntPtr.Zero;
            if (shell != IntPtr.Zero)
            {
                ok = Native.SendMessageTimeoutPtr(shell, Native.WM_SYSCOMMAND, (IntPtr)Native.SC_MONITORPOWER,
                    off ? (IntPtr)2 : (IntPtr)1, Native.SMTO_ABORTIFHUNG, 1000, out r);
            }
            if (ok == IntPtr.Zero)
            {
                Native.SendMessageTimeoutPtr((IntPtr)0xFFFF, Native.WM_SYSCOMMAND, (IntPtr)Native.SC_MONITORPOWER,
                    off ? (IntPtr)2 : (IntPtr)1, Native.SMTO_ABORTIFHUNG, 1000, out r);
            }
            long ms = sw.ElapsedMilliseconds;
            if (ms >= 1000) Log("显示器电源指令（" + (off ? "灭屏" : "亮屏") + "）耗时 " + ms + "ms（已在后台，不影响界面）。");
        }
        catch (Exception ex) { Log("显示器电源操作异常：" + ex.Message); }
    }

    public static void Toggle()
    {
        if (IsShown)
        {
            if (!string.IsNullOrEmpty(Password)) return; // 需输入密码解锁，热键不收起
            _hiddenByRemote = false;
            Hide();
        }
        else
        {
            if (_remoteActive && RemoteHideOverlay) return; // 远控进行中：别把遮罩手动盖回去
            StartWithConfirm();   // 用户主动开始：先确认密码、提示解锁方式
        }
    }

    private static ContextMenuStrip _menu;

    private static void SetupTray()
    {
        _tray = new NotifyIcon();
        _tray.Icon = MakeIcon();
        _tray.Text = "隐私屏 - 未遮罩（" + Mode + "）";
        _tray.Visible = true;
        _menu = BuildMenu();
        _tray.ContextMenuStrip = _menu;
        _tray.DoubleClick += delegate { Toggle(); };
    }

    private static readonly Font BoldFont = new Font(SystemFonts.MenuFont, FontStyle.Bold);

    private static ContextMenuStrip BuildMenu()
    {
        ContextMenuStrip menu = new ContextMenuStrip();

        // 状态行：一眼看清当前是否在遮罩
        ToolStripMenuItem status = new ToolStripMenuItem(IsShown ? "● 遮罩中 · 输入密码解锁" : "○ 未遮罩 · 点击下方开始");
        status.Enabled = false;

        // 主操作：同一时间只显示一个
        ToolStripMenuItem primary;
        if (IsShown)
        {
            primary = new ToolStripMenuItem("停止遮罩…");
            primary.Click += delegate { StopWithConfirm(); };
        }
        else
        {
            primary = new ToolStripMenuItem("开始遮罩…（先确认密码）");
            primary.Font = BoldFont;
            primary.Click += delegate { StartWithConfirm(); };
        }

        // 遮罩模式
        ToolStripMenuItem modeMenu = new ToolStripMenuItem("遮罩模式");
        string[] modeNames = { "maintenance", "black", "lockstyle" };
        string[] modeLabels = { "维护伪装", "纯黑屏", "锁屏伪装" };
        for (int i = 0; i < modeNames.Length; i++)
        {
            string m = modeNames[i];
            string label = modeLabels[i];
            ToolStripMenuItem mi = new ToolStripMenuItem(label);
            mi.Checked = (Mode == m);
            mi.Click += delegate
            {
                if (Mode != m)
                {
                    Mode = m;
                    NormalizeConflicts();   // 例如切到纯黑屏时自动关掉防烧屏、切图片缺图时回退黑屏
                    Log("遮罩模式已切换为 " + label + "。");
                    if (IsShown) { Hide(); Show(); }
                    SaveSettings();
                    UpdateTrayState();
                }
            };
            modeMenu.DropDownItems.Add(mi);
        }

        // 图片模式：以前托盘没有入口、settings.conf 也不认 image，导致"命令行能用、重启就丢"
        ToolStripMenuItem imageItem = new ToolStripMenuItem("图片伪装…（选择图片）");
        imageItem.Checked = (Mode == "image");
        imageItem.Click += delegate
        {
            string picked = ChooseImageFile();
            if (string.IsNullOrEmpty(picked)) return;
            ImagePath = picked;
            Mode = "image";
            NormalizeConflicts();
            Log("遮罩模式已切换为 图片伪装（" + picked + "）。");
            if (IsShown) { Hide(); Show(); }
            SaveSettings();
            UpdateTrayState();
        };
        modeMenu.DropDownItems.Add(imageItem);
        if (Mode == "image" && !string.IsNullOrEmpty(ImagePath))
        {
            ToolStripMenuItem imageInfo = new ToolStripMenuItem("当前图片：" + Path.GetFileName(ImagePath));
            imageInfo.Enabled = false;
            modeMenu.DropDownItems.Add(imageInfo);
        }

        // 屏蔽与显示
        ToolStripMenuItem opts = new ToolStripMenuItem("屏蔽与显示");

        ToolStripMenuItem antiBurnItem = MakeToggle("防烧屏", AntiBurn, delegate(bool v) {
            ToggleBool("防烧屏", v,
                val => (val && (Mode == "black" || Mode == "image")) ? "无法开启防烧屏：纯黑屏/图片模式下位移会破坏画面。" :
                       (val && ScreenOff) ? "无法开启防烧屏：灭屏模式下防烧屏无意义，请先关闭灭屏。" : null,
                val => AntiBurn = val,
                true);
        });
        if (Mode == "black" || Mode == "image")
        {
            antiBurnItem.Enabled = false;
            antiBurnItem.ToolTipText = "纯黑屏/图片模式下不可用：位移会破坏画面。";
        }
        opts.DropDownItems.Add(antiBurnItem);

        ToolStripMenuItem blockMouseItem = MakeToggle("屏蔽鼠标", BlockMouse, delegate(bool v) {
            ToggleBool("鼠标屏蔽", v,
                val => (val && string.IsNullOrEmpty(Password)) ? "无法开启屏蔽鼠标：未设密码，屏蔽后无法解锁。请先设密码。" : null,
                val => BlockMouse = val,
                true);
        });
        if (string.IsNullOrEmpty(Password))
        {
            blockMouseItem.Enabled = false;
            blockMouseItem.ToolTipText = "先设置密码才能开启鼠标屏蔽，否则遮罩后就无法解锁。";
        }
        opts.DropDownItems.Add(blockMouseItem);

        opts.DropDownItems.Add(MakeToggle("屏蔽触控板", BlockTouchpad, delegate(bool v) {
            ToggleBool("触控板屏蔽", v, null, val => BlockTouchpad = val, true);
        }));

        opts.DropDownItems.Add(MakeToggle("吞掉点击", EatClicks, delegate(bool v) {
            ToggleBool("吞掉点击", v, null, val => EatClicks = val, true);
        }));

        ToolStripMenuItem screenOffItem = MakeToggle("灭屏", ScreenOff, delegate(bool v) {
            if (v)
            {
                if (string.IsNullOrEmpty(Password))
                {
                    Log("无法开启灭屏：未设密码，灭屏后无法解锁。请先设密码。");
                    return;
                }
                // 灭屏时自动关闭防烧屏和压亮度（屏幕都关了，漂移和压亮度无意义）
                if (AntiBurn) { _antiBurnBeforeScreenOff = true; AntiBurn = false; }
                else _antiBurnBeforeScreenOff = false;
                if (DimBrightness) { _dimBrightnessBeforeScreenOff = true; DimBrightness = false; }
                else _dimBrightnessBeforeScreenOff = false;
            }
            else
            {
                // 关闭灭屏时恢复之前的状态
                if (_antiBurnBeforeScreenOff == true) { AntiBurn = true; Log("防烧屏已自动恢复（灭屏关闭）。"); }
                _antiBurnBeforeScreenOff = null;
                if (_dimBrightnessBeforeScreenOff == true) { DimBrightness = true; Log("压亮度已自动恢复（灭屏关闭）。"); }
                _dimBrightnessBeforeScreenOff = null;
            }
            ScreenOff = v;
            if (IsShown) { Hide(); Show(); }
            RebuildMenu();
            Log("物理灭屏已" + (v ? "开启" : "关闭") + "。");
        });
        if (string.IsNullOrEmpty(Password))
        {
            screenOffItem.Enabled = false;
            screenOffItem.ToolTipText = "先设置密码才能开启灭屏，否则黑屏后没有解锁方式。";
        }
        opts.DropDownItems.Add(screenOffItem);

        ToolStripMenuItem dimItem = MakeToggle("压亮度", DimBrightness, delegate(bool v) {
            ToggleBool("压亮度", v,
                val => (val && ScreenOff) ? "无法开启压亮度：灭屏模式下压亮度无意义，请先关闭灭屏。" : null,
                val => DimBrightness = val,
                true);
        });
        if (ScreenOff)
        {
            dimItem.Enabled = false;
            dimItem.ToolTipText = "灭屏开启时压亮度无意义，请先关闭灭屏。";
        }
        opts.DropDownItems.Add(dimItem);
        ToolStripMenuItem remoteMenu = new ToolStripMenuItem("远程控制");
        remoteMenu.DropDownItems.Add(MakeToggle("检测远程控制", RemoteDetect, delegate(bool v) {
            RemoteDetect = v;
            if (v && _remoteTimer == null) StartRemoteWatch();
            else if (!v && _remoteTimer != null) { _remoteTimer.Stop(); _remoteTimer.Dispose(); _remoteTimer = null; }
            // 关闭远程检测时，远控收遮罩也一并关闭（无依赖）
            if (!v && RemoteHideOverlay)
            {
                RemoteHideOverlay = false;
                Log("远控收遮罩已联动关闭（远程检测已关闭）。");
            }
            RebuildMenu();
            Log("远程检测已" + (v ? "开启" : "关闭") + "。");
        }));
        ToolStripMenuItem remoteHideItem = MakeToggle("被控时自动收起遮罩", RemoteHideOverlay, delegate(bool v) {
            if (v && !RemoteDetect)
            {
                Log("无法开启远控收遮罩：远程检测已关闭。请先开启远程检测。");
                return;
            }
            RemoteHideOverlay = v;
            Log("远控收遮罩已" + (v ? "开启" : "关闭") + "。");
        });
        if (!RemoteDetect)
        {
            remoteHideItem.Enabled = false;
            remoteHideItem.ToolTipText = "依赖『检测远程控制』：请先开启远程检测。";
        }
        remoteMenu.DropDownItems.Add(remoteHideItem);
        ToolStripMenuItem pollNow = new ToolStripMenuItem("立即检测一次（结果写入日志）");
        pollNow.Click += delegate { Log("手动触发远程检测。"); PollRemote(); };
        remoteMenu.DropDownItems.Add(new ToolStripSeparator());
        remoteMenu.DropDownItems.Add(pollNow);

        // 密码与热键
        ToolStripMenuItem secMenu = new ToolStripMenuItem("密码与热键");
        ToolStripMenuItem changePwd = new ToolStripMenuItem("修改密码…");
        changePwd.Click += delegate { ChangePasswordDialog(); };
        ToolStripMenuItem clearPwd = new ToolStripMenuItem("关闭密码");
        clearPwd.Enabled = !string.IsNullOrEmpty(Password);
        clearPwd.Click += delegate { ClearPassword(); };
        ToolStripMenuItem changeHotkey = new ToolStripMenuItem("修改切换热键…");
        changeHotkey.Click += delegate { ChangeHotkeyDialog(); };
        ToolStripMenuItem hotkeyInfo = new ToolStripMenuItem("当前热键：" + Hotkey);
        hotkeyInfo.Enabled = false;
        secMenu.DropDownItems.Add(changePwd);
        secMenu.DropDownItems.Add(clearPwd);
        secMenu.DropDownItems.Add(new ToolStripSeparator());
        secMenu.DropDownItems.Add(changeHotkey);
        secMenu.DropDownItems.Add(hotkeyInfo);

        // 工具
        ToolStripMenuItem toolsMenu = new ToolStripMenuItem("工具");
        ToolStripMenuItem openLog = new ToolStripMenuItem("打开运行日志");
        openLog.Click += delegate { OpenPath(LogPath); };
        ToolStripMenuItem openDir = new ToolStripMenuItem("打开程序目录");
        openDir.Click += delegate { OpenPath(AppDir); };
        toolsMenu.DropDownItems.Add(openLog);
        toolsMenu.DropDownItems.Add(openDir);

        // 退出
        ToolStripMenuItem exit = new ToolStripMenuItem("退出");
        exit.Click += delegate { Shutdown(); };

        menu.Items.Add(status);
        menu.Items.Add(primary);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(modeMenu);
        menu.Items.Add(opts);
        menu.Items.Add(remoteMenu);
        menu.Items.Add(secMenu);
        menu.Items.Add(toolsMenu);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(exit);

        return menu;
    }

    private static ToolStripMenuItem MakeToggle(string label, bool current, Action<bool> onToggle)
    {
        ToolStripMenuItem item = new ToolStripMenuItem(label);
        item.Checked = current;
        item.CheckOnClick = true;
        item.Click += delegate
        {
            onToggle(item.Checked);
            SaveSettings();
        };
        return item;
    }

    // 通用布尔开关切换：验证→赋值→刷新遮罩→打日志
    // 返回 true 表示切换成功，false 表示被验证规则拦截
    private static bool ToggleBool(string name, bool newValue,
        Func<bool, string> validator, Action<bool> applier, bool needRefresh)
    {
        string err = validator != null ? validator(newValue) : null;
        if (err != null) { Log(err); return false; }
        applier(newValue);
        if (needRefresh && IsShown) { Hide(); Show(); }
        Log(name + "已" + (newValue ? "开启" : "关闭") + "。");
        return true;
    }

    private static void RebuildMenu()
    {
        if (_menu == null) return;
        ContextMenuStrip old = _menu;
        _menu = BuildMenu();
        _tray.ContextMenuStrip = _menu;
        // 立即 Dispose 会打断正在处理的点击事件，延后到当前消息处理完再释放
        RunDeferred(delegate { try { old.Dispose(); } catch { } });
    }

    // ---------- 配置持久化 ----------

    private static string SettingsPath { get { return Path.Combine(AppDir, "settings.conf"); } }
    private static string SettingsPathLegacy { get { return Path.Combine(AppDir, "配置.txt"); } }

    // 配置项描述符：key / 读取 / 写入 / 切换时是否需要刷新遮罩
    private struct SettingDesc
    {
        public string Key;
        public Func<bool> Get;
        public Action<bool> Set;
        public bool NeedRefresh;
        public SettingDesc(string k, Func<bool> g, Action<bool> s, bool r) { Key = k; Get = g; Set = s; NeedRefresh = r; }
    }

    private static SettingDesc[] BoolSettings = new SettingDesc[] {
        new SettingDesc("AntiBurn",          () => AntiBurn,          v => AntiBurn = v,          true),
        new SettingDesc("BlockMouse",        () => BlockMouse,        v => BlockMouse = v,        true),
        new SettingDesc("BlockTouchpad",     () => BlockTouchpad,     v => BlockTouchpad = v,     true),
        new SettingDesc("EatClicks",         () => EatClicks,         v => EatClicks = v,         true),
        new SettingDesc("ScreenOff",         () => ScreenOff,         v => ScreenOff = v,         true),
        new SettingDesc("DimBrightness",     () => DimBrightness,     v => DimBrightness = v,     true),
        new SettingDesc("RemoteDetect",      () => RemoteDetect,      v => RemoteDetect = v,      false),
        new SettingDesc("RemoteHideOverlay", () => RemoteHideOverlay, v => RemoteHideOverlay = v, false),
    };

    public static bool SaveSettings()
    {
        try
        {
            StringBuilder sb = new StringBuilder();
            sb.AppendLine("Mode=" + Mode);
            sb.AppendLine("Hotkey=" + Hotkey);
            sb.AppendLine("ImagePath=" + ImagePath);
            foreach (SettingDesc s in BoolSettings)
                sb.AppendLine(s.Key + "=" + (s.Get() ? "1" : "0"));
            File.WriteAllText(SettingsPath, sb.ToString(), Encoding.UTF8);
            return true;
        }
        catch (Exception ex)
        {
            // 以前这里静默吞异常：磁盘只读/被占用时界面一切正常，重启才发现设置全丢。
            Log("配置保存失败：" + ex.Message + "（" + SettingsPath + "）");
            try
            {
                if (_tray != null && !_saveSettingsWarned)
                {
                    _saveSettingsWarned = true;
                    _tray.BalloonTipTitle = "隐私屏 - 设置未保存";
                    _tray.BalloonTipText = "settings.conf 写入失败（" + ex.Message + "）。本次运行内设置仍生效，但重启后会丢失。";
                    _tray.BalloonTipIcon = ToolTipIcon.Warning;
                    _tray.ShowBalloonTip(4000);
                }
            }
            catch { }
            return false;
        }
    }

    public static void LoadSettings()
    {
        try
        {
            string path = File.Exists(SettingsPath) ? SettingsPath :
                          File.Exists(SettingsPathLegacy) ? SettingsPathLegacy : null;
            if (path == null) return;
            string[] lines = File.ReadAllLines(path, Encoding.UTF8);
            Dictionary<string, string> kv = new Dictionary<string, string>();
            foreach (string line in lines)
            {
                int idx = line.IndexOf('=');
                if (idx > 0) kv[line.Substring(0, idx).Trim()] = line.Substring(idx + 1).Trim();
            }
            string g;
            if (kv.TryGetValue("Mode", out g) &&
                (g == "maintenance" || g == "black" || g == "lockstyle" || g == "image")) Mode = g;
            if (kv.TryGetValue("Hotkey", out g) && !string.IsNullOrEmpty(g)) Hotkey = g;
            if (kv.TryGetValue("ImagePath", out g)) ImagePath = g;
            foreach (SettingDesc s in BoolSettings)
                if (kv.TryGetValue(s.Key, out g)) s.Set(g == "1");
        }
        catch (Exception ex)
        {
            Log("配置读取失败：" + ex.Message + "（" + SettingsPath + "）");
        }
    }

    // 设置冲突收口：互相矛盾或组合后没有意义的设置，要么联动关掉、要么明确拒绝，
    // 避免出现"界面选的是A，实际跑的是B"这种串台。每次改动/启动/显示遮罩前都会调用。
    public static void NormalizeConflicts()
    {
        if (Mode == "image" && (string.IsNullOrEmpty(ImagePath) || !File.Exists(ImagePath)))
        {
            Mode = "black";
            Log("设置冲突：图片模式缺少可用的图片文件，已回退为纯黑屏。");
        }
        if (ScreenOff && string.IsNullOrEmpty(Password))
        {
            ScreenOff = false;
            Log("设置冲突：灭屏必须能靠密码解锁，未设置密码，已自动关闭灭屏。");
        }
        if (ScreenOff && AntiBurn)
        {
            AntiBurn = false;
            Log("设置冲突：灭屏时屏幕不可见，防烧屏无意义，已自动关闭防烧屏。");
        }
        if (ScreenOff && DimBrightness)
        {
            DimBrightness = false;
            Log("设置冲突：灭屏与压亮度不能同时生效，已自动关闭压亮度。");
        }
        if ((Mode == "black" || Mode == "image") && AntiBurn)
        {
            AntiBurn = false;
            Log("设置冲突：" + (Mode == "black" ? "纯黑屏" : "图片") + "模式不支持防烧屏偏移（位移会破坏画面），已自动关闭防烧屏。");
        }
        if (RemoteHideOverlay && !RemoteDetect)
        {
            RemoteHideOverlay = false;
            Log("设置冲突：远控收遮罩依赖远程检测，已自动关闭远控收遮罩。");
        }
        if (BlockMouse && string.IsNullOrEmpty(Password))
        {
            BlockMouse = false;
            Log("设置冲突：未设置密码时鼠标屏蔽会把人一起锁住，已自动关闭鼠标屏蔽。");
        }
    }

    private static Icon MakeIcon()
    {
        using (Bitmap bmp = new Bitmap(32, 32))
        {
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.Clear(Color.Transparent);
                g.FillEllipse(Brushes.SteelBlue, 2, 2, 28, 28);
                g.FillEllipse(Brushes.WhiteSmoke, 10, 10, 12, 12);
            }
            IntPtr h = bmp.GetHicon();
            try { return (Icon)Icon.FromHandle(h).Clone(); }   // Clone 后与原 HICON 脱钩
            finally { Native.DestroyIcon(h); }                  // 否则每次启动漏一个图标句柄
        }
    }

    private static void SetupHotkey(string spec)
    {
        uint mods, vk;
        if (!HotkeyParser.TryParse(spec, out mods, out vk))
        {
            Log("热键格式无法识别: " + spec + "，本次仅可用托盘图标操作。");
            return;
        }
        try { if (_hotkeyHost != null) { Native.UnregisterHotKey(_hotkeyHost.Handle, 1); _hotkeyHost.DestroyHandle(); _hotkeyHost = null; } } catch { }
        _hotkeyHost = new HotkeyHost(Toggle);
        if (Native.RegisterHotKey(_hotkeyHost.Handle, 1, mods, vk))
        {
            Hotkey = spec;
            Log("热键已注册: " + spec);
        }
        else
        {
            Log("热键注册失败（可能已被其他程序占用），请使用托盘图标操作。");
            try { if (_hotkeyHost != null) { _hotkeyHost.DestroyHandle(); _hotkeyHost = null; } } catch { }
        }
    }

    public static void ChangeHotkeyDialog()
    {
        Form dlg = CreateDialog("修改热键", 360, 180);

        Label lbl = new Label();
        lbl.Text = "新热键（格式：Ctrl+Shift+Alt+F12）：";
        lbl.Location = new Point(20, 20);
        lbl.Size = new Size(310, 20);

        TextBox txt = new TextBox();
        txt.Text = Hotkey;
        txt.Location = new Point(20, 50);
        txt.Size = new Size(310, 20);

        Button ok = new Button();
        ok.Text = "确定";
        ok.Location = new Point(170, 85);
        ok.Size = new Size(75, 25);
        ok.DialogResult = DialogResult.OK;

        Button cancel = new Button();
        cancel.Text = "取消";
        cancel.Location = new Point(255, 85);
        cancel.Size = new Size(75, 25);
        cancel.DialogResult = DialogResult.Cancel;

        dlg.Controls.Add(lbl);
        dlg.Controls.Add(txt);
        dlg.Controls.Add(ok);
        dlg.Controls.Add(cancel);
        dlg.AcceptButton = ok;
        dlg.CancelButton = cancel;

        if (dlg.ShowDialog() == DialogResult.OK)
        {
            string newKey = txt.Text.Trim();
            uint m, v;
            if (!HotkeyParser.TryParse(newKey, out m, out v))
            {
                MessageBox.Show("热键格式不正确。示例：Ctrl+Alt+F12、Shift+F9、Win+P", "错误",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            else
            {
                SetupHotkey(newKey);
                SaveSettings();
                RebuildMenu();
            }
        }
        dlg.Dispose();
    }

    private static void Shutdown()
    {
        try { if (_remoteTimer != null) { _remoteTimer.Stop(); _remoteTimer.Dispose(); _remoteTimer = null; } } catch { }
        Hide();
        try { if (_hotkeyHost != null) _hotkeyHost.DestroyHandle(); } catch { }
        try { if (_tray != null) { _tray.Visible = false; _tray.Dispose(); } } catch { }
        try { if (_menu != null) { _menu.Dispose(); _menu = null; } } catch { }
        try { if (_mutex != null) _mutex.ReleaseMutex(); } catch { }
        Application.ExitThread();
    }

    private static void DimToZero(bool dim)
    {
        if (!dim)
        {
            foreach (object[] item in _brightness)
            {
                try
                {
                    IntPtr h = (IntPtr)item[0];
                    uint cur = (uint)item[1];
                    uint min = (uint)item[2];
                    uint max = (uint)item[3];
                    if (cur <= min + (max - min) * 10 / 100) cur = min + (max - min) * 45 / 100;
                    Native.SetMonitorBrightness(h, cur);
                }
                catch { }
            }
            _brightness.Clear();
            return;
        }

        Native.EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero,
            delegate(IntPtr hMonitor, IntPtr hdc, ref Native.NativeRect rect, IntPtr data)
            {
                try
                {
                    uint count = 0;
                    Native.GetNumberOfPhysicalMonitorsFromHMONITOR(hMonitor, ref count);
                    if (count == 0) count = 1;
                    Native.PhysicalMonitor[] arr = new Native.PhysicalMonitor[count];
                    if (Native.GetPhysicalMonitorsFromHMONITOR(hMonitor, count, arr))
                    {
                        foreach (Native.PhysicalMonitor pm in arr)
                        {
                            uint mn = 0, cur = 0, mx = 0;
                            if (Native.GetMonitorBrightness(pm.hPhysicalMonitor, ref mn, ref cur, ref mx))
                            {
                                _brightness.Add(new object[] { pm.hPhysicalMonitor, cur, mn, mx });
                                Native.SetMonitorBrightness(pm.hPhysicalMonitor, mn);
                            }
                        }
                    }
                }
                catch { }
                return true;
            }, IntPtr.Zero);
    }

    public static string SelfTest()
    {
        StringBuilder sb = new StringBuilder();
        Screen screen = Screen.PrimaryScreen;
        int w = 320, h = 200;
        Rectangle r = new Rectangle(screen.WorkingArea.Right - w - 30, screen.WorkingArea.Bottom - h - 30, w, h);
        Color test = Color.FromArgb(233, 30, 99);
        OverlayForm f = new OverlayForm(r, "black", null, false, "", false);
        f.BackColor = test;
        f.Show();
        Application.DoEvents();
        Thread.Sleep(2000);
        Application.DoEvents();

        int hits = 0, total = 0;
        int rSum = 0, gSum = 0, bSum = 0;
        using (Bitmap bmp = new Bitmap(w, h))
        {
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.CopyFromScreen(r.X, r.Y, 0, 0, new Size(w, h));
            }
            for (int y = 0; y < h; y += 16)
            {
                for (int x = 0; x < w; x += 16)
                {
                    Color c = bmp.GetPixel(x, y);
                    total++;
                    rSum += c.R; gSum += c.G; bSum += c.B;
                    if (Math.Abs(c.R - test.R) < 40 && Math.Abs(c.G - test.G) < 40 && Math.Abs(c.B - test.B) < 40) hits++;
                }
            }
        }
        f.Dispose();

        sb.AppendLine("----------------------------------------");
        sb.AppendLine("自检结果（GDI 截图路径）");
        sb.AppendLine("  1) 物理屏幕：如果刚才在屏幕右下角看到了粉色色块，说明遮罩能正常显示。");
        sb.AppendLine("  2) 截图豁免：用 GDI 截图抓取同一区域，色块命中 " + hits + "/" + total + " 个采样点，");
        sb.AppendLine("     截图平均色 RGB(" + (rSum / total) + "," + (gSum / total) + "," + (bSum / total) + ")。");
        if (hits * 2 > total)
        {
            sb.AppendLine("  => 失败：GDI 截图里能看到遮罩（截图豁免未生效）。");
            sb.AppendLine("     建议：改用 selfcheck.ps1 做完整双路径诊断；或改用 -ScreenOff 模式。");
        }
        else
        {
            sb.AppendLine("  => 成功：GDI 截图看到的是遮罩背后的真实桌面，截图豁免生效。");
        }
        sb.AppendLine("  提示：DXGI（OBS 类）与 WGC 路径请运行 selfcheck.ps1 做完整实测。");
        sb.AppendLine("----------------------------------------");
        return sb.ToString();
    }

    // ---------- 密码修改对话框 ----------

    private static Form CreateDialog(string title, int width, int height)
    {
        Form dlg = new Form();
        dlg.Text = title;
        dlg.FormBorderStyle = FormBorderStyle.FixedDialog;
        dlg.StartPosition = FormStartPosition.CenterScreen;
        dlg.TopMost = true;
        dlg.Width = width;
        dlg.Height = height;
        dlg.MaximizeBox = false;
        dlg.MinimizeBox = false;
        return dlg;
    }

    public static void ChangePasswordDialog()
    {
        bool wasPassThrough = (_inputBlocker != null && _inputBlocker.PassThrough);
        if (_inputBlocker != null) _inputBlocker.PassThrough = true;

        try
        {
            Form dlg = CreateDialog("修改密码", 360, 200);

            Label lbl = new Label();
            lbl.Text = "新密码（仅数字和字母，不区分大小写）：";
            lbl.Location = new Point(20, 20);
            lbl.Size = new Size(300, 20);

            TextBox txt = new TextBox();
            txt.Location = new Point(20, 50);
            txt.Size = new Size(310, 20);
            txt.UseSystemPasswordChar = true;

            Button ok = new Button();
            ok.Text = "确定";
            ok.Location = new Point(170, 90);
            ok.Size = new Size(75, 25);
            ok.DialogResult = DialogResult.OK;

            Button cancel = new Button();
            cancel.Text = "取消";
            cancel.Location = new Point(255, 90);
            cancel.Size = new Size(75, 25);
            cancel.DialogResult = DialogResult.Cancel;

            dlg.Controls.Add(lbl);
            dlg.Controls.Add(txt);
            dlg.Controls.Add(ok);
            dlg.Controls.Add(cancel);
            dlg.AcceptButton = ok;
            dlg.CancelButton = cancel;

            if (dlg.ShowDialog() == DialogResult.OK && txt.Text.Length > 0)
            {
                string raw = txt.Text.Trim();
                string newPwd = InputBlocker.SanitizePassword(raw);
                if (newPwd.Length == 0 || newPwd.Length != raw.Length)
                {
                    // 遮罩期间键盘被吞且没有输入法：只有数字和字母能打出来，设别的字符等于自锁
                    MessageBox.Show("密码只能包含数字和英文字母（大小写不敏感），请重新输入。", "密码无效",
                        MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
                else
                {
                    Password = newPwd;
                    if (_inputBlocker != null) _inputBlocker.UpdatePassword(newPwd);
                    // 临时文件 + 回读 + 覆盖：写失败必须明确告诉用户，不能嘴上说"已保存"
                    string saveError = null;
                    try
                    {
                        string pwdPath = Path.Combine(AppDir, "password.txt");
                        string tmp = pwdPath + ".tmp";
                        File.WriteAllText(tmp, newPwd, Encoding.UTF8);
                        if (File.ReadAllText(tmp, Encoding.UTF8) != newPwd) throw new IOException("回读校验失败");
                        File.Copy(tmp, pwdPath, true);
                        File.Delete(tmp);
                        if (!File.Exists(pwdPath)) throw new IOException("写入后文件不存在");
                    }
                    catch (Exception ex) { saveError = ex.Message; }
                    if (saveError == null)
                    {
                        Log("密码已修改并保存（长度 " + newPwd.Length + "，只保留数字/小写字母）。");
                    }
                    else
                    {
                        Log("密码已修改，但保存失败：" + saveError + "（本次运行内有效，重启后恢复旧密码）。");
                        MessageBox.Show("密码在本次运行中已生效，但写入 password.txt 失败：\n" + saveError +
                            "\n\n重启后密码会恢复为旧值。请检查文件是否被占用、只读或没有写权限。",
                            "密码未保存", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    }
                    RebuildMenu();
                }
            }
            dlg.Dispose();
        }
        catch (Exception ex)
        {
            Log("修改密码异常：" + ex.Message);
        }
        finally
        {
            if (_inputBlocker != null) _inputBlocker.PassThrough = wasPassThrough;
        }
    }

    public static void ClearPassword()
    {
        bool wasPassThrough = (_inputBlocker != null && _inputBlocker.PassThrough);
        if (_inputBlocker != null) _inputBlocker.PassThrough = true;

        try
        {
            Form dlg = CreateDialog("关闭密码", 360, 170);

            Label lbl = new Label();
            lbl.Text = "关闭后遮罩期间无密码解锁，热键可直接收起。确定？";
            lbl.Location = new Point(20, 20);
            lbl.Size = new Size(310, 40);

            Button ok = new Button();
            ok.Text = "确定关闭";
            ok.Location = new Point(145, 70);
            ok.Size = new Size(90, 25);
            ok.DialogResult = DialogResult.OK;

            Button cancel = new Button();
            cancel.Text = "取消";
            cancel.Location = new Point(245, 70);
            cancel.Size = new Size(75, 25);
            cancel.DialogResult = DialogResult.Cancel;

            dlg.Controls.Add(lbl);
            dlg.Controls.Add(ok);
            dlg.Controls.Add(cancel);
            dlg.AcceptButton = ok;
            dlg.CancelButton = cancel;

            if (dlg.ShowDialog() == DialogResult.OK)
            {
                Password = "";
                if (_inputBlocker != null) _inputBlocker.UpdatePassword("");
                string delError = null;
                try
                {
                    string pwdPath = Path.Combine(AppDir, "password.txt");
                    if (File.Exists(pwdPath)) File.Delete(pwdPath);
                }
                catch (Exception ex) { delError = ex.Message; }
                if (delError != null)
                {
                    Log("关闭密码：内存已清除，但删除 password.txt 失败：" + delError);
                    MessageBox.Show("密码已在本次运行中关闭，但删除 password.txt 失败：\n" + delError +
                        "\n\n重启后旧密码仍会生效，请手动删除该文件。", "密码文件未删除",
                        MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
                // 无密码时，依赖密码的功能全部关闭
                if (BlockMouse)
                {
                    BlockMouse = false;
                    Log("鼠标屏蔽已联动关闭（无密码时屏蔽鼠标会导致无法解锁）。");
                }
                if (ScreenOff)
                {
                    ScreenOff = false;
                    Log("灭屏已联动关闭（无密码时灭屏会导致无法解锁）。");
                }
                if (IsShown) { Hide(); Show(); }
                Log("密码已关闭。");
                SaveSettings();
                RebuildMenu();
            }
            dlg.Dispose();
        }
        catch (Exception ex)
        {
            Log("关闭密码异常：" + ex.Message);
        }
        finally
        {
            if (_inputBlocker != null) _inputBlocker.PassThrough = wasPassThrough;
        }
    }
}
'@

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition $src -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing'

[Native]::SetProcessDPIAware() | Out-Null

if ($CompileOnly) {
    Write-Host 'OK: 代码编译通过。'
    exit 0
}

function Read-MaskTextFile {
    param([string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return [Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
    }
    $strict = New-Object System.Text.UTF8Encoding($false, $true)
    try {
        return $strict.GetString($bytes)
    }
    catch {
        try { return ([Text.Encoding]::GetEncoding(936)).GetString($bytes) }
        catch { return [Text.Encoding]::Default.GetString($bytes) }
    }
}

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }

# 查找配置文件：优先英文名，兼容旧中文名
function Find-ConfigFile {
    param([string]$EngName, [string]$CnName)
    $eng = Join-Path $scriptDir $EngName
    $cn = Join-Path $scriptDir $CnName
    if (Test-Path -LiteralPath $eng) { return $eng }
    if (Test-Path -LiteralPath $cn) { return $cn }
    return $eng  # 默认用英文名（可能不存在，由调用方处理）
}

$textFile = Find-ConfigFile 'overlay-text.txt' '遮罩文字.txt'
$textFromFile = $false
if (-not $Text -and (Test-Path -LiteralPath $textFile)) {
    $fileText = Read-MaskTextFile -Path $textFile
    if (-not [string]::IsNullOrWhiteSpace($fileText)) {
        $Text = $fileText.Trim()
        $textFromFile = $true
    }
}

# 密码文件优先于命令行 -Password 参数
$pwdFile = Find-ConfigFile 'password.txt' '密码.txt'
if (Test-Path -LiteralPath $pwdFile) {
    $filePwd = Read-MaskTextFile -Path $pwdFile
    if ($filePwd -ne $null -and $filePwd.Trim() -ne '') {
        $Password = $filePwd.Trim()
    } elseif ($filePwd -ne $null -and $filePwd.Trim() -eq '') {
        $Password = ''
    }
}

# 密码只允许数字/字母（统一小写）：遮罩期间键盘被吞、没有输入法，符号和大写永远打不出来
if ($null -eq $Password) { $Password = '' }
$pwdRaw = [string]$Password
$Password = ($pwdRaw -replace '[^0-9A-Za-z]', '').ToLowerInvariant()
if ($pwdRaw -cne $Password) {
    Write-Warning "[隐私屏] 密码包含无法键入的字符（只支持数字和英文字母），已按 '$Password' 生效。"
}

[PrivacyEngine]::AppDir = $scriptDir

# 日志路径先就绪：这样"配置读取失败"也写得进日志
$logFile = Find-ConfigFile 'privacy-screen.log' '隐私屏日志.txt'
[PrivacyEngine]::LogPath = $logFile

# 先从配置文件加载上次保存的开关状态
[PrivacyEngine]::LoadSettings()

# 命令行明确传递的参数覆盖配置文件的值
if ($PSBoundParameters.ContainsKey('Mode')) { [PrivacyEngine]::Mode = $Mode }
if ($PSBoundParameters.ContainsKey('Hotkey')) { [PrivacyEngine]::Hotkey = $Hotkey }
# 命令行显式给了 -ImagePath 才覆盖配置里的；否则保留 settings.conf 里记住的图片
if ($PSBoundParameters.ContainsKey('ImagePath')) { [PrivacyEngine]::ImagePath = $ImagePath }
[PrivacyEngine]::CustomText = $Text
[PrivacyEngine]::Password = $Password
if ($PSBoundParameters.ContainsKey('ScreenOff')) { [PrivacyEngine]::ScreenOff = $ScreenOff.IsPresent }
if ($PSBoundParameters.ContainsKey('DimBrightness')) { [PrivacyEngine]::DimBrightness = $DimBrightness.IsPresent }
if ($PSBoundParameters.ContainsKey('EatClicks')) { [PrivacyEngine]::EatClicks = $EatClicks.IsPresent }
if ($PSBoundParameters.ContainsKey('BlockMouse')) { [PrivacyEngine]::BlockMouse = $BlockMouse }
if ($PSBoundParameters.ContainsKey('BlockTouchpad')) { [PrivacyEngine]::BlockTouchpad = $BlockTouchpad }
if ($PSBoundParameters.ContainsKey('AntiBurn')) { [PrivacyEngine]::AntiBurn = $AntiBurn }
if ($PSBoundParameters.ContainsKey('RemoteDetect')) { [PrivacyEngine]::RemoteDetect = $RemoteDetect }
if ($PSBoundParameters.ContainsKey('RemoteHideOverlay')) { [PrivacyEngine]::RemoteHideOverlay = $RemoteHideOverlay }

# -KeyboardOnly：只吞键盘，鼠标/触控板/点击全部放行
if ($KeyboardOnly) {
    [PrivacyEngine]::BlockMouse = $false
    [PrivacyEngine]::BlockTouchpad = $false
    [PrivacyEngine]::EatClicks = $false
    if ([string]::IsNullOrEmpty([PrivacyEngine]::Password)) {
        Write-Warning '[隐私屏] -KeyboardOnly 需要先设密码（password.txt 或 -Password），否则键盘不会被屏蔽：没密码还吞键，就没有任何解锁途径。'
    }
}

# 设置冲突统一收口（灭屏/鼠标屏蔽/防烧屏/图片缺图/远控依赖等）
# 见 [PrivacyEngine]::NormalizeConflicts()：互相矛盾的项会自动关闭并写日志，避免"选了A实际跑B"
$__hadBlockMouse = [PrivacyEngine]::BlockMouse
[PrivacyEngine]::RemoteEndPolls = [int][Math]::Max(1, [Math]::Ceiling($RemoteEndDelaySec / 1.5))
[PrivacyEngine]::RemoteProcesses = $RemoteProcesses
[RemoteSession]::SessionWindowClasses = $RemoteSessionClasses

# 日志路径就绪后再收口，保证每一项自动关闭都写进日志
[PrivacyEngine]::NormalizeConflicts()
if ($__hadBlockMouse -and -not [PrivacyEngine]::BlockMouse) {
    Write-Warning '[隐私屏] 未设置密码，鼠标屏蔽已自动关闭（否则没有任何解锁方式）。'
}

$touchpadIdFile = Find-ConfigFile 'touchpad-device.txt' '触控板设备.txt'
[Touchpad]::DeviceIdFile = $touchpadIdFile
if (Test-Path -LiteralPath $touchpadIdFile) {
    try { [Touchpad]::DeviceId = (Get-Content -LiteralPath $touchpadIdFile -Raw).Trim() } catch { }
}
if ($TouchpadMode -eq 'off') { [PrivacyEngine]::BlockTouchpad = $false }
elseif ($TouchpadMode -eq 'device') { [Touchpad]::UseDeviceMode = $true }
elseif ($TouchpadMode -eq 'auto') { [Touchpad]::UseDeviceMode = (Test-Path -LiteralPath $touchpadIdFile) }

if ($SetupTouchpadDevice -or $RemoveTouchpadDevice) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Write-Host '[隐私屏] 需要管理员权限操作"禁用/启用触控板"的计划任务，正在申请提权（会弹 UAC）...'
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
        if ($SetupTouchpadDevice) { $argList += '-SetupTouchpadDevice' } else { $argList += '-RemoveTouchpadDevice' }
        if ($TouchpadInstanceId) { $argList += @('-TouchpadInstanceId', $TouchpadInstanceId) }
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argList
        exit 0
    }

    if ($RemoveTouchpadDevice) {
        & schtasks /delete /tn 'PrivacyScreen-TouchpadOff' /f 2>$null | Out-Null
        & schtasks /delete /tn 'PrivacyScreen-TouchpadOn' /f 2>$null | Out-Null
        Remove-Item -LiteralPath $touchpadIdFile -ErrorAction SilentlyContinue
        Write-Host '[隐私屏] 已删除触控板计划任务并清除设备记录。'
        exit 0
    }

    $id = $TouchpadInstanceId
    if (-not $id) {
        $cands = @(Get-PnpDevice -Class Mouse, HIDClass -ErrorAction SilentlyContinue |
            Where-Object { $_.FriendlyName -match '触控板|触摸板|touch ?pad|I2C HID|精密' })
        if ($cands.Count -eq 0) {
            Write-Warning '[隐私屏] 没找到触控板设备。请用 -TouchpadInstanceId "设备实例ID" 手动指定（设备管理器 -> 触控板 -> 属性 -> 详细信息 -> 设备实例路径）。'
            exit 1
        }
        Write-Host '候选触控板设备：'
        $i = 0
        foreach ($c in $cands) { Write-Host ("  [{0}] {1}  {2}  ({3})" -f $i, $c.FriendlyName, $c.InstanceId, $c.Status); $i++ }
        $id = $cands[0].InstanceId
        Write-Host "选用第 0 项：$id"
    }

    Set-Content -LiteralPath $touchpadIdFile -Value $id -Encoding UTF8
    $trOff = 'pnputil /disable-device "' + $id + '"'
    $trOn = 'pnputil /enable-device "' + $id + '"'
    & schtasks /create /tn 'PrivacyScreen-TouchpadOff' /tr $trOff /sc once /st 00:00 /rl highest /f | Out-Null
    & schtasks /create /tn 'PrivacyScreen-TouchpadOn' /tr $trOn /sc once /st 00:00 /rl highest /f | Out-Null
    Write-Host ''
    Write-Host '[隐私屏] 完成：已建立两个计划任务（禁用/启用触控板设备），设备记录写入 触控板设备.txt。'
    Write-Host '         之后启动隐私屏会自动以设备级方式禁用触控板，无需再提权。'
    Write-Host '         想撤销：privacy-screen.ps1 -RemoveTouchpadDevice'
    exit 0
}

if ($ScanRemote) {
    [RemoteSession]::ProcessList = $RemoteProcesses
    Write-Host ''
    Write-Host ([RemoteSession]::Scan())
    exit 0
}

if ($FixTouchpad) {
    [Touchpad]::Restore()
    if ([Touchpad]::UseDeviceMode -and [Touchpad]::DeviceModeConfigured()) {
        Write-Host '[隐私屏] 正在通过计划任务启用触控板设备...'
        if ([Touchpad]::DeviceEnable()) { Write-Host '[隐私屏] 触控板设备已恢复可用。' }
        else { Write-Warning '[隐私屏] 启用任务执行后设备仍不可用，请到 设置 -> 蓝牙和其他设备 -> 触控板 手动打开，或设备管理器里启用。' }
    }
    else {
        Write-Host '[隐私屏] 已把注册表开关恢复为开启（若仍无效，请到 设置 -> 蓝牙和其他设备 -> 触控板 里手动打开）。'
    }
    $st = ''
    if ([Touchpad]::DeviceUsable([ref]$st)) { Write-Host "[隐私屏] 设备状态：可用（$st）" } else { Write-Host "[隐私屏] 设备状态：不可用（$st）" }
    exit 0
}

if ($SelfTest) {
    Write-Host ''
    Write-Host '正在自检：屏幕右下角会出现一个约 2 秒的粉色测试色块（请确认你能看到它）。'
    Write-Host ''
    Write-Host ([PrivacyEngine]::SelfTest())
    exit 0
}

if ($DemoMs -gt 0) {
    Write-Host ''
    Write-Host "[隐私屏] 演示模式：遮罩显示 $($DemoMs / 1000) 秒后自动隐藏并退出。"
    [PrivacyEngine]::Demo($DemoMs)
    exit 0
}

if ($Replace) {
    try {
        Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction Stop |
            Where-Object { $_.CommandLine -and $_.CommandLine -like '*privacy-screen.ps1*' -and $_.ProcessId -ne $PID } |
            ForEach-Object {
                Write-Host "[隐私屏] 结束旧实例 PID=$($_.ProcessId)"
                Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
            }
        Start-Sleep -Milliseconds 1000
    }
    catch {
        Write-Warning "[隐私屏] 未能自动结束旧实例（无法查询进程列表）：$($_.Exception.Message)"
        Write-Warning '           可手动：Ctrl+Alt+Del -> 任务管理器 -> 结束 Windows PowerShell。'
    }
}

if (-not [PrivacyEngine]::TryAcquireSingleInstance()) {
    Write-Host '[隐私屏] 已有实例在运行（可能是旧版本）。'
    Write-Host '         想用当前版本替换它：加 -Replace 参数，或先退出托盘里的旧实例。'
    exit 1
}

if ($Mode -eq 'image' -and -not $ImagePath) {
    Write-Warning '[隐私屏] 模式为 image 但未提供 -ImagePath，将显示纯色遮罩。'
}

$build = [Environment]::OSVersion.Version.Build
if ($build -lt 19041) {
    Write-Warning "[隐私屏] 当前系统版本 ($build) 低于 Windows 10 2004 (19041)：截图豁免可能不生效，遮罩可能出现在软件截图里。"
}

Write-Host ''
Write-Host '[隐私屏] 已启动（当前未遮罩）'
Write-Host "  模式       : $Mode"
Write-Host "  热键       : $([PrivacyEngine]::Hotkey) (显示/收起遮罩；设了密码时遮罩中按它不会收起)"
if ($Password) { Write-Host "  密码       : 已设置（开始遮罩前会要求先输入一遍确认，遮罩中键入即可解锁）" }
if ($Text) {
    if ($textFromFile) { Write-Host '  自定义文字 : 已从 遮罩文字.txt 读取' }
    else { Write-Host '  自定义文字 : 已设置（命令行 -Text）' }
}
if ($ScreenOff) { Write-Host '  屏幕断电   : 开启（遮罩显示时同时关闭显示器电源）' }
if ($DimBrightness) { Write-Host '  亮度归零   : 开启（隐藏时自动恢复）' }
if ([PrivacyEngine]::EatClicks) { Write-Host '  拦截鼠标   : 开启（注意：AI 的鼠标操作也会被挡）' }
if ([PrivacyEngine]::BlockMouse) { Write-Host '  屏蔽鼠标   : 开启（真人鼠标/触控板指针在遮罩期间完全无响应，AI 注入输入放行）' }
else { Write-Host '  屏蔽鼠标   : 关闭（-KeyboardOnly：鼠标指针/点击/滚轮照常可用）' }
if ([PrivacyEngine]::BlockTouchpad) {
    if ([Touchpad]::UseDeviceMode) { Write-Host '  屏蔽触控板 : 开启（设备级禁用：指针 + 三指/四指手势全部失效，解锁自动恢复）' }
    else { Write-Host '  屏蔽触控板 : 开启（注册表开关：对三指手势可能无效，建议配置 -SetupTouchpadDevice）' }
}
if ($RemoteDetect) {
    if ($RemoteHideOverlay) { Write-Host "  远程控制   : 开启（检测到 $RemoteProcesses 被控时自动收起遮罩，断开 ${RemoteEndDelaySec}s 后自动重新盖上）" }
    else { Write-Host "  远程控制   : 开启（检测到 $RemoteProcesses 被控时放行鼠标键盘，遮罩保持）" }
}
if ($AntiBurn) { Write-Host '  防烧屏     : 开启（文字/画面每 20 秒轻微漂移 + 背景亮度微变）' }
if ($HideConsole) { Write-Host '  隐藏窗口   : 开启（控制台窗口即将隐藏）' }
Write-Host '  托盘图标   : 右键 → 『开始遮罩…』→ 输入密码确认 → 查看解锁方式 → 开始遮罩'
Write-Host "  运行日志   : $(Split-Path -Leaf $logFile)（记录钩子/触控板/远控/开关操作，排查用）"
Write-Host ''
Write-Host '紧急退出：Ctrl+Alt+Del -> 任务管理器 -> 结束 Windows PowerShell（该组合键不受屏蔽影响）'
Write-Host ''
Write-Host '原理：遮罩窗口设置了 WDA_EXCLUDEFROMCAPTURE —— 物理屏幕上可见，'
Write-Host '      但会被 Windows 从软件截图里剔除，AI 截图看到的是真实桌面。'
Write-Host ''

if ($HideConsole) {
    [Native]::ShowWindow([Native]::GetConsoleWindow(), 0) | Out-Null
}

# 启动自愈：上次若被强杀，触控板可能还停在禁用状态，这里先恢复
if ([Touchpad]::UseDeviceMode -and [Touchpad]::DeviceModeConfigured()) {
    $st = ''
    if (-not [Touchpad]::DeviceUsable([ref]$st)) {
        Write-Host "[隐私屏] 触控板当前不可用（$st），正在恢复..."
        if ([Touchpad]::DeviceEnable()) { Write-Host '[隐私屏] 触控板已恢复可用。' }
        else { Write-Warning '[隐私屏] 恢复失败，请运行 恢复触控板.cmd。' }
    }
}

[PrivacyEngine]::Start($StartHidden.IsPresent)
