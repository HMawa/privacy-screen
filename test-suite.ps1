# 隐私屏全局测试套件（进程内驱动 + 端到端演示）
# 运行：powershell.exe -NoProfile -ExecutionPolicy Bypass -File test-suite.ps1
# 只读校验真实 settings.conf 不被改动；所有临时文件都在 %TEMP%，跑完清理。
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$scriptPath = Join-Path $root 'privacy-screen.ps1'
$rootCfg = Join-Path $root 'settings.conf'
$rootCfgBytes = if (Test-Path $rootCfg) { [System.IO.File]::ReadAllBytes($rootCfg) } else { $null }

$results = New-Object System.Collections.Generic.List[string]
$script:pass = 0
$script:fail = 0
function Check([string]$name, $ok, [string]$detail = '') {
    if ($ok) { $script:pass++; $results.Add("PASS  $name") }
    else { $script:fail++; $results.Add("FAIL  $name  $detail") }
    Write-Host ("{0}  {1} {2}" -f ($(if ($ok) { 'PASS' } else { 'FAIL' })), $name, $detail)
}

Write-Host ("隐私屏测试套件  PS {0}  OS {1}" -f $PSVersionTable.PSVersion, [Environment]::OSVersion.VersionString)

# ---------- 1. 提取内嵌 C# 并编译（附加一个多线程日志压测类，必须与主源码同一次编译） ----------
$raw = [System.IO.File]::ReadAllText($scriptPath, [System.Text.Encoding]::UTF8)
$marker = '$src = @'''
$i = $raw.IndexOf($marker)
$j = $raw.IndexOf("`n'@", $i + $marker.Length)
if ($i -lt 0 -or $j -lt 0) { throw '没找到 $src 内嵌 C# 段' }
$src = $raw.Substring($i + $marker.Length, $j - ($i + $marker.Length)).TrimStart("`r", "`n")

$stressSrc = @"

    public static class LogStress
    {
        public static void Run(int threads, int perThread)
        {
            var list = new System.Collections.Generic.List<System.Threading.Thread>();
            for (int t = 0; t < threads; t++)
            {
                int id = t;
                var th = new System.Threading.Thread(delegate()
                {
                    for (int n = 0; n < perThread; n++) PrivacyEngine.Log("stress " + id + "-" + n);
                });
                th.IsBackground = true;
                th.Start();
                list.Add(th);
            }
            foreach (var th in list) th.Join(10000);
        }
    }
"@

try {
    Add-Type -TypeDefinition ($src + $stressSrc) -ReferencedAssemblies @('System.Windows.Forms', 'System.Drawing') -ErrorAction Stop
    Check 'C# 内嵌代码编译' $true
} catch {
    Check 'C# 内嵌代码编译' $false $_.Exception.Message
    Write-Host $_.Exception.Message
    exit 1
}

$bytes = [System.IO.File]::ReadAllBytes($scriptPath)
Check '源码保留 UTF-8 BOM' ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) ("len={0}" -f $bytes.Length)

# ---------- 2. 热键解析 ----------
try {
    $m = 0; $v = 0
    $ok = [HotkeyParser]::TryParse('Ctrl+Shift+Alt+F12', [ref]$m, [ref]$v)
    Check '热键默认值解析' ($ok -and $m -eq 7 -and $v -eq 0x7B) "m=$m v=$v"
    $m = 0; $v = 0
    $ok = [HotkeyParser]::TryParse('ctrl+alt+r', [ref]$m, [ref]$v)
    Check '热键小写/字母' ($ok -and $m -eq 3 -and $v -eq 0x52) "m=$m v=$v"
    $m = 0; $v = 0
    Check '热键缺少修饰键被拒' (-not [HotkeyParser]::TryParse('F12', [ref]$m, [ref]$v))
    $m = 0; $v = 0
    Check '热键未知键名被拒' (-not [HotkeyParser]::TryParse('Ctrl+Nope', [ref]$m, [ref]$v))
    $m = 0; $v = 0
    Check '热键多个主键被拒' (-not [HotkeyParser]::TryParse('Ctrl+F11+F12', [ref]$m, [ref]$v))
} catch { Check '热键解析' $false $_.Exception.Message }

# ---------- 2b. 热键注册失败时原热键必须仍然有效 ----------
$hotkeyDummy = $null
$hotkeyProbe = $null
$oldHotkey = [PrivacyEngine]::Hotkey
try {
    Add-Type -ReferencedAssemblies 'System.Windows.Forms' -TypeDefinition @"
using System.Windows.Forms;
public class RawHotkeyHost : NativeWindow
{
    public RawHotkeyHost() { CreateHandle(new CreateParams()); }
    public void Kill() { try { DestroyHandle(); } catch { } }
}
"@ -ErrorAction Stop
    $setup = [PrivacyEngine].GetMethod('SetupHotkey', [System.Reflection.BindingFlags]'NonPublic,Static')
    $canTest = $false
    $newSpec = ''
    if ($setup) {
        $canTest = [bool]$setup.Invoke($null, @('Ctrl+Alt+F7'))
        if ($canTest) {
            # 不同机器的 F8/F9 可能被显卡/系统热键占用，逐个尝试可用的测试组合
            $candidates = @(
                @{ Spec = 'Ctrl+Alt+Shift+F6'; Mods = 7; Vk = 0x75 },
                @{ Spec = 'Ctrl+Alt+Shift+F5'; Mods = 7; Vk = 0x74 },
                @{ Spec = 'Ctrl+Alt+Shift+F9'; Mods = 7; Vk = 0x78 },
                @{ Spec = 'Ctrl+Alt+Shift+F4'; Mods = 7; Vk = 0x73 }
            )
            foreach ($c in $candidates) {
                $hotkeyDummy = New-Object RawHotkeyHost
                if ([Native]::RegisterHotKey($hotkeyDummy.Handle, 1, $c.Mods, $c.Vk)) {
                    $canTest = $true
                    $newSpec = $c.Spec
                    break
                }
                try { $hotkeyDummy.Kill() } catch { }
                $hotkeyDummy = $null
            }
        }
    }
    if (-not $canTest) {
        Check '热键失败时原热键保留在配置里（跳过：测试组合被占用）' $true
        Check '热键失败后旧组合仍被占用（跳过：测试组合被占用）' $true
    }
    else {
        $applied = [PrivacyEngine]::ApplyHotkey($newSpec)
        Check '热键失败时原热键保留在配置里' ((-not $applied) -and ([PrivacyEngine]::Hotkey -eq 'Ctrl+Alt+F7'))
        $hotkeyProbe = New-Object RawHotkeyHost
        $stillOld = [Native]::RegisterHotKey($hotkeyProbe.Handle, 1, 3, 0x76)   # Ctrl+Alt+F7 应仍被自己占用
        Check '热键失败后旧组合仍被占用' (-not $stillOld)
    }
} catch { Check '热键失败回滚' $false $_.Exception.Message } finally {
    [PrivacyEngine]::Hotkey = $oldHotkey
    if ($hotkeyDummy) { try { [Native]::UnregisterHotKey($hotkeyDummy.Handle, 1) | Out-Null; $hotkeyDummy.Kill() } catch { } }
    if ($hotkeyProbe) { try { [Native]::UnregisterHotKey($hotkeyProbe.Handle, 1) | Out-Null; $hotkeyProbe.Kill() } catch { } }
    $fldHost = [PrivacyEngine].GetField('_hotkeyHost', [System.Reflection.BindingFlags]'NonPublic,Static')
    if ($fldHost) {
        $h = $fldHost.GetValue($null)
        if ($h) {
            try { [Native]::UnregisterHotKey($h.Handle, 1) | Out-Null } catch { }
            try { $h.DestroyHandle() } catch { }
            $fldHost.SetValue($null, $null)
        }
    }
}

# ---------- 3. 密码净化（防自锁） ----------
try {
    Check '净化：大小写' ([InputBlocker]::SanitizePassword('AbC123') -eq 'abc123') ([InputBlocker]::SanitizePassword('AbC123'))
    Check '净化：符号' ([InputBlocker]::SanitizePassword('p@ss-99') -eq 'pss99') ([InputBlocker]::SanitizePassword('p@ss-99'))
    Check '净化：全角字符' ([InputBlocker]::SanitizePassword([string][char]0xFF03) -eq '')
    Check '净化：空串/null' (([InputBlocker]::SanitizePassword('') -eq '') -and ([InputBlocker]::SanitizePassword($null) -eq ''))
} catch { Check '密码净化' $false $_.Exception.Message }

# ---------- 4. 设置读写往返（临时目录，不碰真实配置） ----------
$tmp = Join-Path $env:TEMP ('ps-cfg-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $tmp | Out-Null
    [PrivacyEngine]::AppDir = $tmp
    [PrivacyEngine]::Mode = 'lockstyle'
    [PrivacyEngine]::Hotkey = 'Ctrl+Alt+F9'
    [PrivacyEngine]::AntiBurn = $false
    [PrivacyEngine]::BlockMouse = $true
    [PrivacyEngine]::BlockTouchpad = $false
    [PrivacyEngine]::EatClicks = $false
    [PrivacyEngine]::ScreenOff = $false
    [PrivacyEngine]::DimBrightness = $true
    [PrivacyEngine]::RemoteDetect = $false
    [PrivacyEngine]::RemoteHideOverlay = $false
    [PrivacyEngine]::CloseToTray = $false
    $saveResult = [PrivacyEngine]::SaveSettings()
    Check 'SaveSettings 返回成功' ($saveResult -eq $true)
    $cfgPath = Join-Path $tmp 'settings.conf'
    Check '设置写入临时目录' (Test-Path $cfgPath)
    $cfg = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8)
    Check '设置内容含 Mode' ($cfg -match 'Mode=lockstyle')
    Check '设置内容含 CloseToTray' ($cfg -match 'CloseToTray=0')
    [PrivacyEngine]::Mode = 'maintenance'
    [PrivacyEngine]::Hotkey = ''
    [PrivacyEngine]::AntiBurn = $true
    [PrivacyEngine]::BlockTouchpad = $true
    [PrivacyEngine]::DimBrightness = $false
    [PrivacyEngine]::RemoteDetect = $true
    [PrivacyEngine]::RemoteHideOverlay = $true
    [PrivacyEngine]::CloseToTray = $true
    [PrivacyEngine]::LoadSettings()
    Check '设置往返：Mode' ([PrivacyEngine]::Mode -eq 'lockstyle') ([PrivacyEngine]::Mode)
    Check '设置往返：Hotkey' ([PrivacyEngine]::Hotkey -eq 'Ctrl+Alt+F9') ([PrivacyEngine]::Hotkey)
    Check '设置往返：布尔项' ((-not [PrivacyEngine]::AntiBurn) -and [PrivacyEngine]::DimBrightness -and (-not [PrivacyEngine]::RemoteDetect) -and (-not [PrivacyEngine]::RemoteHideOverlay) -and (-not [PrivacyEngine]::BlockTouchpad) -and (-not [PrivacyEngine]::CloseToTray))
    [PrivacyEngine]::CloseToTray = $true   # 恢复默认，避免影响后续用例

    # 图片模式与图片路径必须能跨重启恢复（以前 image 被 LoadSettings 丢弃）
    $imgPath = Join-Path $tmp 'wall.png'
    [System.IO.File]::WriteAllBytes($imgPath, [byte[]](0x89, 0x50, 0x4E, 0x47))
    [PrivacyEngine]::Mode = 'image'
    [PrivacyEngine]::ImagePath = $imgPath
    $null = [PrivacyEngine]::SaveSettings()
    [PrivacyEngine]::Mode = 'black'
    [PrivacyEngine]::ImagePath = ''
    [PrivacyEngine]::LoadSettings()
    Check '设置往返：图片模式' ([PrivacyEngine]::Mode -eq 'image') ([PrivacyEngine]::Mode)
    Check '设置往返：图片路径' ([PrivacyEngine]::ImagePath -eq $imgPath) ([PrivacyEngine]::ImagePath)

    # 面板/托盘的"选择图片"每次都要生效：第二次选图必须替换并保存
    $img2 = Join-Path $tmp 'wall2.png'
    [System.IO.File]::WriteAllBytes($img2, [byte[]](0x89, 0x50, 0x4E, 0x47))
    [PrivacyEngine]::Mode = 'maintenance'
    [PrivacyEngine]::ImagePath = ''
    $use1 = [PrivacyEngine]::UseImageFile($imgPath)
    Check '换图：第一次切到图片模式' ($use1 -and ([PrivacyEngine]::Mode -eq 'image') -and ([PrivacyEngine]::ImagePath -eq $imgPath))
    $use2 = [PrivacyEngine]::UseImageFile($img2)
    $cfgImg = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8)
    Check '换图：第二次替换并保存' ($use2 -and ([PrivacyEngine]::ImagePath -eq $img2) -and $cfgImg.Contains('ImagePath=' + $img2))

    # 带空格的图片路径必须原样写入配置
    [PrivacyEngine]::ImagePath = 'C:\pics\my wall 1.png'
    $null = [PrivacyEngine]::SaveSettings()
    $cfgSpace = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8)
    Check '设置内容含带空格 ImagePath' ($cfgSpace.Contains('ImagePath=C:\pics\my wall 1.png'))
    Check '非法模式被拒' (-not [PrivacyEngine]::SetMode('nope'))
    [PrivacyEngine]::Mode = 'maintenance'
    [PrivacyEngine]::ImagePath = ''
} catch { Check '设置读写' $false $_.Exception.Message } finally {
    [PrivacyEngine]::AppDir = $root
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

# ---------- 5. 日志并发（加锁回归） ----------
$tmpLog = Join-Path $env:TEMP ('ps-log-' + [guid]::NewGuid().ToString('N') + '.txt')
try {
    $oldLog = [PrivacyEngine]::LogPath
    [PrivacyEngine]::LogPath = $tmpLog
    $captured = New-Object System.IO.StringWriter
    $oldOut = [Console]::Out
    [Console]::SetOut($captured)
    try { [LogStress]::Run(4, 50) } finally { [Console]::SetOut($oldOut) }
    $lines = [System.IO.File]::ReadAllLines($tmpLog, [System.Text.Encoding]::UTF8)
    Check '4 线程并发写日志 200 行不丢' (@($lines | Where-Object { $_ -like '*stress*' }).Count -eq 200) ("lines={0}" -f @($lines | Where-Object { $_ -like '*stress*' }).Count)
    [PrivacyEngine]::LogPath = $oldLog
} catch { Check '日志并发' $false $_.Exception.Message } finally {
    if (Test-Path $tmpLog) { Remove-Item $tmpLog -Force -ErrorAction SilentlyContinue }
}

# ---------- 6. 遮罩窗口：锁屏文本 + 每屏资源释放（不 Show，避免闪屏） ----------
try {
    $rect = New-Object System.Drawing.Rectangle(0, 0, 320, 200)
    $f = New-Object OverlayForm -ArgumentList $rect, 'lockstyle', $null, $false, '', $false
    $mi = [OverlayForm].GetMethod('BuildText', [System.Reflection.BindingFlags]'NonPublic,Instance')
    $txt = $mi.Invoke($f, $null)
    $first = ($txt -split "`r`n")[0]
    Check '锁屏文本是 HH:mm（无秒）' ($first -match '^\d{2}:\d{2}$') ("first=$first")
    Check '锁屏文本含日期' ($txt -match '年') 
    $f.Dispose()
} catch { Check '遮罩文本' $false $_.Exception.Message }

# ---------- 6b. 模式隔离：黑屏/图片不叠文字；维护模式自定义文字生效 ----------
try {
    $mi = [OverlayForm].GetMethod('BuildText', [System.Reflection.BindingFlags]'NonPublic,Instance')
    $r2 = New-Object System.Drawing.Rectangle(0, 0, 320, 200)
    $fb = New-Object OverlayForm -ArgumentList $r2, 'black', $null, $false, '别看了', $false
    Check '纯黑屏不显示自定义文字' (($mi.Invoke($fb, $null)) -eq '') ("text=" + $mi.Invoke($fb, $null))
    Check '纯黑屏背景是纯黑' ($fb.BackColor -eq [System.Drawing.Color]::Black)
    $fb.Dispose()
    $fi = New-Object OverlayForm -ArgumentList $r2, 'image', $null, $false, '别看了', $false
    Check '图片模式不叠自定义文字' (($mi.Invoke($fi, $null)) -eq '')
    $fi.Dispose()
    $fm = New-Object OverlayForm -ArgumentList $r2, 'maintenance', $null, $false, 'abc|def', $false
    Check '维护模式自定义文字生效' (($mi.Invoke($fm, $null)) -eq ("abc" + "`r`n" + "def"))
    $fm.Dispose()
    $fm2 = New-Object OverlayForm -ArgumentList $r2, 'maintenance', $null, $false, '', $false
    Check '维护模式默认含维护进度' (($mi.Invoke($fm2, $null)) -match '维护进度')
    $fm2.Dispose()
} catch { Check '模式隔离' $false $_.Exception.Message }

# ---------- 6c. 设置冲突自动收口 ----------
try {
    $oldMode = [PrivacyEngine]::Mode; $oldPwd = [PrivacyEngine]::Password
    $oldBurn = [PrivacyEngine]::AntiBurn; $oldOff = [PrivacyEngine]::ScreenOff
    $oldRH = [PrivacyEngine]::RemoteHideOverlay; $oldRD = [PrivacyEngine]::RemoteDetect
    $oldMouse = [PrivacyEngine]::BlockMouse; $oldImg = [PrivacyEngine]::ImagePath
    [PrivacyEngine]::Mode = 'black'; [PrivacyEngine]::AntiBurn = $true
    [PrivacyEngine]::NormalizeConflicts()
    Check '冲突：纯黑屏自动关闭防烧屏' (-not [PrivacyEngine]::AntiBurn)
    [PrivacyEngine]::Password = ''; [PrivacyEngine]::ScreenOff = $true; [PrivacyEngine]::BlockMouse = $true
    [PrivacyEngine]::NormalizeConflicts()
    Check '冲突：无密码自动关闭灭屏' (-not [PrivacyEngine]::ScreenOff)
    Check '冲突：无密码自动关闭鼠标屏蔽' (-not [PrivacyEngine]::BlockMouse)
    [PrivacyEngine]::Mode = 'maintenance'; [PrivacyEngine]::RemoteDetect = $false; [PrivacyEngine]::RemoteHideOverlay = $true
    [PrivacyEngine]::NormalizeConflicts()
    Check '冲突：远控收遮罩依赖检测' (-not [PrivacyEngine]::RemoteHideOverlay)
    [PrivacyEngine]::Mode = 'image'; [PrivacyEngine]::ImagePath = ''
    [PrivacyEngine]::NormalizeConflicts()
    Check '冲突：图片模式缺图回退纯黑屏' ([PrivacyEngine]::Mode -eq 'black')
    [PrivacyEngine]::Mode = $oldMode; [PrivacyEngine]::Password = $oldPwd
    [PrivacyEngine]::AntiBurn = $oldBurn; [PrivacyEngine]::ScreenOff = $oldOff
    [PrivacyEngine]::RemoteHideOverlay = $oldRH; [PrivacyEngine]::RemoteDetect = $oldRD
    [PrivacyEngine]::BlockMouse = $oldMouse; [PrivacyEngine]::ImagePath = $oldImg
} catch { Check '设置冲突收口' $false $_.Exception.Message }

# ---------- 6d. 冲突避让：单项设置入口本身也要拒绝冲突组合 ----------
try {
    $oldMode2 = [PrivacyEngine]::Mode; $oldPwd2 = [PrivacyEngine]::Password
    $oldOff2 = [PrivacyEngine]::ScreenOff; $oldImg2 = [PrivacyEngine]::ImagePath
    $oldRd2 = [PrivacyEngine]::RemoteDetect
    [PrivacyEngine]::Password = ''
    Check '避让：无密码拒绝屏蔽鼠标' (-not [PrivacyEngine]::SetBlockMouse($true))
    Check '避让：无密码拒绝灭屏' (-not [PrivacyEngine]::SetScreenOff($true))
    [PrivacyEngine]::Password = '9'
    [PrivacyEngine]::ScreenOff = $true
    Check '避让：灭屏时拒绝压亮度' (-not [PrivacyEngine]::SetDimBrightness($true))
    Check '避让：灭屏时拒绝防烧屏' (-not [PrivacyEngine]::SetAntiBurn($true))
    [PrivacyEngine]::ScreenOff = $false
    [PrivacyEngine]::Mode = 'black'
    Check '避让：纯黑屏拒绝防烧屏' (-not [PrivacyEngine]::SetAntiBurn($true))
    [PrivacyEngine]::Mode = 'maintenance'
    [PrivacyEngine]::RemoteDetect = $false
    Check '避让：关闭检测时拒绝收遮罩' (-not [PrivacyEngine]::SetRemoteHideOverlay($true))
    [PrivacyEngine]::ImagePath = (Join-Path $env:TEMP ('missing-' + [guid]::NewGuid().ToString('N') + '.png'))
    Check '避让：图片不存在拒绝图片模式' (-not [PrivacyEngine]::SetMode('image'))
    [PrivacyEngine]::Mode = $oldMode2; [PrivacyEngine]::Password = $oldPwd2
    [PrivacyEngine]::ScreenOff = $oldOff2; [PrivacyEngine]::ImagePath = $oldImg2
    [PrivacyEngine]::RemoteDetect = $oldRd2
} catch { Check '冲突避让设置入口' $false $_.Exception.Message }

# ---------- 6e. 触控板恢复判定：以"本进程动过"为准，不能只看当前 BlockTouchpad 配置 ----------
try {
    $fldTaken = [PrivacyEngine].GetField('_touchpadTaken', [System.Reflection.BindingFlags]'NonPublic,Static')
    $oldTaken = $fldTaken.GetValue($null)
    $oldBt2 = [PrivacyEngine]::BlockTouchpad
    [PrivacyEngine]::BlockTouchpad = $false
    $fldTaken.SetValue($null, $false)
    Check '触控板：没动过时不需要恢复' (-not [PrivacyEngine]::NeedsTouchpadRestore())
    $fldTaken.SetValue($null, $true)
    Check '触控板：关掉屏蔽后仍会恢复' ([PrivacyEngine]::NeedsTouchpadRestore())
    $fldTaken.SetValue($null, $oldTaken)
    [PrivacyEngine]::BlockTouchpad = $oldBt2
} catch { Check '触控板恢复判定' $false $_.Exception.Message }

# ---------- 7. 遮罩对象 Dispose 资源泄漏（25 轮，含锁屏壁纸） ----------
try {
    Add-Type @"
    using System;
    using System.Runtime.InteropServices;
    public static class GuiRes
    {
        [DllImport("user32.dll")] public static extern uint GetGuiResources(IntPtr hProcess, uint flags);
    }
"@ -ErrorAction Stop
    $ph = (Get-Process -Id $PID).Handle
    $rectA = New-Object System.Drawing.Rectangle(0, 0, 240, 140)
    $f = New-Object OverlayForm -ArgumentList $rectA, 'lockstyle', $null, $false, '', $false
    $f.Show()
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 150
    $f.Dispose()
    [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
    $g1 = [GuiRes]::GetGuiResources($ph, 0)
    $u1 = [GuiRes]::GetGuiResources($ph, 1)
    $mem1 = (Get-Process -Id $PID).PrivateMemorySize64
    for ($k = 0; $k -lt 25; $k++) {
        $o = New-Object OverlayForm -ArgumentList $rectA, 'lockstyle', $null, $false, '', $false
        $o.Dispose()
    }
    [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
    Start-Sleep -Milliseconds 200
    $g2 = [GuiRes]::GetGuiResources($ph, 0)
    $u2 = [GuiRes]::GetGuiResources($ph, 1)
    $mem2 = (Get-Process -Id $PID).PrivateMemorySize64
    Check 'GDI 句柄无泄漏（25 轮）' (($g2 - $g1) -le 20) ("delta={0}" -f ($g2 - $g1))
    Check 'USER 句柄无泄漏（25 轮）' (($u2 - $u1) -le 20) ("delta={0}" -f ($u2 - $u1))
    Check '私有内存无泄漏（25 轮）' (($mem2 - $mem1) -lt 80MB) ("delta={0:N1}MB" -f (($mem2 - $mem1) / 1MB))
} catch { Check '资源泄漏' $false $_.Exception.Message }

# ---------- 7b. 控制面板反复开关：字体缓存后不应累积 GDI/USER 句柄 ----------
try {
    $ph3 = (Get-Process -Id $PID).Handle
    $warm = New-Object ControlPanelForm
    $warm.CreateControl()
    $warm.Dispose()
    [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
    Start-Sleep -Milliseconds 150
    $pg1 = [GuiRes]::GetGuiResources($ph3, 0)
    $pu1 = [GuiRes]::GetGuiResources($ph3, 1)
    for ($k2 = 0; $k2 -lt 15; $k2++) {
        $p2 = New-Object ControlPanelForm
        $p2.CreateControl()
        $p2.Dispose()
    }
    [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
    Start-Sleep -Milliseconds 200
    $pg2 = [GuiRes]::GetGuiResources($ph3, 0)
    $pu2 = [GuiRes]::GetGuiResources($ph3, 1)
    Check '控制面板 GDI 句柄无泄漏（15 轮）' (($pg2 - $pg1) -le 20) ("delta={0}" -f ($pg2 - $pg1))
    Check '控制面板 USER 句柄无泄漏（15 轮）' (($pu2 - $pu1) -le 30) ("delta={0}" -f ($pu2 - $pu1))
} catch { Check '控制面板句柄' $false $_.Exception.Message }

# ---------- 8. 托盘菜单构建（3 项：打开控制台 / 开始遮罩 / 退出） ----------
try {
    $bm = [PrivacyEngine].GetMethod('BuildMenu', [System.Reflection.BindingFlags]'NonPublic,Static')
    Check 'BuildMenu 存在' ($null -ne $bm)
    if ($bm) {
        $menu = $bm.Invoke($null, @())
        Check '托盘菜单：4 项（3 选项 + 分隔线）' ($menu.Items.Count -eq 4) ("count={0}" -f $menu.Items.Count)
        Check '第 1 项是打开控制台且加粗' (($menu.Items[0].Text -eq '打开控制台') -and $menu.Items[0].Font.Bold) ("text={0}" -f $menu.Items[0].Text)
        Check '第 2 项是开始遮罩' ($menu.Items[1].Text -match '开始遮罩') ("text={0}" -f $menu.Items[1].Text)
        Check '第 3 项是分隔线' ($menu.Items[2].GetType().Name -eq 'ToolStripSeparator')
        Check '第 4 项是退出' ($menu.Items[3].Text -eq '退出')
        $menu.Dispose()
    }
} catch { Check '托盘菜单' $false $_.Exception.Message }

# ---------- 8b. 开始遮罩前的密码确认（无密码时直接通过，不弹窗） ----------
try {
    $oldPwd = [PrivacyEngine]::Password
    [PrivacyEngine]::Password = ''
    Check '无密码时确认开始直接通过' ([PrivacyEngine]::ConfirmPasswordForStart() -eq $true)
    [PrivacyEngine]::Password = $oldPwd
} catch { Check '开始遮罩密码确认' $false $_.Exception.Message }

# ---------- 8b2. 开始遮罩二次确认：先密码、再解锁提示，两步都通过才继续 ----------
try {
    $steps = New-Object System.Collections.Generic.List[string]
    $okPwd = [Func[bool]]{ $steps.Add('pwd'); return $true }
    $okHint = [Func[bool]]{ $steps.Add('hint'); return $true }
    $ok = [PrivacyEngine]::ConfirmStartCore($okPwd, $okHint)
    Check '二次确认：两步通过才继续' ($ok -and ($steps.Count -eq 2) -and ($steps[0] -eq 'pwd') -and ($steps[1] -eq 'hint')) ("steps=" + ($steps -join '>'))
    Check '二次确认：编排本身不直接遮罩' (-not [PrivacyEngine]::IsShown)

    $steps.Clear()
    $noPwd = [Func[bool]]{ $steps.Add('pwd'); return $false }
    $neverHint = [Func[bool]]{ $steps.Add('hint'); return $true }
    Check '二次确认：密码步取消后不再提示' ((-not [PrivacyEngine]::ConfirmStartCore($noPwd, $neverHint)) -and ($steps.Count -eq 1))

    $steps.Clear()
    $okPwd2 = [Func[bool]]{ $steps.Add('pwd'); return $true }
    $noHint = [Func[bool]]{ $steps.Add('hint'); return $false }
    Check '二次确认：解锁提示取消则不遮罩' ((-not [PrivacyEngine]::ConfirmStartCore($okPwd2, $noHint)) -and ($steps.Count -eq 2) -and (-not [PrivacyEngine]::IsShown))
} catch { Check '开始遮罩二次确认' $false $_.Exception.Message }

# ---------- 8c. 图形界面控制面板：构造、填充、释放（不显示，避免抢焦点） ----------
try {
    $panel = New-Object ControlPanelForm
    $panel.RefreshFromEngine()
    Check '控制面板可构造并刷新' ($panel.Text -match '控制台')
    Check '控制面板控件齐全' ($panel.Controls.Count -ge 5) ("controls={0}" -f $panel.Controls.Count)
    Check '面板：窗口品牌图标已设置' ($null -ne $panel.Icon)
    Check '控制台：品牌图标类存在' ($null -ne ('UiIcon' -as [type]))
    Check '控制台：Esc/Enter 快捷键已实现' ($null -ne $panel.GetType().GetMethod('ProcessCmdKey', [System.Reflection.BindingFlags]'Instance,NonPublic'))
    $panel.Dispose()
} catch { Check '图形界面控制面板' $false $_.Exception.Message }

# ---------- 8d. 图形界面交互：改模式/开关/文字后引擎与配置文件同步 ----------
$uiTmp = Join-Path $env:TEMP ('ps-ui-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $uiTmp | Out-Null
    $oldUi = @{
        AppDir = [PrivacyEngine]::AppDir; Mode = [PrivacyEngine]::Mode; Password = [PrivacyEngine]::Password
        BlockMouse = [PrivacyEngine]::BlockMouse; RemoteDetect = [PrivacyEngine]::RemoteDetect
        RemoteHideOverlay = [PrivacyEngine]::RemoteHideOverlay; CustomText = [PrivacyEngine]::CustomText
        CustomTextPath = [PrivacyEngine]::CustomTextPath; AntiBurn = [PrivacyEngine]::AntiBurn
    }
    [PrivacyEngine]::AppDir = $uiTmp
    [PrivacyEngine]::Password = '9'
    [PrivacyEngine]::Mode = 'maintenance'
    [PrivacyEngine]::BlockMouse = $false
    [PrivacyEngine]::RemoteDetect = $true
    [PrivacyEngine]::RemoteHideOverlay = $true
    [PrivacyEngine]::CustomText = ''
    [PrivacyEngine]::CustomTextPath = Join-Path $uiTmp 'overlay-text.txt'

    function Find-Ctl($root, $tag) {
        foreach ($c in $root.Controls) {
            if ($c.Tag -eq $tag) { return $c }
            $r = Find-Ctl $c $tag
            if ($r) { return $r }
        }
        return $null
    }

    $panel = New-Object ControlPanelForm
    $prim = Find-Ctl $panel 'PrimaryAction'
    Check '面板：主按钮存在且文案正确' ($prim -and ($prim.Text -match '开始遮罩')) ("text=" + $(if ($prim) { $prim.Text } else { '<none>' }))
    $pill = Find-Ctl $panel 'StatusPill'
    Check '面板：状态药丸存在' ($pill -and ($pill.Text -match '未遮罩')) ("text=" + $(if ($pill) { $pill.Text } else { '<none>' }))
    $exitBtn = Find-Ctl $panel 'ExitButton'
    Check '面板：退出按钮存在且为危险样式' ($exitBtn -and $exitBtn.Danger)
    $closeTrayUi = Find-Ctl $panel 'CloseToTray'
    Check '面板：关闭窗口行为设置项存在' ($null -ne $closeTrayUi)
    $logDrawerUi = Find-Ctl $panel 'LogDrawer'
    Check '面板：运行日志抽屉存在且默认隐藏' ((($null -ne $logDrawerUi) -and (-not $logDrawerUi.Visible)))
    $seg = Find-Ctl $panel 'black'
    $seg.Selected = $true
    Check '面板：切模式写入引擎' ([PrivacyEngine]::Mode -eq 'black') ([PrivacyEngine]::Mode)
    Check '面板：纯黑屏时防烧屏置灰' (-not (Find-Ctl $panel 'AntiBurn').Enabled)

    $cb = Find-Ctl $panel 'BlockMouse'
    Check '面板：有密码时屏蔽鼠标可用' ($cb.Enabled)
    $cb.Checked = $true
    Check '面板：勾选开关写入引擎' ([PrivacyEngine]::BlockMouse -eq $true)

    $rd = Find-Ctl $panel 'RemoteDetect'
    $rd.Checked = $false
    Check '面板：关闭远控检测联动收遮罩' ((-not [PrivacyEngine]::RemoteDetect) -and (-not [PrivacyEngine]::RemoteHideOverlay))
    Check '面板：关闭远控检测后收遮罩置灰' (-not (Find-Ctl $panel 'RemoteHideOverlay').Enabled)

    # 关闭远控检测时必须把"远控放行"状态收回来，否则鼠标键盘会一直保持放行
    $fld = [PrivacyEngine].GetField('_remoteActive', [System.Reflection.BindingFlags]'NonPublic,Static')
    $fld.SetValue($null, $true)
    [PrivacyEngine]::SetRemoteDetect($false) | Out-Null
    Check '面板：关闭远控检测时收回远控放行' (-not $fld.GetValue($null))

    $tb = Find-Ctl $panel 'CustomText'
    $tb.Text = 'ui-test'
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 2000) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 50
        if (Test-Path ([PrivacyEngine]::CustomTextPath)) { break }
    }
    $uiText = if (Test-Path ([PrivacyEngine]::CustomTextPath)) { [System.IO.File]::ReadAllText([PrivacyEngine]::CustomTextPath, [System.Text.Encoding]::UTF8) } else { '' }
    Check '面板：自定义文字落到 overlay-text.txt' ($uiText -match 'ui-test') ("text=" + $uiText)
    $cfgUi = [System.IO.File]::ReadAllText((Join-Path $uiTmp 'settings.conf'), [System.Text.Encoding]::UTF8)
    Check '面板：改动自动保存到 settings.conf' (($cfgUi -match 'Mode=black') -and ($cfgUi -match 'BlockMouse=1'))

    $panel.Dispose()
    foreach ($k in $oldUi.Keys) {
        $pi = [PrivacyEngine].GetProperty($k, [System.Reflection.BindingFlags]'Public,Static')
        if ($pi) { $pi.SetValue($null, $oldUi[$k], $null) }
    }
} catch { Check '图形界面交互' $false $_.Exception.Message } finally {
    if ($panel) { try { $panel.Dispose() } catch { } }
    [PrivacyEngine]::AppDir = $root
    if (Test-Path $uiTmp) { Remove-Item $uiTmp -Recurse -Force -ErrorAction SilentlyContinue }
}

# ---------- 9. 远控判定（本机空闲不应误判） ----------
try {
    $why = ''
    $act = [RemoteSession]::IsActive([ref]$why)
    Check '远控判定返回布尔' ($act -is [bool])
    Check '本机空闲不误判为被控' (-not $act) ("why=$why")
    $scan = [RemoteSession]::Scan()
    Check '远控扫描有输出' (-not [string]::IsNullOrWhiteSpace($scan))
} catch { Check '远控判定' $false $_.Exception.Message }

# ---------- 10. 端到端：隔离目录跑 -DemoMs 演示 ----------
$e2e = Join-Path $env:TEMP ('ps-e2e-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $e2e | Out-Null
    Copy-Item $scriptPath (Join-Path $e2e 'privacy-screen.ps1')
    $cfgText = @"
Mode=black
Hotkey=Ctrl+Shift+Alt+F12
AntiBurn=0
BlockMouse=0
BlockTouchpad=0
EatClicks=0
ScreenOff=0
DimBrightness=0
RemoteDetect=0
RemoteHideOverlay=0
"@
    [System.IO.File]::WriteAllText((Join-Path $e2e 'settings.conf'), $cfgText, (New-Object System.Text.UTF8Encoding($false)))
    # 空密码文件：演示期间不装输入钩子，避免影响真实键盘
    [System.IO.File]::WriteAllBytes((Join-Path $e2e 'password.txt'), [byte[]](0xEF, 0xBB, 0xBF))
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $e2e 'privacy-screen.ps1') -DemoMs 2000 2>&1
    $code = $LASTEXITCODE
    Check '端到端演示退出码 0' ($code -eq 0) ("exit=$code  out=" + (($out | Select-Object -Last 3) -join ' | '))
    $logs = @(Get-ChildItem $e2e -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -eq '.log' -or $_.Extension -eq '.txt' })
    Check '演示产生日志文件' ($logs.Count -ge 1) ("files={0}" -f (($logs | ForEach-Object { $_.Name }) -join ','))
    if ($logs.Count -ge 1) {
        $log = (($logs | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8) }) -join "`n")
        Check '日志含“遮罩已显示”' ($log -match '遮罩已显示')
        Check '日志含“遮罩已隐藏”' ($log -match '遮罩已隐藏')
    }
} catch { Check '端到端演示' $false $_.Exception.Message } finally {
    if (Test-Path $e2e) { Remove-Item $e2e -Recurse -Force -ErrorAction SilentlyContinue }
}

# ---------- 10b. 端到端：启动后默认不遮罩，等待托盘手动开始 ----------
$e2e2 = Join-Path $env:TEMP ('ps-start-' + [guid]::NewGuid().ToString('N'))
$appProc = $null
try {
    # 已经有一个隐私屏在托盘里跑着时，单实例互斥锁被占，新进程只会打印"已有实例在运行"然后退出，
    # 启动行为无法验证 —— 这种环境问题记为跳过，不算失败。
    $others = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'privacy-screen\.ps1' })
    if ($others.Count -gt 0) {
        Check '启动后未遮罩（跳过：已有实例在运行）' $true ("pids=" + (($others | ForEach-Object { $_.ProcessId }) -join ','))
    }
    else {
        New-Item -ItemType Directory -Path $e2e2 | Out-Null
        Copy-Item $scriptPath (Join-Path $e2e2 'privacy-screen.ps1')
        $cfgStart = @"
Mode=black
Hotkey=Ctrl+Shift+Alt+F12
AntiBurn=0
BlockMouse=0
BlockTouchpad=0
EatClicks=0
ScreenOff=0
DimBrightness=0
RemoteDetect=0
RemoteHideOverlay=0
"@
        [System.IO.File]::WriteAllText((Join-Path $e2e2 'settings.conf'), $cfgStart, (New-Object System.Text.UTF8Encoding($false)))
        [System.IO.File]::WriteAllBytes((Join-Path $e2e2 'password.txt'), [byte[]](0xEF, 0xBB, 0xBF))
        $appProc = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $e2e2 'privacy-screen.ps1') + '"'), '-StartHidden') -PassThru -WindowStyle Hidden
        $logPath2 = Join-Path $e2e2 'privacy-screen.log'
        $deadline = (Get-Date).AddSeconds(20)
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 300
            if ((Test-Path $logPath2) -and ([System.IO.File]::ReadAllText($logPath2, [System.Text.Encoding]::UTF8) -match '启动流程完成')) { break }
        }
        Start-Sleep -Milliseconds 1500   # 再多等一会儿，确认它不会自己把遮罩盖上
        $log2 = if (Test-Path $logPath2) { [System.IO.File]::ReadAllText($logPath2, [System.Text.Encoding]::UTF8) } else { '' }
        Check '启动后未遮罩（无“遮罩已显示”）' (($log2 -match '启动流程完成') -and ($log2 -notmatch '遮罩已显示')) ("log=" + (($log2 -split "`r`n" | Where-Object { $_ -match '启动流程完成|遮罩已显示' }) -join ' / '))
    }
} catch { Check '启动默认不遮罩' $false $_.Exception.Message } finally {
    if ($appProc -and -not $appProc.HasExited) { try { $appProc.Kill(); } catch { } }
    if (Test-Path $e2e2) { Remove-Item $e2e2 -Recurse -Force -ErrorAction SilentlyContinue }
}

# ---------- 10c. 静默启动器参数转义（-Text "hello world" 必须作为一个带引号的参数转发） ----------
$launcher = Join-Path $root 'silent-launch.exe'
$launcherChild = $null
try {
    if (-not (Test-Path $launcher)) {
        Check '启动器参数转义（跳过：silent-launch.exe 未构建）' $true
    }
    else {
        Start-Process -FilePath $launcher -ArgumentList '-CompileOnly -Text "hello world"'
        $deadline3 = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $deadline3 -and -not $launcherChild) {
            Start-Sleep -Milliseconds 200
            $launcherChild = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*-File*privacy-screen.ps1*' -and $_.CommandLine -like '*hello world*' -and $_.CommandLine -notlike '*Get-CimInstance*' } |
                Select-Object -First 1
        }
        if ($launcherChild) {
            Check '启动器转发含空格参数时保留引号' ($launcherChild.CommandLine -like '*-Text "hello world"*') ("cmd=" + $launcherChild.CommandLine)
        } else {
            Check '启动器转发参数（未捕获到子进程）' $false 'child process not found'
        }
    }
} catch { Check '静默启动器参数转义' $false $_.Exception.Message } finally {
    if ($launcherChild) { try { Stop-Process -Id $launcherChild.ProcessId -Force -ErrorAction SilentlyContinue } catch { } }
}

# ---------- 12. 退出兜底：触控板后台恢复等待与进程退出钩子 ----------
try {
    Check '退出等待：后台空闲时立即返回' ([PrivacyEngine]::WaitDeviceWorkerIdle(200))
    Check '退出等待：等待函数为公开静态方法' ($null -ne [PrivacyEngine].GetMethod('WaitDeviceWorkerIdle'))
    $ei = [PrivacyEngine].GetMethod('EnsureProcessExitHandler', [Reflection.BindingFlags]'NonPublic,Static')
    Check '退出兜底：进程退出钩子已实现' ($null -ne $ei)
    $fld = [PrivacyEngine].GetField('_exitHookRegistered', [Reflection.BindingFlags]'NonPublic,Static')
    Check '退出兜底：钩子有只登记一次的标记' ($null -ne $fld)
    $oe = [PrivacyEngine].GetMethod('OnProcessExitRestore', [Reflection.BindingFlags]'NonPublic,Static')
    $threw = $false
    try { $oe.Invoke($null, @()) } catch { $threw = $true }
    Check '退出兜底：退出处理空闲时安全返回' (-not $threw)
} catch { Check '退出兜底检查' $false $_.Exception.Message }

# ---------- 13. 控制台优先启动的配套 API ----------
try {
    Check '控制台：隐藏主界面方法存在' ($null -ne [PrivacyEngine].GetMethod('HideSettingsPanel'))
    Check '控制台：托盘气泡提示方法存在' ($null -ne [PrivacyEngine].GetMethod('ShowTrayHint'))
    Check '控制台：退出程序方法存在' ($null -ne [PrivacyEngine].GetMethod('ExitApplication'))
    Check '控制台：手动检测远程方法存在' ($null -ne [PrivacyEngine].GetMethod('TestRemoteNow'))
    Check '控制台：远程状态文本字段存在' ($null -ne [PrivacyEngine].GetField('RemoteStatusText'))
    $ip = [PrivacyEngine].GetProperty('IsShuttingDown', [System.Reflection.BindingFlags]'Public,Static')
    Check '控制台：退出标志属性存在' ($null -ne $ip)
    $sm = [PrivacyEngine].GetMethod('Start', [System.Reflection.BindingFlags]'Public,Static')
    Check '引擎：CloseToTray 默认收起到托盘' ([PrivacyEngine]::CloseToTray -eq $true)
    Check 'Start 方法签名兼容（startHidden, openPanel）' ($sm -and $sm.GetParameters().Count -eq 2)
} catch { Check '控制台优先启动 API' $false $_.Exception.Message }
# ---------- 11. 真实配置未被测试改动 ----------
try {
    $nowBytes = if (Test-Path $rootCfg) { [System.IO.File]::ReadAllBytes($rootCfg) } else { $null }
    $same = $false
    if ($null -eq $rootCfgBytes -and $null -eq $nowBytes) { $same = $true }
    elseif ($null -ne $rootCfgBytes -and $null -ne $nowBytes -and $rootCfgBytes.Length -eq $nowBytes.Length) {
        $same = $true
        for ($x = 0; $x -lt $nowBytes.Length; $x++) { if ($rootCfgBytes[$x] -ne $nowBytes[$x]) { $same = $false; break } }
    }
    Check '真实 settings.conf 未被改动' $same
} catch { Check '真实配置校验' $false $_.Exception.Message }

Write-Host ''
Write-Host ("结果：{0} 通过，{1} 失败" -f $script:pass, $script:fail)
if ($script:fail -gt 0) { $results | Where-Object { $_ -like 'FAIL*' } | ForEach-Object { Write-Host $_ }; exit 1 }
exit 0
