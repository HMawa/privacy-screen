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
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -KeyboardOnly
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Settings
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -SelfTest
   powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -CompileOnly

 退出：托盘右键"退出"，或控制台『退出程序』；紧急时 Ctrl+Alt+Del -> 任务管理器结束 powershell。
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
    # 启动时只驻留托盘、不显示控制台（兼容旧用法；默认会显示控制台）
    [switch]$StartHidden,
    [switch]$SelfTest,
    [switch]$CompileOnly,
    [switch]$HideConsole,
    # 兼容参数：现在启动默认就显示控制台，此参数等价于默认行为
    [switch]$Settings,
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

    // 控制面板的深色标题栏（Win10 2004+ 是 20，旧版本 19；失败保持系统默认）
    public const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
    public const int DWMWA_USE_IMMERSIVE_DARK_MODE_OLD = 19;

    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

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

    /// <summary>界面里实时改文字：只更新文字并重绘，不重建窗口（避免遮罩闪烁、输入钩子断档）。</summary>
    public void SetCustomText(string text)
    {
        _customText = NormalizeText(text);
        _lastText = "";
        _lastTextRect = Rectangle.Empty;
        Invalidate();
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

// ---------- 图形界面：现代化控制面板 ----------
// 纯代码绘制的暗色主题（不依赖设计器/第三方库）；所有开关仍走 PrivacyEngine 的统一方法，
// 与托盘菜单共用校验 / 日志 / 持久化。

public static class UiTheme
{
    // 柔光玻璃配色：深炭底 + 半透明白色玻璃层；状态用红/绿，不再使用"AI 紫"。
    public static readonly Color Bg = Color.FromArgb(13, 15, 18);
    public static readonly Color Card = Color.FromArgb(21, 24, 30);
    public static readonly Color CardBorder = Color.FromArgb(16, 255, 255, 255);
    public static readonly Color Text = Color.FromArgb(234, 239, 246);
    public static readonly Color Muted = Color.FromArgb(146, 154, 167);
    public static readonly Color Faint = Color.FromArgb(101, 108, 121);
    public static readonly Color Accent = Color.FromArgb(226, 232, 241);
    public static readonly Color AccentHover = Color.FromArgb(244, 248, 255);
    public static readonly Color AccentPressed = Color.FromArgb(200, 208, 220);
    public static readonly Color AccentSoft = Color.FromArgb(18, 255, 255, 255);
    public static readonly Color Selection = Color.FromArgb(20, 255, 255, 255);
    public static readonly Color TrackOff = Color.FromArgb(52, 58, 69);
    public static readonly Color RowHover = Color.FromArgb(10, 255, 255, 255);
    public static readonly Color Ghost = Color.FromArgb(6, 255, 255, 255);
    public static readonly Color Success = Color.FromArgb(66, 208, 146);   // 绿：遮罩中 / 开启
    public static readonly Color Warning = Color.FromArgb(226, 170, 96);
    public static readonly Color InputBg = Color.FromArgb(17, 20, 25);
    public static readonly Color Divider = Color.FromArgb(14, 255, 255, 255);
    public static readonly Color On = Color.FromArgb(66, 208, 146);
    public static readonly Color Off = Color.FromArgb(231, 93, 93);        // 红：未遮罩 / 关闭 / 危险

    // 字体缓存：面板反复开关时复用同一批 Font 对象，避免每个实例都新建字体造成 GDI 对象累积。
    private static readonly System.Collections.Generic.Dictionary<string, Font> FontCache =
        new System.Collections.Generic.Dictionary<string, Font>();

    public static Font FontRegular(float size) { return GetFont(size, false); }
    public static Font FontBold(float size) { return GetFont(size, true); }

    private static Font GetFont(float size, bool bold)
    {
        string key = size.ToString("0.0", System.Globalization.CultureInfo.InvariantCulture) + (bold ? "b" : "r");
        lock (FontCache)
        {
            Font f;
            if (FontCache.TryGetValue(key, out f) && f != null) return f;
            f = MakeFont(size, bold);
            FontCache[key] = f;
            return f;
        }
    }

    private static Font MakeFont(float size, bool bold)
    {
        try { return new Font("Microsoft YaHei UI", size, bold ? FontStyle.Bold : FontStyle.Regular); }
        catch { return new Font(FontFamily.GenericSansSerif, size, bold ? FontStyle.Bold : FontStyle.Regular); }
    }
}

public static class UiDraw
{
    public static System.Drawing.Drawing2D.GraphicsPath RoundRect(Rectangle r, int radius)
    {
        System.Drawing.Drawing2D.GraphicsPath p = new System.Drawing.Drawing2D.GraphicsPath();
        int d = radius * 2;
        if (r.Width < d || r.Height < d)
        {
            p.AddRectangle(r);
            return p;
        }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    public static void FillRound(Graphics g, Rectangle r, int radius, Color color)
    {
        using (System.Drawing.Drawing2D.GraphicsPath p = RoundRect(r, radius))
        using (SolidBrush b = new SolidBrush(color)) { g.FillPath(b, p); }
    }

    public static void StrokeRound(Graphics g, Rectangle r, int radius, Color color, float width)
    {
        using (System.Drawing.Drawing2D.GraphicsPath p = RoundRect(r, radius))
        using (Pen pen = new Pen(color, width)) { g.DrawPath(pen, p); }
    }

    // 垂直渐变填充（柔光玻璃的"上亮下暗"）
    public static void FillGradientRound(Graphics g, Rectangle r, int radius, Color top, Color bottom)
    {
        Rectangle gr = new Rectangle(r.X, r.Y, Math.Max(2, r.Width), Math.Max(2, r.Height + 1));
        using (System.Drawing.Drawing2D.GraphicsPath p = RoundRect(r, radius))
        using (System.Drawing.Drawing2D.LinearGradientBrush b =
            new System.Drawing.Drawing2D.LinearGradientBrush(gr, top, bottom, 90f)) { g.FillPath(b, p); }
    }

    // 半个像素级的柔光描边：外侧一圈淡光
    public static void SoftEdge(Graphics g, Rectangle r, int radius, Color color, int alpha)
    {
        Rectangle rr = r; rr.Inflate(1, 1);
        StrokeRound(g, rr, radius + 1, Color.FromArgb(alpha, color), 1f);
    }
}

public class ModernCard : Panel
{
    public int Radius = 12;

    public ModernCard()
    {
        DoubleBuffered = true;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = UiTheme.Bg;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        float sc = DeviceDpi / 96f;
        int radius = Math.Max(4, (int)(Radius * sc));
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        UiDraw.FillRound(e.Graphics, r, radius, UiTheme.Card);
        UiDraw.FillGradientRound(e.Graphics, r, radius, Color.FromArgb(14, 255, 255, 255), Color.FromArgb(4, 255, 255, 255));
        UiDraw.StrokeRound(e.Graphics, r, radius, UiTheme.CardBorder, 1f);
        using (Pen hp = new Pen(Color.FromArgb(24, 255, 255, 255), 1f))
            e.Graphics.DrawLine(hp, r.X + (int)(14 * sc), r.Y + 1, r.Right - (int)(15 * sc), r.Y + 1);
        // 标题前的白色短竖条：随 DPI 缩放，避免 150% 下贴边
        int bx = (int)(19 * sc), by = (int)(12 * sc);
        int bw = Math.Max(2, (int)(3 * sc)), bh = (int)(12 * sc);
        UiDraw.FillRound(e.Graphics, new Rectangle(bx, by, bw, bh), Math.Max(1, (int)(1 * sc)), Color.FromArgb(150, 255, 255, 255));
    }
}

public class ModernButton : Button
{
    public bool Primary;
    public bool Danger;
    private bool _hover;
    private bool _pressed;

    public ModernButton()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        BackColor = UiTheme.Card;
        ForeColor = UiTheme.Text;
        Cursor = Cursors.Hand;
        TabStop = true;
    }

    protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { _hover = false; _pressed = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { _pressed = true; Invalidate(); base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { _pressed = false; Invalidate(); base.OnMouseUp(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
    protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        Color fill, border, text;
        if (!Enabled)
        {
            fill = Color.FromArgb(6, 255, 255, 255);
            border = Color.FromArgb(10, 255, 255, 255);
            text = UiTheme.Faint;
        }
        else if (Primary && Danger)
        {
            fill = Color.FromArgb(_pressed ? 86 : (_hover ? 66 : 44), UiTheme.Off);
            border = Color.FromArgb(_hover ? 190 : 130, UiTheme.Off);
            text = Color.FromArgb(255, 214, 214);
        }
        else if (Primary)
        {
            fill = Color.FromArgb(_pressed ? 84 : (_hover ? 62 : 44), UiTheme.On);
            border = Color.FromArgb(_hover ? 200 : 140, UiTheme.On);
            text = Color.FromArgb(186, 255, 226);
        }
        else if (Danger)
        {
            fill = Color.FromArgb(_hover ? 26 : 16, UiTheme.Off);
            border = Color.FromArgb(_hover ? 120 : 78, UiTheme.Off);
            text = Color.FromArgb(240, 170, 170);
        }
        else
        {
            fill = Color.FromArgb(_pressed ? 22 : (_hover ? 14 : 8), 255, 255, 255);
            border = Color.FromArgb(_hover ? 30 : 18, 255, 255, 255);
            text = UiTheme.Text;
        }
        UiDraw.FillRound(e.Graphics, r, 8, fill);
        UiDraw.StrokeRound(e.Graphics, r, 8, border, 1f);
        using (Pen hp = new Pen(Color.FromArgb(26, 255, 255, 255), 1f))
            e.Graphics.DrawLine(hp, r.X + 10, r.Y + 1, r.Right - 11, r.Y + 1);

        TextRenderer.DrawText(e.Graphics, Text, Font, r,
            text, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
        if (Focused && ShowFocusCues)
        {
            Rectangle fr = r;
            fr.Inflate(-5, -5);
            ControlPaint.DrawFocusRectangle(e.Graphics, fr, text, fill);
        }
    }
}

public class ModernToggle : Control
{
    private bool _checked;
    private bool _hover;

    public event EventHandler CheckedChanged;

    public bool Checked
    {
        get { return _checked; }
        set
        {
            if (_checked == value) return;
            _checked = value;
            Invalidate();
            if (CheckedChanged != null) CheckedChanged(this, EventArgs.Empty);
        }
    }

    public ModernToggle()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.UserPaint | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
        BackColor = UiTheme.Card;
        Size = new Size(44, 22);
        Cursor = Cursors.Hand;
        TabStop = true;
        AccessibleRole = AccessibleRole.CheckButton;
    }

    protected override void OnClick(EventArgs e)
    {
        if (Enabled) Checked = !Checked;
        base.OnClick(e);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (Enabled && e.KeyCode == Keys.Space) { Checked = !Checked; e.Handled = true; }
        base.OnKeyDown(e);
    }

    protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { _hover = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
    protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        int h = Math.Max(18, Height);
        int trackH = h - 2;
        Rectangle track = new Rectangle(1, 1, Math.Max(28, Width - 2), trackH);
        int tr = trackH / 2;

        // 轨道：开启时绿色实心（状态色），关闭时半透明白色玻璃
        if (!Enabled)
        {
            UiDraw.FillRound(e.Graphics, track, tr, Color.FromArgb(24, 255, 255, 255));
        }
        else if (_checked)
        {
            UiDraw.FillRound(e.Graphics, track, tr, UiTheme.On);
            UiDraw.SoftEdge(e.Graphics, track, tr, UiTheme.On, _hover ? 90 : 55);
        }
        else
        {
            UiDraw.FillRound(e.Graphics, track, tr, Color.FromArgb(_hover ? 20 : 14, 255, 255, 255));
            UiDraw.StrokeRound(e.Graphics, track, tr, Color.FromArgb(_hover ? 26 : 18, 255, 255, 255), 1f);
        }

        int knob = Math.Max(10, trackH - 6);
        int kx = _checked ? track.Right - knob - 3 : track.X + 3;
        Rectangle knobRect = new Rectangle(kx, track.Y + 3, knob, knob);
        Color knobColor = !Enabled ? Color.FromArgb(118, 124, 136) : Color.White;
        using (SolidBrush sh = new SolidBrush(Color.FromArgb(45, 0, 0, 0)))
            e.Graphics.FillEllipse(sh, new Rectangle(knobRect.X, knobRect.Y + 1, knobRect.Width, knobRect.Height));
        using (SolidBrush b = new SolidBrush(knobColor))
            e.Graphics.FillEllipse(b, knobRect);

        if (Focused && ShowFocusCues)
        {
            Rectangle fr = track;
            fr.Inflate(2, 2);
            ControlPaint.DrawFocusRectangle(e.Graphics, fr, UiTheme.Text, BackColor);
        }
    }
}

public class ModernSegment : Control
{
    private static readonly Font SelectedFont = UiTheme.FontBold(9.5f);

    private bool _selected;
    private bool _hover;

    public string Value = "";
    public event EventHandler SelectedChanged;

    public bool Selected
    {
        get { return _selected; }
        set
        {
            if (_selected == value) return;
            _selected = value;
            Invalidate();
            if (SelectedChanged != null) SelectedChanged(this, EventArgs.Empty);
        }
    }

    public ModernSegment()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.UserPaint | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
        BackColor = UiTheme.Card;
        Cursor = Cursors.Hand;
        TabStop = true;
        Height = 32;
        AccessibleRole = AccessibleRole.RadioButton;
    }

    protected override void OnClick(EventArgs e)
    {
        if (!Selected) Selected = true;
        base.OnClick(e);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (e.KeyCode == Keys.Space || e.KeyCode == Keys.Enter)
        {
            if (!Selected) Selected = true;
            e.Handled = true;
        }
        base.OnKeyDown(e);
    }

    protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { _hover = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
    protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        Color fill, border, text;
        if (_selected)
        {
            fill = Color.FromArgb(18, 255, 255, 255);
            border = Color.FromArgb(30, 255, 255, 255);
            text = UiTheme.Text;
        }
        else
        {
            fill = Color.FromArgb(_hover ? 10 : 6, 255, 255, 255);
            border = Color.FromArgb(_hover ? 16 : 10, 255, 255, 255);
            text = UiTheme.Muted;
        }
        UiDraw.FillRound(e.Graphics, r, 8, fill);
        UiDraw.StrokeRound(e.Graphics, r, 8, border, 1f);
        TextRenderer.DrawText(e.Graphics, Text, _selected ? SelectedFont : Font, r, text,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
    }
}

public class ModernInput : Panel
{
    public TextBox Box;
    private bool _focused;
    private bool _multiline;

    public ModernInput(bool multiline)
    {
        _multiline = multiline;
        DoubleBuffered = true;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = UiTheme.Card;

        Box = new TextBox();
        Box.BorderStyle = BorderStyle.None;
        Box.BackColor = UiTheme.InputBg;
        Box.ForeColor = UiTheme.Text;
        Box.Multiline = multiline;
        if (multiline)
        {
            // 隐藏系统浅色滚动条（深色主题下太扎眼）；滚轮与光标仍可滚动
            Box.ScrollBars = ScrollBars.None;
            Box.AcceptsReturn = true;
        }
        Box.GotFocus += delegate { _focused = true; Invalidate(); };
        Box.LostFocus += delegate { _focused = false; Invalidate(); };
        Controls.Add(Box);
        LayoutBox();
    }

    private void LayoutBox()
    {
        int padX = 10;
        int padY = _multiline ? 8 : 6;
        Box.SetBounds(padX, padY, Math.Max(10, Width - padX * 2), Math.Max(10, Height - padY * 2));
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        LayoutBox();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        UiDraw.FillRound(e.Graphics, r, 8, UiTheme.InputBg);
        UiDraw.StrokeRound(e.Graphics, r, 8,
            _focused ? Color.FromArgb(44, 255, 255, 255) : Color.FromArgb(12, 255, 255, 255), 1f);
    }
}

// 品牌标志：玻璃底座 + 屏幕外框 + 绿色遮罩条。
// 用于窗口图标、托盘图标和标题角标，三处共用同一套比例，保证缩放后仍能辨认。
public static class UiIcon
{
    public static Bitmap MakeMark(int size)
    {
        Bitmap bmp = new Bitmap(size, size, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            g.Clear(Color.Transparent);
            float s = size;
            Rectangle tile = new Rectangle(0, 0, size - 1, size - 1);
            int radius = (int)Math.Max(3f, s * 0.27f);

            // 玻璃底座：深灰实底 + 上亮下暗的白色薄层
            UiDraw.FillRound(g, tile, radius, Color.FromArgb(34, 38, 46));
            UiDraw.FillGradientRound(g, tile, radius,
                Color.FromArgb(32, 255, 255, 255), Color.FromArgb(6, 255, 255, 255));
            UiDraw.StrokeRound(g, tile, radius, Color.FromArgb(52, 255, 255, 255), 1f);

            // 屏幕外框（白描边圆角矩形）
            Rectangle scr = new Rectangle((int)(s * 0.29f), (int)(s * 0.26f), (int)(s * 0.42f), (int)(s * 0.33f));
            int sr = (int)Math.Max(2f, s * 0.08f);
            UiDraw.StrokeRound(g, scr, sr, Color.FromArgb(236, 255, 255, 255), Math.Max(1.4f, s * 0.045f));

            // 遮罩条（状态绿）：横跨屏幕中部
            int bh = (int)Math.Max(2f, s * 0.13f);
            Rectangle bar = new Rectangle(scr.X - (int)(s * 0.05f), scr.Y + scr.Height / 2 - bh / 2,
                scr.Width + (int)(s * 0.1f), bh);
            UiDraw.FillRound(g, bar, bh / 2, UiTheme.On);
        }
        return bmp;
    }

    public static Icon CreateAppIcon()
    {
        using (Bitmap bmp = MakeMark(64))
        {
            IntPtr h = bmp.GetHicon();
            try { using (Icon tmp = Icon.FromHandle(h)) { return (Icon)tmp.Clone(); } }
            finally { Native.DestroyIcon(h); }
        }
    }

    public static Icon CreateTrayIcon()
    {
        using (Bitmap bmp = MakeMark(32))
        {
            IntPtr h = bmp.GetHicon();
            try { using (Icon tmp = Icon.FromHandle(h)) { return (Icon)tmp.Clone(); } }
            finally { Native.DestroyIcon(h); }
        }
    }
}

public class ModernBadge : Control
{
    public string Glyph = "";

    public ModernBadge()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = UiTheme.Bg;
        Size = new Size(46, 46);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        float s = Math.Min(Width, Height);
        Rectangle tile = new Rectangle(1, 1, (int)(s - 2), (int)(s - 2));
        int radius = (int)Math.Max(3f, s * 0.27f);
        UiDraw.SoftEdge(e.Graphics, tile, radius, UiTheme.On, 22);
        UiDraw.FillRound(e.Graphics, tile, radius, Color.FromArgb(34, 38, 46));
        UiDraw.FillGradientRound(e.Graphics, tile, radius,
            Color.FromArgb(30, 255, 255, 255), Color.FromArgb(6, 255, 255, 255));
        UiDraw.StrokeRound(e.Graphics, tile, radius, Color.FromArgb(52, 255, 255, 255), 1f);

        float k = s;
        Rectangle scr = new Rectangle((int)(k * 0.29f), (int)(k * 0.26f), (int)(k * 0.42f), (int)(k * 0.33f));
        int sr = (int)Math.Max(2f, k * 0.08f);
        UiDraw.StrokeRound(e.Graphics, scr, sr, Color.FromArgb(236, 255, 255, 255), Math.Max(1.4f, k * 0.045f));
        int bh = (int)Math.Max(2f, k * 0.13f);
        Rectangle bar = new Rectangle(scr.X - (int)(k * 0.05f), scr.Y + scr.Height / 2 - bh / 2,
            scr.Width + (int)(k * 0.1f), bh);
        UiDraw.FillRound(e.Graphics, bar, bh / 2, UiTheme.On);
    }
}

public class ModernPill : Control
{
    public Color Fill = Color.FromArgb(26, 231, 93, 93);
    public Color TextColor = UiTheme.Muted;
    public Color BorderColor = Color.FromArgb(70, 255, 255, 255);

    public ModernPill()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = UiTheme.Bg;
        Size = new Size(124, 30);
        Font = UiTheme.FontBold(9f);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        UiDraw.FillRound(e.Graphics, r, Height / 2, Fill);
        UiDraw.StrokeRound(e.Graphics, r, Height / 2, BorderColor, 1f);
        using (Pen hp = new Pen(Color.FromArgb(22, 255, 255, 255), 1f))
            e.Graphics.DrawLine(hp, r.X + 16, r.Y + 1, r.Right - 17, r.Y + 1);
        TextRenderer.DrawText(e.Graphics, Text, Font, r, TextColor,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
    }
}

public class ControlPanelForm : Form
{
    private ModernPill _statusPill;
    private ModernButton _primaryButton;

    private ModernSegment _segMaintenance;
    private ModernSegment _segBlack;
    private ModernSegment _segLockstyle;
    private ModernSegment _segImage;
    private Label _imageLabel;

    private ModernInput _textInput;

    private ModernToggle _blockMouse;
    private ModernToggle _blockTouchpad;
    private ModernToggle _eatClicks;
    private ModernToggle _dim;
    private ModernToggle _antiBurn;
    private ModernToggle _screenOff;
    private ModernToggle _remoteDetect;
    private ModernToggle _remoteHide;

    private Label _pwdLabel;
    private ModernButton _clearPwdButton;
    private ModernInput _hotkeyInput;
    private Label _remoteStatus;
    private Label _footerHint;

    private System.Windows.Forms.Timer _statusTimer;
    private System.Windows.Forms.Timer _textSaveTimer;
    private System.Windows.Forms.Timer _flashTimer;
    private ToolTip _tips;
    private bool _loading;
    private bool _textDirty;

    public ControlPanelForm()
    {
        Text = "隐私屏 · 控制台";
        // 关掉 WinForms 自带的 DPI 缩放：关键是不要设 AutoScaleDimensions（设了它，句柄创建时还会再缩一次子控件），
        // 本项目全是绝对像素布局，构造完控件后由 ApplyDpiScaling 按系统 DPI 手动等比缩放。
        AutoScaleMode = AutoScaleMode.None;
        ClientSize = new Size(940, 636);
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = UiTheme.Bg;
        ForeColor = UiTheme.Text;
        Font = UiTheme.FontRegular(9.5f);
        Icon = UiIcon.CreateAppIcon();
        KeyPreview = true;
        DoubleBuffered = true;
        _tips = new ToolTip();

        BuildHeader();
        BuildMaskCard();
        BuildTextCard();
        BuildOptionsCard();
        BuildRemoteCard();
        BuildAuthCard();
        BuildToolsCard();
        BuildFooter();

        _statusTimer = new System.Windows.Forms.Timer();
        _statusTimer.Interval = 1000;
        _statusTimer.Tick += delegate { RefreshStatusText(); };
        _statusTimer.Start();

        _textSaveTimer = new System.Windows.Forms.Timer();
        _textSaveTimer.Interval = 500;
        _textSaveTimer.Tick += delegate
        {
            _textSaveTimer.Stop();
            PrivacyEngine.SaveCustomText();
            _textDirty = false;
        };

        RefreshFromEngine();
        ApplyDpiScaling();
    }

    // 按系统 DPI 手动等比缩放：窗体、卡片、按钮、标签都乘同一比例。
    // 用逐控件改 Location/Size 而不是 Control.Scale()，避免与 WinForms 自身的缩放叠加。
    private void ApplyDpiScaling()
    {
        float dpi = 96f;
        try { using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) dpi = g.DpiX; }
        catch { }
        float factor = dpi / 96f;
        if (factor <= 1.01f) return;
        ScaleTree(this, factor);
        ClientSize = new Size((int)Math.Round(940 * factor), (int)Math.Round(636 * factor));
    }

    private static void ScaleTree(Control parent, float factor)
    {
        foreach (Control c in parent.Controls)
        {
            c.Location = new Point((int)Math.Round(c.Left * factor), (int)Math.Round(c.Top * factor));
            c.Size = new Size(Math.Max(1, (int)Math.Round(c.Width * factor)),
                              Math.Max(1, (int)Math.Round(c.Height * factor)));
            ScaleTree(c, factor);
        }
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        try
        {
            // 深色标题栏（Windows 10 2004+ 用 20，旧版本用 19；失败就保持系统默认）
            int dark = 1;
            if (Native.DwmSetWindowAttribute(Handle, Native.DWMWA_USE_IMMERSIVE_DARK_MODE, ref dark, 4) != 0)
                Native.DwmSetWindowAttribute(Handle, Native.DWMWA_USE_IMMERSIVE_DARK_MODE_OLD, ref dark, 4);
        }
        catch { }
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        // 关闭主界面 = 收起到托盘继续运行；真正退出走『退出程序』或托盘『退出』
        if (e.CloseReason == CloseReason.UserClosing && !PrivacyEngine.IsShuttingDown)
        {
            e.Cancel = true;
            Hide();
            PrivacyEngine.ShowTrayHint();
            return;
        }
        base.OnFormClosing(e);
    }

    // Esc = 收起到托盘；Enter 在非输入框聚焦时 = 触发主操作（开始/停止遮罩）
    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (keyData == Keys.Escape)
        {
            Hide();
            PrivacyEngine.ShowTrayHint();
            return true;
        }
        if (keyData == Keys.Enter && !(ActiveControl is TextBox) && !(ActiveControl is ModernInput))
        {
            _primaryButton.PerformClick();
            return true;
        }
        return base.ProcessCmdKey(ref msg, keyData);
    }

    // 环境柔光：左上绿色、右下红色两团很淡的径向光，透过卡片间隙可见。
    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        DrawAmbientGlow(e.Graphics, new Rectangle(-140, -180, 640, 440), ClientRectangle, UiTheme.On, 16);
        DrawAmbientGlow(e.Graphics, new Rectangle(540, 380, 560, 420), ClientRectangle, UiTheme.Off, 12);
    }

    private static void DrawAmbientGlow(Graphics g, Rectangle glow, Rectangle full, Color color, int alpha)
    {
        using (System.Drawing.Drawing2D.GraphicsPath p = new System.Drawing.Drawing2D.GraphicsPath())
        {
            p.AddEllipse(glow);
            using (System.Drawing.Drawing2D.PathGradientBrush b = new System.Drawing.Drawing2D.PathGradientBrush(p))
            {
                b.CenterColor = Color.FromArgb(alpha, color);
                b.SurroundColors = new Color[] { Color.FromArgb(0, color) };
                b.CenterPoint = new PointF(glow.X + glow.Width / 2f, glow.Y + glow.Height / 2f);
                g.FillRectangle(b, full);
            }
        }
    }

    private Label MakeLabel(Control parent, string text, int x, int y, int w, int h, Font font, Color color)
    {
        Label l = new Label();
        l.Text = text;
        l.Location = new Point(x, y);
        l.Size = new Size(w, h);
        l.AutoSize = false;
        l.Font = font;
        l.ForeColor = color;
        l.BackColor = (parent is ModernCard) ? UiTheme.Card : UiTheme.Bg;
        parent.Controls.Add(l);
        return l;
    }

    private ModernCard MakeCard(int x, int y, int w, int h, string title)
    {
        ModernCard c = new ModernCard();
        c.SetBounds(x, y, w, h);
        Controls.Add(c);
        MakeLabel(c, title, 28, 8, w - 46, 22, UiTheme.FontBold(10.5f), UiTheme.Text);
        return c;
    }

    private ModernButton MakeButton(Control parent, string text, int x, int y, int w, int h)
    {
        ModernButton b = new ModernButton();
        b.Text = text;
        b.Font = UiTheme.FontRegular(9f);
        b.SetBounds(x, y, w, h);
        b.AccessibleName = text;
        parent.Controls.Add(b);
        return b;
    }

    private ModernSegment MakeSegment(ModernCard card, string text, string mode, int x, int y, int w)
    {
        ModernSegment s = new ModernSegment();
        s.Text = text;
        s.Value = mode;
        s.Tag = mode;
        s.AccessibleName = text;
        s.Font = UiTheme.FontRegular(9f);
        s.SetBounds(x, y, w, 32);
        s.SelectedChanged += SegmentChanged;
        card.Controls.Add(s);
        return s;
    }

    private ModernToggle MakeToggleRow(ModernCard card, string text, string key, int x, int y, int labelW)
    {
        ModernToggle t = new ModernToggle();
        t.Tag = key;
        t.AccessibleName = text;
        t.Location = new Point(x, y);
        t.CheckedChanged += OptionChanged;
        card.Controls.Add(t);

        Label l = new Label();
        l.Text = text;
        l.Location = new Point(x + 54, y + 1);
        l.Size = new Size(labelW, 22);
        l.AutoSize = false;
        l.ForeColor = UiTheme.Text;
        l.BackColor = UiTheme.Card;
        l.Font = UiTheme.FontRegular(9f);
        l.Cursor = Cursors.Hand;
        // 点文字也能切换（比只能点小开关顺手）
        l.Click += delegate { if (t.Enabled) t.Checked = !t.Checked; };
        card.Controls.Add(l);
        return t;
    }

    private void BuildHeader()
    {
        ModernBadge badge = new ModernBadge();
        badge.SetBounds(24, 16, 46, 46);
        Controls.Add(badge);

        MakeLabel(this, "隐私屏", 86, 12, 300, 36, UiTheme.FontBold(19f), UiTheme.Text);
        MakeLabel(this, "截图豁免遮罩 · 真实输入屏蔽 · AI 与调试输出不受影响",
            88, 48, 600, 22, UiTheme.FontRegular(9f), UiTheme.Muted);

        _statusPill = new ModernPill();
        _statusPill.Tag = "StatusPill";
        _statusPill.SetBounds(792, 16, 124, 30);
        _statusPill.Text = "○ 未遮罩";
        _statusPill.AccessibleName = "遮罩状态";
        Controls.Add(_statusPill);

        _primaryButton = new ModernButton();
        _primaryButton.Tag = "PrimaryAction";
        _primaryButton.Primary = true;
        _primaryButton.Font = UiTheme.FontBold(10.5f);
        _primaryButton.SetBounds(696, 52, 220, 40);
        _primaryButton.AccessibleName = "开始或停止遮罩";
        _primaryButton.Click += delegate
        {
            if (PrivacyEngine.IsShown) PrivacyEngine.StopWithConfirm();
            else PrivacyEngine.StartWithConfirm();
            RefreshFromEngine();
        };
        Controls.Add(_primaryButton);
    }

    private void BuildMaskCard()
    {
        ModernCard card = MakeCard(24, 104, 444, 150, "遮罩模式");
        _segMaintenance = MakeSegment(card, "维护伪装", "maintenance", 18, 36, 96);
        _segBlack = MakeSegment(card, "纯黑屏", "black", 122, 36, 96);
        _segLockstyle = MakeSegment(card, "锁屏伪装", "lockstyle", 226, 36, 96);
        _segImage = MakeSegment(card, "自定义图片", "image", 330, 36, 96);

        ModernButton pick = MakeButton(card, "选择图片…", 18, 80, 112, 28);
        pick.Click += delegate { PrivacyEngine.PickImageFile(); RefreshFromEngine(); };

        _imageLabel = MakeLabel(card, "（未选择图片）", 136, 84, 300, 20, UiTheme.FontRegular(8.5f), UiTheme.Muted);
        _imageLabel.AutoEllipsis = true;
        MakeLabel(card, "选图后自动切到图片模式并保存，重启后保持。",
            18, 116, 408, 16, UiTheme.FontRegular(8f), UiTheme.Muted);
    }

    private void BuildTextCard()
    {
        ModernCard card = MakeCard(24, 270, 444, 118, "自定义文字");
        _textInput = new ModernInput(true);
        _textInput.SetBounds(18, 32, 408, 54);
        _textInput.Box.Tag = "CustomText";
        _textInput.Box.AccessibleName = "自定义文字";
        _textInput.Box.TextChanged += TextChangedHandler;
        card.Controls.Add(_textInput);

        MakeLabel(card, "仅维护伪装 / 锁屏伪装显示；用 | 或回车分行；停止输入约半秒自动保存。",
            18, 94, 408, 16, UiTheme.FontRegular(8f), UiTheme.Muted);
    }

    private void BuildOptionsCard()
    {
        ModernCard card = MakeCard(24, 404, 444, 160, "屏蔽与显示");
        _blockMouse = MakeToggleRow(card, "屏蔽鼠标（AI 放行）", "BlockMouse", 18, 30, 152);
        _blockTouchpad = MakeToggleRow(card, "屏蔽触控板 / 手势", "BlockTouchpad", 18, 66, 152);
        _eatClicks = MakeToggleRow(card, "吞掉点击", "EatClicks", 18, 102, 152);
        _dim = MakeToggleRow(card, "压亮度", "DimBrightness", 232, 30, 150);
        _antiBurn = MakeToggleRow(card, "防烧屏（20s 漂移）", "AntiBurn", 232, 66, 150);
        _screenOff = MakeToggleRow(card, "物理灭屏（需密码）", "ScreenOff", 232, 102, 150);
        MakeLabel(card, "屏蔽鼠标 / 灭屏需先设置密码；触控板设备模式会直接禁用设备。",
            18, 132, 408, 16, UiTheme.FontRegular(8f), UiTheme.Muted);

        _tips.SetToolTip(_blockMouse, "需要先设置密码：否则屏蔽后再也没有解锁方式。");
        _tips.SetToolTip(_screenOff, "需要先设置密码：灭屏后只能靠密码点亮并解锁。");
        _tips.SetToolTip(_antiBurn, "纯黑屏 / 图片 / 灭屏模式下不可用（位移会破坏画面）。");
        _tips.SetToolTip(_blockTouchpad, "设备模式：直接禁用触控板设备，指针与三/四指手势全部失效。");
    }

    private void BuildRemoteCard()
    {
        ModernCard card = MakeCard(488, 104, 428, 144, "远程控制");
        _remoteDetect = MakeToggleRow(card, "检测远程控制", "RemoteDetect", 18, 30, 180);
        _remoteHide = MakeToggleRow(card, "被控时自动收起遮罩", "RemoteHideOverlay", 18, 66, 180);

        _remoteStatus = MakeLabel(card, "", 18, 96, 392, 18, UiTheme.FontRegular(8f), UiTheme.Muted);
        _remoteStatus.AutoEllipsis = true;

        ModernButton test = MakeButton(card, "立即检测一次", 18, 112, 116, 26);
        test.Click += delegate { PrivacyEngine.TestRemoteNow(); RefreshFromEngine(); };
        MakeLabel(card, "结果写入运行日志", 142, 116, 200, 18, UiTheme.FontRegular(8f), UiTheme.Muted);
    }

    private void BuildAuthCard()
    {
        ModernCard card = MakeCard(488, 254, 428, 170, "密码与热键");
        _pwdLabel = MakeLabel(card, "", 18, 26, 392, 18, UiTheme.FontRegular(8.5f), UiTheme.Muted);

        ModernButton pwdBtn = MakeButton(card, "修改密码…", 18, 48, 100, 26);
        pwdBtn.Click += delegate { PrivacyEngine.ChangePasswordDialog(); RefreshFromEngine(); };

        _clearPwdButton = MakeButton(card, "关闭密码", 126, 48, 90, 26);
        _clearPwdButton.Click += delegate { PrivacyEngine.ClearPassword(); RefreshFromEngine(); };

        MakeLabel(card, "切换热键", 18, 88, 60, 18, UiTheme.FontRegular(8.5f), UiTheme.Muted);
        _hotkeyInput = new ModernInput(false);
        _hotkeyInput.SetBounds(84, 82, 220, 30);
        _hotkeyInput.Box.Tag = "HotkeyInput";
        _hotkeyInput.Box.AccessibleName = "切换热键";
        card.Controls.Add(_hotkeyInput);

        ModernButton apply = MakeButton(card, "应用", 312, 84, 64, 26);
        apply.Click += ApplyHotkeyClick;

        MakeLabel(card, "示例：Ctrl+Shift+Alt+F12；设了密码时，遮罩中按它不会收起。",
            18, 128, 392, 16, UiTheme.FontRegular(8f), UiTheme.Muted);
    }

    private void BuildToolsCard()
    {
        ModernCard card = MakeCard(488, 450, 428, 118, "工具");
        ModernButton log = MakeButton(card, "打开日志", 18, 30, 188, 28);
        log.Click += delegate { PrivacyEngine.OpenPath(PrivacyEngine.LogPath); };

        ModernButton dir = MakeButton(card, "打开程序目录", 222, 30, 188, 28);
        dir.Click += delegate { PrivacyEngine.OpenPath(PrivacyEngine.AppDir); };

        ModernButton refresh = MakeButton(card, "刷新状态", 18, 66, 188, 28);
        refresh.Click += delegate { RefreshFromEngine(); };

        ModernButton readme = MakeButton(card, "使用说明", 222, 66, 188, 28);
        readme.Click += delegate { PrivacyEngine.OpenPath(Path.Combine(PrivacyEngine.AppDir, "README.md")); };

        MakeLabel(card, "日志文件：隐私屏日志.txt（最近的操作与异常都记在这里）",
            18, 100, 392, 16, UiTheme.FontRegular(8f), UiTheme.Muted);
    }

    private void BuildFooter()
    {
        // 底部状态条：细分隔线 + 一行状态 + 一行提示，右侧放退出
        Panel line = new Panel();
        line.BackColor = UiTheme.Divider;
        line.SetBounds(24, 578, 892, 1);
        Controls.Add(line);

        _footerHint = MakeLabel(this, "", 24, 586, 712, 20, UiTheme.FontRegular(8.5f), UiTheme.Muted);
        MakeLabel(this, "关闭窗口 = 收起到托盘；遮罩期间直接敲密码解锁（不用回车）",
            24, 608, 640, 18, UiTheme.FontRegular(8f), UiTheme.Muted);

        ModernButton exit = MakeButton(this, "退出程序", 776, 584, 140, 32);
        exit.Tag = "ExitButton";
        exit.Danger = true;
        exit.Click += delegate
        {
            if (MessageBox.Show(this,
                "退出后遮罩与输入屏蔽都会解除；正在运行的 AI 调试不受影响。\r\n\r\n确定退出隐私屏吗？",
                "退出隐私屏", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            PrivacyEngine.ExitApplication();
        };
    }

    // 从引擎拉取当前值填回控件。_loading 期间不触发业务逻辑，避免自己改自己。
    public void RefreshFromEngine()
    {
        if (IsDisposed) return;
        _loading = true;
        try
        {
            string m = PrivacyEngine.Mode;
            _segMaintenance.Selected = (m == "maintenance");
            _segBlack.Selected = (m == "black");
            _segLockstyle.Selected = (m == "lockstyle");
            _segImage.Selected = (m == "image");

            if (!_textInput.Box.Focused) _textInput.Box.Text = PrivacyEngine.CustomText == null ? "" : PrivacyEngine.CustomText;

            _blockMouse.Checked = PrivacyEngine.BlockMouse;
            _blockTouchpad.Checked = PrivacyEngine.BlockTouchpad;
            _eatClicks.Checked = PrivacyEngine.EatClicks;
            _dim.Checked = PrivacyEngine.DimBrightness;
            _antiBurn.Checked = PrivacyEngine.AntiBurn;
            _screenOff.Checked = PrivacyEngine.ScreenOff;
            _remoteDetect.Checked = PrivacyEngine.RemoteDetect;
            _remoteHide.Checked = PrivacyEngine.RemoteHideOverlay;

            if (!_hotkeyInput.Box.Focused) _hotkeyInput.Box.Text = PrivacyEngine.Hotkey;

            _pwdLabel.Text = string.IsNullOrEmpty(PrivacyEngine.Password)
                ? "当前未设置密码：遮罩期间按热键即可收起"
                : "已设置密码：遮罩期间输入密码解锁";
            _imageLabel.Text = string.IsNullOrEmpty(PrivacyEngine.ImagePath)
                ? "（未选择图片）"
                : PrivacyEngine.ImagePath;
        }
        finally { _loading = false; }
        RefreshStatusText();
    }

    private void RefreshStatusText()
    {
        if (IsDisposed) return;
        bool shown = PrivacyEngine.IsShown;

        _statusPill.Text = shown ? "● 遮罩中 · 输入密码解锁" : "● 未遮罩";
        _statusPill.Fill = shown ? Color.FromArgb(46, UiTheme.On) : Color.FromArgb(26, UiTheme.Off);
        _statusPill.TextColor = shown ? Color.FromArgb(188, 255, 226) : Color.FromArgb(226, 232, 240);
        _statusPill.BorderColor = shown ? Color.FromArgb(120, UiTheme.On) : Color.FromArgb(84, UiTheme.Off);
        _statusPill.Invalidate();

        _primaryButton.Text = shown ? "停止遮罩…" : "开始遮罩…";
        _primaryButton.Danger = shown;
        _primaryButton.Invalidate();
        _footerHint.Text = "模式：" + PrivacyEngine.ModeLabel(PrivacyEngine.Mode)
            + "   ·   解锁：" + (string.IsNullOrEmpty(PrivacyEngine.Password) ? "按热键收起" : "输入密码")
            + "   ·   远程：" + (PrivacyEngine.RemoteActive ? "正在被控" : "未连接")
            + "   ·   热键：" + PrivacyEngine.Hotkey;
        _remoteStatus.Text = PrivacyEngine.RemoteStatusText;

        bool hasPwd = !string.IsNullOrEmpty(PrivacyEngine.Password);
        _blockMouse.Enabled = hasPwd;
        _screenOff.Enabled = hasPwd;
        _clearPwdButton.Enabled = hasPwd;
        _antiBurn.Enabled = !(PrivacyEngine.Mode == "black" || PrivacyEngine.Mode == "image" || PrivacyEngine.ScreenOff);
        _dim.Enabled = !PrivacyEngine.ScreenOff;
        _remoteHide.Enabled = PrivacyEngine.RemoteDetect;
        _tips.SetToolTip(_blockMouse, hasPwd
            ? "真人的鼠标点击 / 滚轮被吞掉；AI 注入的鼠标输入保持有效。"
            : "需要先设置密码：否则屏蔽后再也没有解锁方式。");
        _tips.SetToolTip(_screenOff, hasPwd
            ? "遮罩显示时同时关闭显示器电源；点按键盘或动鼠标即可点亮并解锁。"
            : "需要先设置密码：灭屏后只能靠密码点亮并解锁。");
    }

    // 轻量状态反馈：让药丸短暂泛光，900ms 后回到真实状态。
    private void FlashPill(Color fill, Color border, Color text, string message)
    {
        if (IsDisposed || _statusPill == null) return;
        if (_flashTimer == null)
        {
            _flashTimer = new System.Windows.Forms.Timer();
            _flashTimer.Interval = 900;
            _flashTimer.Tick += delegate { _flashTimer.Stop(); RefreshStatusText(); };
        }
        _flashTimer.Stop();
        _statusPill.Text = message;
        _statusPill.Fill = fill;
        _statusPill.BorderColor = border;
        _statusPill.TextColor = text;
        _statusPill.Invalidate();
        _flashTimer.Start();
    }

    /// <summary>开始遮罩前的过渡提示（绿色泛光）。</summary>
    public void FlashStarting()
    {
        FlashPill(Color.FromArgb(88, UiTheme.On), Color.FromArgb(210, UiTheme.On),
            Color.FromArgb(205, 255, 232), "✓ 遮罩开启中…");
    }

    /// <summary>停止遮罩后的确认提示（红色泛光）。</summary>
    public void FlashStopped()
    {
        FlashPill(Color.FromArgb(64, UiTheme.Off), Color.FromArgb(196, UiTheme.Off),
            Color.FromArgb(255, 216, 216), "✓ 已解除遮罩");
    }

    private void SegmentChanged(object sender, EventArgs e)
    {
        if (_loading) return;
        ModernSegment seg = sender as ModernSegment;
        if (seg == null || !seg.Selected) return;
        ChangeMode(seg.Value);
    }

    private void ChangeMode(string mode)
    {
        if (mode == "image" && string.IsNullOrEmpty(PrivacyEngine.ImagePath))
        {
            if (!PrivacyEngine.PickImageFile()) { RefreshFromEngine(); return; }
        }
        if (!PrivacyEngine.SetMode(mode)) { RefreshFromEngine(); return; }
        RefreshFromEngine();
    }

    private void OptionChanged(object sender, EventArgs e)
    {
        if (_loading) return;
        ModernToggle t = sender as ModernToggle;
        if (t == null) return;
        string key = t.Tag as string;
        bool v = t.Checked;
        bool ok = true;
        if (key == "BlockMouse") ok = PrivacyEngine.SetBlockMouse(v);
        else if (key == "BlockTouchpad") ok = PrivacyEngine.SetBlockTouchpad(v);
        else if (key == "EatClicks") ok = PrivacyEngine.SetEatClicks(v);
        else if (key == "DimBrightness") ok = PrivacyEngine.SetDimBrightness(v);
        else if (key == "AntiBurn") ok = PrivacyEngine.SetAntiBurn(v);
        else if (key == "ScreenOff") ok = PrivacyEngine.SetScreenOff(v);
        else if (key == "RemoteDetect") ok = PrivacyEngine.SetRemoteDetect(v);
        else if (key == "RemoteHideOverlay") ok = PrivacyEngine.SetRemoteHideOverlay(v);
        if (!ok) { RefreshFromEngine(); return; }
        RefreshStatusText();
    }

    private void TextChangedHandler(object sender, EventArgs e)
    {
        if (_loading) return;
        PrivacyEngine.ApplyCustomText(_textInput.Box.Text);
        _textDirty = true;
        _textSaveTimer.Stop();
        _textSaveTimer.Start();
    }

    private void ApplyHotkeyClick(object sender, EventArgs e)
    {
        string spec = _hotkeyInput.Box.Text.Trim();
        if (string.IsNullOrEmpty(spec))
        {
            MessageBox.Show(this, "热键不能为空。示例：Ctrl+Shift+Alt+F12", "热键无效",
                MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }
        if (!PrivacyEngine.ApplyHotkey(spec))
        {
            MessageBox.Show(this, "热键格式不正确，或已被其它程序占用（详见运行日志）。", "热键无效",
                MessageBoxButtons.OK, MessageBoxIcon.Warning);
            _hotkeyInput.Box.Text = PrivacyEngine.Hotkey;
            return;
        }
        RefreshFromEngine();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            // 关掉窗口前把还没到防抖时间的文字落盘，避免"输入完立刻关窗"丢文字
            if (_textDirty) { try { PrivacyEngine.SaveCustomText(); _textDirty = false; } catch { } }
            try { if (_statusTimer != null) { _statusTimer.Stop(); _statusTimer.Dispose(); _statusTimer = null; } } catch { }
            try { if (_textSaveTimer != null) { _textSaveTimer.Stop(); _textSaveTimer.Dispose(); _textSaveTimer = null; } } catch { }
            try { if (_tips != null) { _tips.Dispose(); _tips = null; } } catch { }
        }
        base.Dispose(disposing);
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
            // 只允许一个主键：'Ctrl+F11+F12' 这类写法以前会静默丢掉 F11，注册出和用户预期不同的热键
            if (vk != 0) return false;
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
    public static string RemoteStatusText = "尚未检测";
    private static bool _shuttingDown = false;
    public static bool IsShuttingDown { get { return _shuttingDown; } }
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
    private static ControlPanelForm _panel;

    public static bool IsShown { get { return _overlays.Count > 0; } }

    /// <summary>是否正处于远程控制放行状态（只读，供界面显示）。</summary>
    public static bool RemoteActive { get { return _remoteActive; } }

    public static string LogPath = "";
    /// <summary>自定义文字保存位置（overlay-text.txt 或旧名 遮罩文字.txt）。</summary>
    public static string CustomTextPath = "";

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

    public static void Start(bool startHidden, bool openPanel)
    {
        Application.EnableVisualStyles();
        InstallExceptionLogging();
        StartUiWatchdog();
        try { _uiInvoker = new Control(); IntPtr h = _uiInvoker.Handle; } catch { }   // 供后台线程切回 UI 线程用
        Stopwatch swAll = Stopwatch.StartNew();
        if (startHidden) Log("-StartHidden：本次不显示控制台，只驻留托盘。");
        // 进程退出兜底：无论怎么退出，都把触控板恢复回来（最多等 1.5 秒，不无限卡住）
        EnsureProcessExitHandler();
        StepTime("设置托盘图标", delegate { SetupTray(); });
        StepTime("注册热键", delegate { SetupHotkey(Hotkey); });
        StepTime("远程检测初始化", delegate { StartRemoteWatch(); });
        Log("启动流程完成，共 " + swAll.ElapsedMilliseconds + "ms（当前未遮罩" + (startHidden ? "；仅驻留托盘" : "；控制台已打开") + "）。");
        Log("提示：托盘只保留『打开控制台 / 开始遮罩… / 退出』；开始遮罩前会确认一次密码并提示解锁方式。");
        if (!startHidden) StepTime("显示控制台", delegate { ShowSettingsPanel(); });
        Application.Run();
    }

    private static bool _exitHookRegistered;

    /// <summary>登记进程退出兜底（只登记一次）：正常退出、被关闭、异常退出都要把触控板恢复回来。</summary>
    private static void EnsureProcessExitHandler()
    {
        if (_exitHookRegistered) return;
        _exitHookRegistered = true;
        AppDomain.CurrentDomain.ProcessExit += delegate { OnProcessExitRestore(); };
    }

    /// <summary>进程退出时的触控板恢复：没动过就跳过，动过就排队恢复并最多等 1.5 秒。</summary>
    private static void OnProcessExitRestore()
    {
        try
        {
            // 本进程没动过触控板就什么都不做：registry 模式下无条件 Restore 会把用户自己的
            // 触控板开关和三/四指手势设置重置掉（review 指出的既有问题）。
            if (!NeedsTouchpadRestore()) return;
            // 退出阶段只允许"恢复"：排在正在跑的禁用操作之后，避免刚恢复又被禁用做完
            _exitRequested = true;
            DeviceWorkAsync(true);
            // 只有确认禁用过才立即触发恢复；仅在途的请求交给 worker 处理，不去碰用户原始设置
            if (_touchpadDisabled)
            {
                if (Touchpad.UseDeviceMode && Touchpad.DeviceModeConfigured()) Touchpad.DeviceEnableFast();
                if (!Touchpad.UseDeviceMode || _touchpadRegistryFallback) Touchpad.Restore();
            }
            if (!WaitDeviceWorkerIdle(1500)) Log("退出时等待触控板恢复超时（1.5 秒），后台任务可能未完成。");
        }
        catch { }
    }

    /// <summary>等待触控板后台任务处理完当前请求（最多 timeoutMs 毫秒），返回是否已空闲。</summary>
    public static bool WaitDeviceWorkerIdle(int timeoutMs)
    {
        Stopwatch sw = Stopwatch.StartNew();
        while (IsDeviceWorkerBusy() && sw.ElapsedMilliseconds < timeoutMs) Thread.Sleep(50);
        return !IsDeviceWorkerBusy();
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
        RemoteStatusText = (detected ? "被控中" : "未检测到") + (string.IsNullOrEmpty(why) ? "" : " · " + why);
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
        RemoteStatusText = (active ? "被控中" : "未连接") + (string.IsNullOrEmpty(why) ? "" : " · " + why);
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
        EnsureProcessExitHandler();   // 演练模式同样要有退出兜底：否则进程一退，触控板恢复被腰斩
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
        if (!_startedFromPanel && _tray != null)
        {
            // 从托盘/热键开始的遮罩没有面板上的泛光提示，用一条托盘气泡补上"已开启"的反馈。
            try { _tray.ShowBalloonTip(2500, "遮罩已开启", "直接输入密码即可解锁。", ToolTipIcon.None); } catch { }
        }
        _startedFromPanel = false;
        UpdateTrayState();
    }

    public static void Hide()
    {
        if (_inputBlocker != null)
        {
            try { _inputBlocker.Dispose(); } catch { }
            _inputBlocker = null;
        }
        // 以"本进程是否动过"为准：关掉屏蔽触控板后 Hide() 也必须把触控板恢复回来
        if (NeedsTouchpadRestore()) DeviceWorkAsync(true);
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

    /// <summary>
    /// 开始遮罩的二次确认编排：先确认密码，再让用户看过解锁方式并确认，两步都通过才允许继续。
    /// 拆成可注入的两步，既方便回归测试，也保证所有入口（托盘/热键/双击/控制面板）走同一套流程。
    /// </summary>
    public static bool ConfirmStartCore(Func<bool> passwordConfirm, Func<bool> unlockHint)
    {
        if (IsShown || _confirmDialogBusy) return false;
        _confirmDialogBusy = true;
        try
        {
            if (_remoteActive && RemoteHideOverlay) { Log("远控进行中，已忽略开始遮罩请求。"); return false; }
            Log("开始遮罩：等待输入确认密码…");
            if (passwordConfirm == null || !passwordConfirm()) { Log("已取消开始遮罩（未通过密码确认或主动取消）。"); return false; }
            Log("开始遮罩：密码确认通过，显示解锁方式提示。");
            if (unlockHint == null || !unlockHint()) { Log("已取消开始遮罩（看到解锁提示后没有确认）。"); return false; }
            if (_remoteActive && RemoteHideOverlay) { Log("对话框期间检测到远控已连接，取消本次开始遮罩。"); return false; }
            Log("开始遮罩：用户已确认，开始显示遮罩。");
            return true;
        }
        finally { _confirmDialogBusy = false; }
    }

    /// <summary>（托盘/热键/双击/控制面板）用户主动开始遮罩：确认密码 → 显示解锁方式 → 盖遮罩。</summary>
    private static bool _startedFromPanel;

    public static void StartWithConfirm()
    {
        if (ConfirmStartCore(ConfirmPasswordForStart, ShowUnlockHint))
        {
            bool fromPanel = _panel != null && !_panel.IsDisposed && _panel.Visible;
            _startedFromPanel = fromPanel;
            if (fromPanel) _panel.FlashStarting();
            // 主界面不是 TopMost：开始遮罩时只隐藏（不销毁），避免被全屏遮罩盖住。
            // 面板可见时留 620ms 让"遮罩开启中"的泛光提示能被看到，再盖遮罩。
            if (fromPanel)
            {
                System.Windows.Forms.Timer t = new System.Windows.Forms.Timer();
                t.Interval = 620;
                t.Tick += delegate { t.Stop(); t.Dispose(); HideSettingsPanel(); Show(); };
                t.Start();
            }
            else
            {
                HideSettingsPanel();
                Show();
            }
        }
    }

    private static void CloseSettingsPanel()
    {
        if (_panel != null && !_panel.IsDisposed)
        {
            try { _panel.Close(); } catch { }
        }
    }

    public static void HideSettingsPanel()
    {
        if (_panel == null || _panel.IsDisposed) return;
        try { _panel.Hide(); } catch (Exception ex) { Log("隐藏控制台失败：" + ex.Message); }
    }

    /// <summary>诊断用：立刻跑一次远程检测（结果写控制台状态与日志）。</summary>
    public static void TestRemoteNow()
    {
        Log("远程检测：手动触发一次检测。");
        PollRemote();
    }

    /// <summary>主界面收起时提示：程序还在后台跑，别以为退了。</summary>
    public static void ShowTrayHint()
    {
        if (_tray == null) return;
        try
        {
            _tray.ShowBalloonTip(3000, "隐私屏仍在运行",
                "窗口已收起到托盘：双击托盘图标打开控制台，右键『退出』结束程序。", ToolTipIcon.Info);
        }
        catch { }
    }

    public static void ExitApplication()
    {
        Log("控制台：用户点击『退出程序』。");
        Shutdown();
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
            bool panelVisible = _panel != null && !_panel.IsDisposed && _panel.Visible;
            _hiddenByRemote = false;
            Hide();
            if (panelVisible && _panel != null && !_panel.IsDisposed) _panel.FlashStopped();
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
            RefreshPanelControls();
        }
        catch (Exception ex) { Log("刷新托盘状态异常：" + ex.Message); }
    }

    /// <summary>用系统默认程序打开日志或程序目录。</summary>
    public static void OpenPath(string path)
    {
        try
        {
            if (string.IsNullOrEmpty(path)) return;
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
        }
        catch (Exception ex) { Log("打开路径失败：" + path + "：" + ex.Message); }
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

    // 触控板设备操作串行化：Show()/Hide() 各起一个线程时，"禁用"和"恢复"会抢跑，
    // 极端情况下恢复先完成、禁用后落地 —— 人已经解锁了，触控板却还是死的。
    // 这里用"最新目标状态 + 单工作线程"（与显示器电源同一模式），保证最后落地的一定是最后一次请求。
    private static readonly object _deviceLock = new object();
    private static int _deviceWant = -1;      // -1 无请求；0 恢复；1 屏蔽
    private static bool _deviceWorker;
    private static volatile bool _exitRequested;   // 进程退出阶段：设备操作只允许恢复
    // 触控板"脏状态"：恢复必须以本进程是否真的动过为准，不能只看当前 BlockTouchpad 配置，
    // 否则关掉"屏蔽触控板"后 Hide() 会跳过恢复，触控板一直死到进程退出。
    private static volatile bool _touchpadTaken;      // 本进程发起过禁用（含在途）
    private static volatile bool _touchpadDisabled;   // 禁用确实落地（决定是否调用 Restore）
    private static volatile bool _touchpadRegistryFallback;   // 设备级失败后回退到了注册表开关，恢复时要一并还原

    /// <summary>Hide/退出时是否需要恢复触控板（本进程确实动过）。</summary>
    public static bool NeedsTouchpadRestore()
    {
        return _touchpadTaken;
    }

    private static bool IsDeviceWorkerBusy()
    {
        lock (_deviceLock) { return _deviceWorker; }
    }

    /// <summary>触控板设备操作放到后台线程，绝不阻塞 UI/钩子线程。</summary>
    private static void DeviceWorkAsync(bool enable)
    {
        if (!enable) _touchpadTaken = true;   // 请求禁用即标记：即使在途时 Hide 也能排队恢复
        lock (_deviceLock)
        {
            _deviceWant = enable ? 0 : 1;
            if (_deviceWorker) return;      // 已有后台循环，它会捡起最新的目标状态
            _deviceWorker = true;
        }
        ThreadPool.QueueUserWorkItem(delegate { DeviceLoop(); });
    }

    private static void DeviceLoop()
    {
        while (true)
        {
            int want;
            lock (_deviceLock)
            {
                want = _deviceWant;
                _deviceWant = -1;
                if (want < 0) { _deviceWorker = false; return; }
            }
            ApplyDeviceWork(want == 0);
        }
    }

    private static void ApplyDeviceWork(bool enable)
    {
        if (_exitRequested) enable = true;   // 正在退出：只允许恢复，别把触控板留在禁用态
        try
        {
            if (enable)
            {
                // 本进程从没禁用过触控板：绝不调用 Restore，否则会把用户自己的触控板/手势设置重置
                if (!_touchpadTaken) return;
                if (_touchpadDisabled)
                {
                    bool deviceMode = Touchpad.UseDeviceMode && Touchpad.DeviceModeConfigured();
                    if (deviceMode)
                    {
                        if (Touchpad.DeviceEnable()) Log("触控板设备已恢复可用。");
                        else Log("触控板设备恢复未确认成功，请运行 恢复触控板.cmd。");
                    }
                    // 设备级失败过、或本来就是注册表模式：把注册表开关/手势也还原
                    if (!deviceMode || _touchpadRegistryFallback) Touchpad.Restore();
                }
                _touchpadDisabled = false;
                _touchpadRegistryFallback = false;
                _touchpadTaken = false;
                return;
            }

            bool disabled = false;
            bool registryFallback = false;
            if (!Touchpad.UseDeviceMode || !Touchpad.DeviceModeConfigured())
            {
                if (Touchpad.Available && Touchpad.Disable())
                {
                    disabled = true;
                    registryFallback = true;
                    Log("触控板总开关已关闭（注册表方式，对三指手势可能无效）。");
                }
            }
            else
            {
                if (Touchpad.DeviceDisable())
                {
                    disabled = true;
                    Log("已禁用触控板设备并确认生效（指针 + 三指/四指手势全部失效），解锁后自动启用。");
                }
                else
                {
                    string st;
                    Touchpad.DeviceUsable(out st);
                    Log("触控板设备禁用未确认生效（" + st + "），回退到注册表开关。");
                    if (Touchpad.Disable())
                    {
                        disabled = true;
                        registryFallback = true;
                        Log("已回退：注册表开关已关闭触控板。");
                    }
                }
            }
            if (disabled)
            {
                _touchpadDisabled = true;
                _touchpadRegistryFallback = registryFallback;
            }
        }
        catch (Exception ex) { Log("触控板设备操作异常：" + ex.Message); }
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
        _tray.DoubleClick += delegate { ShowSettingsPanel(); };
    }

    private static readonly Font BoldFont = new Font(SystemFonts.MenuFont, FontStyle.Bold);

    private static ContextMenuStrip BuildMenu()
    {
        ContextMenuStrip menu = new ContextMenuStrip();

        // 主界面之外的托盘只放三件事：打开控制台 / 开始或停止遮罩 / 退出
        ToolStripMenuItem console = new ToolStripMenuItem("打开控制台");
        console.Font = BoldFont;
        console.Click += delegate { ShowSettingsPanel(); };
        menu.Items.Add(console);

        if (IsShown)
        {
            ToolStripMenuItem stop = new ToolStripMenuItem("停止遮罩…");
            stop.Click += delegate { StopWithConfirm(); };
            menu.Items.Add(stop);
        }
        else
        {
            ToolStripMenuItem start = new ToolStripMenuItem("开始遮罩…（先确认密码）");
            start.Click += delegate { StartWithConfirm(); };
            menu.Items.Add(start);
        }

        menu.Items.Add(new ToolStripSeparator());

        ToolStripMenuItem exit = new ToolStripMenuItem("退出");
        exit.Click += delegate { Shutdown(); };
        menu.Items.Add(exit);

        return menu;
    }
    private static ToolStripMenuItem MakeToggle(string label, bool current, Func<bool, bool> onToggle)
    {
        ToolStripMenuItem item = new ToolStripMenuItem(label);
        item.Checked = current;
        item.CheckOnClick = true;
        item.Click += delegate
        {
            // 设置项被规则拒绝时（例如没密码却要屏蔽鼠标），把菜单勾选状态刷新回真实值
            if (!onToggle(item.Checked)) RebuildMenu();
        };
        return item;
    }

    // ---------- 设置项的唯一入口 ----------
    // 托盘菜单和图形界面都只调用这些方法：校验、刷新遮罩、持久化、写日志只在这里做，
    // 避免两套界面各写一份逻辑后行为不一致（以前"被控时收遮罩"在托盘里被拒绝但勾选状态没回滚）。

    public static string ModeLabel(string m)
    {
        if (m == "maintenance") return "维护伪装";
        if (m == "black") return "纯黑屏";
        if (m == "lockstyle") return "锁屏伪装";
        if (m == "image") return "自定义图片";
        return m;
    }

    public static bool SetMode(string m)
    {
        if (m != "maintenance" && m != "black" && m != "lockstyle" && m != "image") return false;
        if (m == "image" && (string.IsNullOrEmpty(ImagePath) || !File.Exists(ImagePath)))
        {
            Log("无法切换到图片模式：还没有选择可用的图片。");
            return false;
        }
        if (Mode == m) return true;
        Mode = m;
        NormalizeConflicts();
        Log("遮罩模式已切换为 " + ModeLabel(Mode) + "。");
        if (IsShown) { Hide(); Show(); }
        SaveSettings();
        UpdateTrayState();
        return true;
    }

    public static bool SetAntiBurn(bool v)
    {
        if (v && (Mode == "black" || Mode == "image"))
        {
            Log("无法开启防烧屏：纯黑屏/图片模式下位移会破坏画面。");
            return false;
        }
        if (v && ScreenOff)
        {
            Log("无法开启防烧屏：灭屏模式下防烧屏无意义，请先关闭灭屏。");
            return false;
        }
        AntiBurn = v;
        if (IsShown) { Hide(); Show(); }
        SaveSettings();
        Log("防烧屏已" + (v ? "开启" : "关闭") + "。");
        UpdateTrayState();
        return true;
    }

    public static bool SetBlockMouse(bool v)
    {
        if (v && string.IsNullOrEmpty(Password))
        {
            Log("无法开启屏蔽鼠标：未设密码，屏蔽后无法解锁。请先设密码。");
            return false;
        }
        BlockMouse = v;
        if (IsShown) { Hide(); Show(); }
        SaveSettings();
        Log("鼠标屏蔽已" + (v ? "开启" : "关闭") + "。");
        UpdateTrayState();
        return true;
    }

    public static bool SetBlockTouchpad(bool v)
    {
        BlockTouchpad = v;
        if (IsShown) { Hide(); Show(); }
        SaveSettings();
        Log("触控板屏蔽已" + (v ? "开启" : "关闭") + "。");
        UpdateTrayState();
        return true;
    }

    public static bool SetEatClicks(bool v)
    {
        EatClicks = v;
        if (IsShown) { Hide(); Show(); }
        SaveSettings();
        Log("吞掉点击已" + (v ? "开启" : "关闭") + "。");
        UpdateTrayState();
        return true;
    }

    public static bool SetDimBrightness(bool v)
    {
        if (v && ScreenOff)
        {
            Log("无法开启压亮度：灭屏模式下压亮度无意义，请先关闭灭屏。");
            return false;
        }
        DimBrightness = v;
        if (IsShown) { Hide(); Show(); }
        SaveSettings();
        Log("压亮度已" + (v ? "开启" : "关闭") + "。");
        UpdateTrayState();
        return true;
    }

    public static bool SetScreenOff(bool v)
    {
        if (v && string.IsNullOrEmpty(Password))
        {
            Log("无法开启灭屏：未设密码，灭屏后无法解锁。请先设密码。");
            return false;
        }
        if (v)
        {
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
        SaveSettings();
        Log("物理灭屏已" + (v ? "开启" : "关闭") + "。");
        UpdateTrayState();
        return true;
    }

    public static bool SetRemoteDetect(bool v)
    {
        RemoteDetect = v;
        if (v && _remoteTimer == null) StartRemoteWatch();
        else if (!v && _remoteTimer != null) { _remoteTimer.Stop(); _remoteTimer.Dispose(); _remoteTimer = null; }
        if (!v)
        {
            // 关闭检测前先把"远控放行"收回来：否则鼠标键盘会一直保持放行，
            // 被远控收起的遮罩也不会自动恢复（只在运行时切换才会遇到，重启后正常）。
            _inactiveStreak = 0;
            if (_remoteActive) ApplyRemoteState(false, "远程检测已关闭（恢复输入与遮罩）");
            _remoteForced = false;
        }
        // 关闭远程检测时，远控收遮罩也一并关闭（无依赖）
        if (!v && RemoteHideOverlay)
        {
            RemoteHideOverlay = false;
            Log("远控收遮罩已联动关闭（远程检测已关闭）。");
        }
        SaveSettings();
        Log("远程检测已" + (v ? "开启" : "关闭") + "。");
        UpdateTrayState();
        return true;
    }

    public static bool SetRemoteHideOverlay(bool v)
    {
        if (v && !RemoteDetect)
        {
            Log("无法开启远控收遮罩：远程检测已关闭。请先开启远程检测。");
            return false;
        }
        RemoteHideOverlay = v;
        // 运行时切换时把状态对齐：正在被控时开启就立刻收起；反过来关闭时若遮罩正被远控收起，就补回来
        if (v && _remoteActive && IsShown)
        {
            _hiddenByRemote = true;
            Log("已开启远控收遮罩：当前正在被控，立即收起遮罩。");
            Hide();
        }
        else if (!v && _hiddenByRemote)
        {
            _hiddenByRemote = false;
            Log("已关闭远控收遮罩：恢复遮罩（输入仍按远控状态放行）。");
            if (!IsShown) Show();
        }
        SaveSettings();
        Log("远控收遮罩已" + (v ? "开启" : "关闭") + "。");
        UpdateTrayState();
        return true;
    }

    /// <summary>
    /// 使用指定图片作为遮罩：文件必须存在；成功后切换到图片模式并持久化。
    /// 已处于图片模式时再次调用就是"换图"，会刷新已显示的遮罩。
    /// </summary>
    public static bool UseImageFile(string path)
    {
        if (string.IsNullOrEmpty(path) || !File.Exists(path))
        {
            Log("无法使用图片：文件不存在（" + path + "）。");
            return false;
        }
        ImagePath = path;
        if (Mode != "image") return SetMode("image");
        if (IsShown) { Hide(); Show(); }
        SaveSettings();
        UpdateTrayState();
        Log("遮罩图片已更换：" + ImagePath);
        return true;
    }

    /// <summary>弹出图片选择框；选中的图片立即生效（可重复调用换图）。</summary>
    public static bool PickImageFile()
    {
        try
        {
            using (OpenFileDialog dlg = new OpenFileDialog())
            {
                dlg.Title = "选择遮罩图片";
                dlg.Filter = "图片文件|*.png;*.jpg;*.jpeg;*.bmp;*.gif|所有文件|*.*";
                if (!string.IsNullOrEmpty(ImagePath) && File.Exists(ImagePath))
                {
                    try { dlg.InitialDirectory = Path.GetDirectoryName(ImagePath); } catch { }
                    dlg.FileName = ImagePath;
                }
                if (dlg.ShowDialog() != DialogResult.OK) return false;
                return UseImageFile(dlg.FileName);
            }
        }
        catch (Exception ex)
        {
            Log("选择图片失败：" + ex.Message);
            return false;
        }
    }

    /// <summary>界面里改文字：立即更新已显示的遮罩，并（防抖后）写回文字文件。</summary>
    public static void ApplyCustomText(string text)
    {
        CustomText = text == null ? "" : text;
        foreach (OverlayForm f in _overlays)
        {
            try { f.SetCustomText(CustomText); } catch { }
        }
    }

    public static void SaveCustomText()
    {
        if (string.IsNullOrEmpty(CustomTextPath)) return;
        try { File.WriteAllText(CustomTextPath, CustomText == null ? "" : CustomText, Encoding.UTF8); }
        catch (Exception ex) { Log("保存自定义文字失败：" + ex.Message); }
    }

    private static void RefreshPanelControls()
    {
        if (_panel != null && !_panel.IsDisposed)
        {
            try { _panel.RefreshFromEngine(); } catch { }
        }
    }

    public static void ShowSettingsPanel()
    {
        try
        {
            if (_panel != null && !_panel.IsDisposed)
            {
                if (_panel.WindowState == FormWindowState.Minimized) _panel.WindowState = FormWindowState.Normal;
                _panel.Show();
                _panel.Activate();
                _panel.RefreshFromEngine();
                return;
            }
            _panel = new ControlPanelForm();
            _panel.FormClosed += delegate { _panel = null; };
            _panel.Show();
            _panel.Activate();
        }
        catch (Exception ex) { Log("打开控制台失败：" + ex.Message); }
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
            // 不能假装成功：磁盘只读/被占用时界面一切正常，重启才发现设置全丢
            Log("保存设置失败（下次启动可能沿用旧设置）：" + ex.Message + "（" + SettingsPath + "）");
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
            // image 也要能恢复：以前漏了它，图片模式重启后会被悄悄丢掉
            if (kv.TryGetValue("Mode", out g) &&
                (g == "maintenance" || g == "black" || g == "lockstyle" || g == "image")) Mode = g;
            if (kv.TryGetValue("Hotkey", out g) && !string.IsNullOrEmpty(g)) Hotkey = g;
            if (kv.TryGetValue("ImagePath", out g) && !string.IsNullOrEmpty(g)) ImagePath = g;
            foreach (SettingDesc s in BoolSettings)
                if (kv.TryGetValue(s.Key, out g)) s.Set(g == "1");
        }
        catch (Exception ex) { Log("读取设置失败（将使用当前值）：" + ex.Message); }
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
        // 托盘图标与窗口图标共用同一个品牌标记（圆角方块 + 白色锁形）
        return UiIcon.CreateTrayIcon();
    }

    /// <summary>注册热键；成功（且真正注册到系统）返回 true。</summary>
    private static bool SetupHotkey(string spec)
    {
        uint mods, vk;
        if (!HotkeyParser.TryParse(spec, out mods, out vk))
        {
            Log("热键格式无法识别: " + spec + "，本次仅可用托盘图标或控制台操作。");
            return false;
        }
        // 先在新 host 上注册成功，再拆旧 host：注册失败时旧热键仍然有效
        HotkeyHost host = new HotkeyHost(Toggle);
        if (!Native.RegisterHotKey(host.Handle, 1, mods, vk))
        {
            Log("热键注册失败（可能已被其他程序占用），原热键保持不变。");
            try { host.DestroyHandle(); } catch { }
            return false;
        }
        try
        {
            if (_hotkeyHost != null)
            {
                Native.UnregisterHotKey(_hotkeyHost.Handle, 1);
                _hotkeyHost.DestroyHandle();
            }
        }
        catch { }
        _hotkeyHost = host;
        Hotkey = spec;
        Log("热键已注册: " + spec);
        return true;
    }

    /// <summary>界面/托盘修改热键：解析并注册成功才保存；失败时原热键保持可用。</summary>
    public static bool ApplyHotkey(string spec)
    {
        uint mods, vk;
        if (!HotkeyParser.TryParse(spec, out mods, out vk)) return false;
        // 只是换了大小写/写法且组合没变：不能去重新注册（会和自己的旧注册冲突）
        uint oldMods, oldVk;
        if (_hotkeyHost != null && HotkeyParser.TryParse(Hotkey, out oldMods, out oldVk) &&
            mods == oldMods && vk == oldVk)
        {
            Hotkey = spec;
            SaveSettings();
            UpdateTrayState();
            return true;
        }
        if (!SetupHotkey(spec)) return false;
        SaveSettings();
        UpdateTrayState();
        return true;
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
            else if (!ApplyHotkey(newKey))
            {
                MessageBox.Show("该热键已被其它程序占用，请换一个组合（原热键保持不变）。", "热键不可用",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
        dlg.Dispose();
    }

    private static void Shutdown()
    {
        _shuttingDown = true;
        try { if (_remoteTimer != null) { _remoteTimer.Stop(); _remoteTimer.Dispose(); _remoteTimer = null; } } catch { }
        try { if (_panel != null && !_panel.IsDisposed) _panel.Close(); } catch { }
        Hide();
        // 退出前等触控板恢复落地：Demo/异常退出等路径没有完整的退出兜底流程，
        // 后台任务不能随进程被腰斩（否则设备会留在禁用态，要等下次启动自愈）。
        if (NeedsTouchpadRestore() && !WaitDeviceWorkerIdle(2000))
        {
            Log("退出前等待触控板恢复超时（2 秒），已交给进程退出兜底处理。");
        }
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

    /// <summary>把密码写入 password.txt；空密码表示关闭。返回是否成功落盘。</summary>
    private static bool SavePasswordFile(string pwd)
    {
        string path = Path.Combine(AppDir, "password.txt");
        if (string.IsNullOrEmpty(pwd))
        {
            try { if (File.Exists(path)) File.Delete(path); return true; }
            catch { }
            // 删不掉就写成空文件：加载端把"存在但为空"当作无密码，避免旧密码复活
            try { File.WriteAllText(path, "", Encoding.UTF8); return true; }
            catch (Exception ex) { Log("清除密码文件失败：" + ex.Message); return false; }
        }
        // 临时文件 + 回读 + 覆盖：写失败必须能发现，不能嘴上说"已保存"
        string tmp = path + ".tmp";
        try
        {
            File.WriteAllText(tmp, pwd, Encoding.UTF8);
            if (File.ReadAllText(tmp, Encoding.UTF8) != pwd) throw new IOException("回读校验失败");
            File.Copy(tmp, path, true);
            File.Delete(tmp);
            if (!File.Exists(path)) throw new IOException("写入后文件不存在");
            return true;
        }
        catch (Exception ex) { Log("保存密码文件失败：" + ex.Message); return false; }
        finally { try { if (File.Exists(tmp)) File.Delete(tmp); } catch { } }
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
                    bool saved = SavePasswordFile(newPwd);
                    if (saved)
                    {
                        Log("密码已修改并保存（长度 " + newPwd.Length + "，只保留数字/小写字母）。");
                    }
                    else
                    {
                        Log("密码写入失败：本次运行内新密码有效，但重启后会恢复旧密码。");
                        MessageBox.Show("新密码已在本次运行内生效，但写入 password.txt 失败（详见运行日志）。\n重启后可能会恢复旧密码，请检查程序目录是否可写。",
                            "密码未保存", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    }
                    UpdateTrayState();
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
                bool cleared = SavePasswordFile("");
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
                Log(cleared ? "密码已关闭。" : "密码已在本进程内关闭，但密码文件清理失败，重启后可能恢复旧密码。");
                SaveSettings();
                UpdateTrayState();
                if (!cleared)
                {
                    MessageBox.Show("密码已在本次运行内关闭，但清理 password.txt 失败。\n重启后旧密码可能重新生效，请检查程序目录是否可写。",
                        "密码未彻底关闭", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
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
# 日志路径先就绪：读取设置失败时也能写进日志，而不是被静默吞掉
$logFile = Find-ConfigFile 'privacy-screen.log' '隐私屏日志.txt'
[PrivacyEngine]::LogPath = $logFile

# 先从配置文件加载上次保存的开关状态（含上次用的图片模式与图片路径）
[PrivacyEngine]::LoadSettings()

# 命令行明确传递的参数覆盖配置文件的值
if ($PSBoundParameters.ContainsKey('Mode')) { [PrivacyEngine]::Mode = $Mode }
if ($PSBoundParameters.ContainsKey('Hotkey')) { [PrivacyEngine]::Hotkey = $Hotkey }
# ImagePath 未在命令行指定时保留配置里的值，否则图片模式重启后会丢图
if ($PSBoundParameters.ContainsKey('ImagePath')) { [PrivacyEngine]::ImagePath = $ImagePath }
[PrivacyEngine]::CustomText = $Text
[PrivacyEngine]::CustomTextPath = $textFile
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

# 日志路径已就绪，收口时每一项自动关闭都会写进日志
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
    if ($Settings) {
        # 用户是想打开界面却没看到窗口：直接弹窗告诉他去托盘，而不是静默失败
        [System.Windows.Forms.MessageBox]::Show(
            '隐私屏已经在运行。请双击托盘图标，或右键托盘图标 ->『打开控制台』。',
            '隐私屏', [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    }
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
if ($StartHidden) { Write-Host '  主界面     : 未打开（-StartHidden：只驻留托盘，双击托盘图标打开控制台）' } else { Write-Host '  主界面     : 已打开（关闭窗口 = 收起到托盘，不退出程序）' }
if ($Password) { Write-Host "  密码       : 已设置（开始遮罩前会要求先输入一遍确认，遮罩中键入即可解锁）" }
if ($Text) {
    if ($textFromFile) { Write-Host '  自定义文字 : 已从 遮罩文字.txt 读取' }
    else { Write-Host '  自定义文字 : 已设置（命令行 -Text）' }
}
if ($ScreenOff) { Write-Host '  屏幕断电   : 开启（遮罩显示时同时关闭显示器电源）' }
if ($DimBrightness) { Write-Host '  亮度归零   : 开启（隐藏时自动恢复）' }
# 这里必须读【引擎】里的最终值：settings.conf 里的开关会覆盖命令行默认值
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
Write-Host '  托盘图标   : 打开控制台 / 开始遮罩…（先输入密码确认）/ 退出'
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

[PrivacyEngine]::Start($StartHidden.IsPresent, $Settings.IsPresent)
