# 隐私屏 Privacy Screen

> 离开座位时，用「截图豁免」的全屏遮罩挡住屏幕，AI 的截图调试不受影响，路过的人看不到桌面内容。
>
> A fullscreen privacy overlay with screenshot exclusion — physical screen shows a fake maintenance screen, AI screenshots see the real desktop underneath.

---

## 目录 Table of Contents

- [用途 Purpose](#用途-purpose)
- [环境要求 Requirements](#环境要求-requirements)
- [已知缺陷 Limitations](#已知缺陷-limitations)
- [注意事项 Notes](#注意事项-notes)
- [快速开始 Quick Start](#快速开始-quick-start)
- [图形界面 Control Panel](#图形界面-control-panel)
- [更多文档 Full Documentation](#更多文档-full-documentation)
- [许可与免责 License & Disclaimer](#许可与免责-license--disclaimer)

---

## 用途 Purpose

### 解决什么问题

人离开电脑时，项目/AI 还要继续跑。锁屏会中断 AI 的截图调试（锁屏后黑屏，AI 抓不到东西）；不锁屏屏幕内容会被路过的人看到。

### 怎么解决的

利用 Windows 的 `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)` API，做一个全屏置顶遮罩窗口：

| 视角 | 看到的内容 |
|---|---|
| **物理屏幕前的人** | "系统维护中 · 请勿操作" 遮罩（看不清桌面） |
| **AI 软件截图**（GDI / DXGI / WGC） | Windows 自动把遮罩从截图里剔除 → 看到**真实桌面**，调试不受影响 |
| **AI 键鼠自动化** | 遮罩点击穿透、不抢焦点 → 自动化照常工作 |

### 额外功能

- **静默密码解锁**：遮罩时直接打字输入密码即可解锁，全程无任何提示，室友乱按也不会动到你的项目
- **真人鼠标/触控板屏蔽**：键鼠钩子吞掉真人输入，AI 注入式输入放行；触控板支持设备级禁用（连三指手势都能切断）
- **远程控制联动**：检测到向日葵/AweSun 被控时自动收起遮罩，断开后自动恢复
- **防烧屏**：文字像素漂移 + 背景亮度微变，OLED/IPS 长时间显示也不留残影
- **托盘菜单 + 图形界面**：启动后默认**不遮罩**；右键 → 『开始遮罩…』→ 输入一遍密码确认 → 查看解锁方式 → 才盖遮罩。状态行/主操作随遮罩状态切换，所有开关自动保存；也可以打开控制面板一次性看到全部设置

### 不解决什么

- ❌ 不是安全锁（任务管理器可结束进程）——是"防窥"不是"防盗"
- ❌ 防不了手机拍照/摄像头——只作用于软件截图
- ❌ 不能在锁屏状态下工作——锁屏本身就会中断 AI 截图

---

## 环境要求 Requirements

| 项目 | 要求 |
|---|---|
| **系统** | Windows 10 2004 (build 19041) 及以上（WDA_EXCLUDEFROMCAPTURE 从这版开始支持） |
| **运行时** | PowerShell 5.1（Windows 自带），无需安装额外依赖 |
| **.NET** | 随 PowerShell 附带的 .NET Framework 4.x 即可（WinForms / GDI+ / P/Invoke） |
| **权限** | 普通用户即可运行；设备级触控板禁用需一次管理员权限（配置计划任务，之后不用再提权） |
| **显示器** | 单屏/多屏均可；混合 DPI 多屏可能有几像素偏差 |
| **截图豁免验证** | 不同截图路径对豁免的支持程度不同，**首次使用请跑 `selfcheck.ps1` 实测** |

### AI 工具兼容性参考

| 截图路径 | 代表工具 | 豁免是否生效 |
|---|---|---|
| GDI (BitBlt) | mss、PIL ImageGrab、pyautogui | ✅ 生效（已实测） |
| DXGI (Desktop Duplication) | OBS、基于 Desktop Duplication 的截图 | ✅ 生效（已实测） |
| WGC (Windows.Graphics.Capture) | 新版电脑操作类代理、Win11 截图工具 | ✅ 按微软文档应生效（建议实测） |

---

## 已知缺陷 Limitations

1. **不是安全锁**：任何能碰到电脑的人都可以 `Ctrl+Alt+Del` → 任务管理器 → 结束 PowerShell 进程，遮罩随之消失。本工具是"防路过的人瞟一眼"，不是"防有物理接触的攻击者"。

2. **个别抓屏方式可能不尊重豁免**：`WDA_EXCLUDEFROMCAPTURE` 是 Windows 提供的机制，但某些驱动级或内核级的截屏软件可能绕过它。以 `selfcheck.ps1` 实测为准。

3. **注册表触控板开关在 Win11 新版本上对手势无效**：`HKCU\...\PrecisionTouchPad\Status\Enabled` 写成功了，但三指/四指手势仍然可用（Win11 build 26200 实测）。需要真正切断手势请配置设备级禁用（`setup-touchpad.cmd`）。

4. **混合 DPI 多显示器有像素偏差**：不同缩放比例的显示器混插时，遮罩可能有 ±几像素的错位。单屏或同缩放比例无此问题。

5. **进程被强杀后亮度可能不恢复**：如果用了 `-DimBrightness` 且进程被强制结束，显示器亮度会停在最低值。重新运行脚本再正常退出一次即可恢复；或者手动调亮度。

6. **DXGI 排他性**：每个显示器同一时刻只能有一个程序用 Desktop Duplication。AI 工具若正在用 DXGI 抓屏，selfcheck 的 DXGI 部分会提示不可用（先关掉 AI 再测）。

7. **灭屏后无法看到输入反馈**：`-ScreenOff` 模式下显示器断电，键盘仍能捕获密码但没有任何视觉反馈，输错了也不知道。这是设计使然（静默解锁），但首次使用可能不适应。

8. **远程检测判据是"被控标志窗口"**：默认只认 class 含 `OrayPrivacy` 的窗口（本机自己开向日葵主窗口不算被控，否则会误放下遮罩）。如果远程工具被控时不弹该窗口（或你用的工具不在默认进程列表里），自动检测不会触发：可用 `-RemoteProcesses` 自定义进程名、`-RemoteSessionClasses` 自定义标志窗口类，或用热键 `Ctrl+Shift+Alt+R` 手动切换。

---

## 注意事项 Notes

### 使用前必做

- **先跑 selfcheck**：`selfcheck.ps1` 用 GDI+DXGI 双路径实测豁免是否生效，确认你的 AI 工具对应的截图路径能正常看到桌面再日常使用
- **设个密码**：默认密码 `1234`，首次使用建议改掉。托盘 → 密码与热键 → 修改密码…（每次开始遮罩前都会让你先输入一遍，确认没忘）

### 紧急情况

| 情况 | 怎么办 |
|---|---|
| 鼠标触控板都没反应，是不是死机了？ | 敲密码解锁；或 `Ctrl+Alt+Del` → 任务管理器 → 结束 PowerShell |
| 触控板卡在禁用状态 | 双击 `restore-touchpad.cmd`，或 `privacy-screen.ps1 -FixTouchpad` |
| 亮度没恢复 | 重新运行脚本再正常退出一次，或手动调显示器亮度 |
| 新旧版本冲突（提示已有实例） | 用 `silent-launch.exe -Replace` 让新版顶掉旧版 |

### 日常使用建议

- **双击 `silent-launch.exe` 启动**（完全无窗口），程序常驻托盘、默认不遮罩；离开前右键托盘『开始遮罩…』→ 确认密码 → 看完解锁提示再确认
- OLED 屏幕长时间离开建议用 `-Mode black`（纯黑）：黑像素本身不发光，比"显示一张深色图"更护屏；纯黑模式下防烧屏会被自动关闭（漂移会破坏纯黑画面）
- 担心室友按 Win+L 锁屏中断 AI？可参考 README 末尾的"防误锁屏"章节禁用锁定功能
- 所有运行时开关状态自动保存到 `settings.conf`，下次启动恢复上次的配置
- **Num Lock 不会被屏蔽**——数字键盘锁开关始终可用，不影响密码输入

---

## 快速开始 Quick Start

```bat
:: Simplest: double-click
run.cmd

:: Or from command line
powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1
```

启动后**不会自动遮罩**：程序常驻托盘（蓝色圆点）。右键托盘 → 『开始遮罩…』→ 输入一遍密码确认 → 查看解锁方式（密码 / 热键）→ 确认后遮罩才盖住所有显示器。热键 **Ctrl+Shift+Alt+F12** 与双击托盘图标走同一流程；遮罩中设了密码时热键不会收起，需直接在键盘上输入密码解锁。

想一次看到全部设置：双击 **`open-settings.cmd`**（或在已运行的托盘图标上右键 → 工具 → 打开设置界面…），见下一节。

---

## 图形界面 Control Panel

`privacy-screen.ps1 -Settings`（或双击 `open-settings.cmd`）会打开一个现代化的暗色控制面板，与托盘菜单**共用同一套引擎开关**（改动立即生效、自动保存、同样写日志）：

- **暗色主题 + 卡片式分区**：深色背景、圆角卡片、细分隔线，标题栏也会切换为深色（Win10 2004+）
- **分段式模式选择**：维护伪装 / 纯黑屏 / 锁屏伪装 / 自定义图片，选中项高亮描边
- **开关式选项**：8 个运行开关全部是自绘开关（不是系统复选框），点开关或点文字都能切换
- **主次按钮**：右上角「开始遮罩 / 停止遮罩」为高亮主按钮，其余为低调描边按钮，带悬停反馈
- **状态一目了然**：遮罩中为绿色圆点，未遮罩为灰色；同时显示模式、解锁方式、远程状态

| 区域 | 内容 |
|---|---|
| 顶部 | 遮罩状态、当前模式、解锁方式、远程状态；右侧是「开始遮罩 / 停止遮罩」主按钮 |
| 遮罩模式 | 维护伪装 / 纯黑屏 / 锁屏伪装 / 自定义图片（图片模式会弹出文件选择框） |
| 自定义文字 | 多行编辑，停止输入约 0.5 秒后自动应用并写回 `overlay-text.txt`；只对维护伪装/锁屏伪装生效 |
| 屏蔽与显示 | 屏蔽鼠标、屏蔽触控板、吞掉点击、压亮度、防烧屏、物理灭屏、远程检测、被控时自动收起遮罩 |
| 密码与热键 | 修改/关闭密码、修改切换热键（注册失败会明确提示，不会假装成功） |
| 底部 | 打开日志、打开程序目录、刷新状态 |

说明：

- 关闭面板不会退出程序，仍常驻托盘；再次打开会复用同一个窗口
- 冲突项自动避让并置灰：未设密码时屏蔽鼠标/物理灭屏不可用；纯黑屏/图片/灭屏时防烧屏不可用；灭屏时压亮度不可用；关闭远程检测时「被控时自动收起遮罩」不可用。被规则拒绝的切换会立即把开关拨回真实状态，不会出现"看着是开、实际是关"
- 启动时想直接打开面板：`silent-launch.exe -Settings`（无窗口）或 `privacy-screen.ps1 -Settings`
- 如果程序已经在运行，再执行 `-Settings` 会弹窗提示去托盘打开，而不是静默失败

---

## 托盘菜单 Tray Menu

| Item | Description |
|---|---|
| ● 遮罩中 · 输入密码解锁 / ○ 未遮罩 · 点击下方开始 | Status line (disabled, always first) — current state at a glance |
| 停止遮罩… | Shown only while masked: asks for the password first, then hides |
| 开始遮罩…（先确认密码） | Shown only while unmasked (bold): confirm password → unlock hint → mask |
| 遮罩模式 → | Submenu: 维护伪装 / 纯黑屏 / 锁屏伪装 / 自定义图片… (switches live if overlay is shown; image asks for a file first) |
| 屏蔽与显示 → | Runtime toggles: |
| 　☑ 防烧屏 | Pixel drift + subtle brightness variation |
| 　☑ 屏蔽鼠标 | Block real mouse input; AI injected input passes through |
| 　☑ 屏蔽触控板 | Device-level / registry touchpad + gesture disable |
| 　☐ 吞掉点击 | Overlay eats clicks (off by default — clicks pass through to AI) |
| 　☐ 灭屏 | Turn off monitor power when overlay is shown |
| 　☐ 压亮度 | Lower physical brightness when overlay is shown |
| 远程控制 → | |
| 　☑ 检测远程控制 | Detect Sunlogin/AweSun remote control sessions |
| 　☑ 被控时自动收起遮罩 | Hide overlay when remotely controlled (off = only pass through input) |
| 　立即检测一次 | Run detection now, verdict is written to the log |
| 密码与热键 → | |
| 　修改密码… | Dialog to set new password, saved to `password.txt`, effective immediately |
| 　关闭密码 | Clear password and delete `password.txt` (also disables mouse block & screen-off) |
| 　修改切换热键… | Dialog to change the show/hide hotkey, saved to `settings.conf` |
| 　当前热键：xxx | Shows current hotkey (disabled) |
| 工具 → | **打开设置界面…**（图形化控制面板） / 打开运行日志 / 打开程序目录 |
| 退出 | Exit program |

> Checkmarks reflect current state. Switching while overlay is shown auto-refreshes it.
> All settings are persisted to `settings.conf` automatically.

### 遮罩模式与内容 Color Modes & What Gets Shown

每种模式显示什么**严格隔离**，不会串台（以前纯黑屏也会显示自定义文字，已修复）：

| 模式 | 背景 | 文字 | 说明 |
|---|---|---|---|
| 维护伪装 `maintenance` | 深色 | 内置维护文字 / 自定义文字 | 默认模式 |
| 纯黑屏 `black` | 纯黑（#000000） | **无** | 忽略 `-Text` 与 `遮罩文字.txt` |
| 锁屏伪装 `lockstyle` | 当前壁纸 | 时钟 `HH:mm` + 日期 + 自定义文字 | 模仿真实锁屏，精确到分钟 |
| 图片 `image` | `-ImagePath` 指定图片，或在托盘/控制面板里选择图片 | **无** | 缺图时自动回退为纯黑屏并写日志；选择过的图片路径会随 `settings.conf` 保存 |

> 自定义文字（`-Text` 参数或 `遮罩文字.txt`）只对**维护伪装 / 锁屏伪装**生效；纯黑屏与图片模式一律不叠文字。

### 互斥与联动规则 Constraints & Dependencies

To prevent unrecoverable states or wasted resources, these rules apply automatically:

| Rule | Description |
|---|---|
| 灭屏需密码 | Can't enable screen-off without a password (can't unlock otherwise); clearing password disables screen-off |
| 灭屏→防烧屏 | Screen-off auto-disables anti-burn (meaningless when screen is off); restored when screen-off is turned off |
| 灭屏→压亮度 | Screen-off auto-disables dim-brightness; restored when screen-off is turned off |
| 屏蔽鼠标需密码 | Can't enable mouse block without a password; clearing password disables it |
| 远控收遮罩需远程检测 | Can't enable remote-hide without remote-detect; disabling remote-detect auto-disables remote-hide |
| 黑屏/图片模式→防烧屏 | Black/image modes force anti-burn off (drift would break a pure black / picture screen); the tray item is greyed out |
| 图片模式需图片 | `-Mode image` without a valid `-ImagePath` falls back to pure black (logged) |

> 所有冲突在**启动、切换模式、开始遮罩前**统一校验（`NormalizeConflicts`），自动关闭冲突项并写日志 `设置冲突：…`；托盘里当前不可用的开关会置灰并带悬停提示。

---

## 自检 Self-Check

**Before first use, verify the screenshot exclusion works on your machine** (~6 seconds, a pink test block appears twice in the bottom-right corner — confirm you can see it with your eyes):

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File .\selfcheck.ps1
```

The self-test compares three phases (baseline / no-exclusion control / with-exclusion) across both GDI and DXGI capture paths. The result tells you directly whether your AI's screenshot library will see the real desktop or the overlay:

- **GDI** path ≈ mss, PIL ImageGrab, pyautogui (most common for Python AI agents)
- **DXGI** path ≈ OBS, Desktop Duplication-based capture
- **WGC** (Windows.Graphics.Capture, used by newer capture tools / computer-use agents) should also respect the exclusion per Microsoft docs; not directly tested here — verify with your actual AI tool.

### 全局回归测试 Global Test Suite

改完代码后跑一遍（约 20 秒，中途会显示一次 2 秒的黑色演示遮罩）：

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File .\test-suite.ps1
```

覆盖 88 项：C# 编译 / UTF-8 BOM / 热键解析（含多主键拒绝）/ 密码净化 / 设置读写往返（含图片模式与图片路径、非法模式拒绝）/ 4 线程日志并发 / 锁屏文本无秒 / 25 轮遮罩对象开关的 GDI+USER 句柄与内存 / 新托盘布局（状态行 + 单个主操作）/ 无密码时的开始确认 / **开始遮罩二次确认编排（密码步→解锁提示步，任一步取消都不遮罩）** / **单项设置入口的冲突避让（无密码拒绝屏蔽鼠标/灭屏、灭屏拒绝压亮度/防烧屏、黑屏拒绝防烧屏、缺图拒绝图片模式等）** / 控制面板构造与控件完整性 / **控制面板交互（切模式、开关切换、冲突项置灰、自定义文字落盘、联动关闭远控收遮罩、自动写回 settings.conf）** / 远控判定不误报 / **退出兜底（后台空闲立即返回、退出处理可安全调用、钩子只登记一次）** / 端到端 `-DemoMs` 演示（含日志断言）/ **端到端"启动后默认不遮罩"** / 真实 `settings.conf` 未被测试改动。全部 PASS 才算通过，失败项会直接打印原因；测试只使用 `%TEMP%` 临时目录，不会改动你的真实配置。

---

## 常用参数 Parameters

| Parameter | Description |
|---|---|
| `-Mode maintenance` (default) | Dark overlay + "System maintenance" + fake progress percentage |
| `-Mode black` | Pure black screen (looks like monitor is off) |
| `-Mode lockstyle` | Lock screen wallpaper + large clock (`HH:mm`, no seconds — the text is stable within a minute, so nothing redraws every second) + "Locked · Do not touch" |
| `-Mode image -ImagePath path` | Custom image overlay |
| `-Text 'line1\|line2'` | Custom overlay text; use `\|` or newlines (or `\n`) for multiple lines; works with any mode. **If `-Text` is not set, reads from `overlay-text.txt` in the same directory** |
| `-Password 1234` | **Default: 1234**. Type password silently to unlock while overlay is shown (no prompts, nothing typed into your project); pass `-Password ''` to disable password (hotkey toggles directly) |
| `-Hotkey 'Ctrl+Shift+Alt+F12'` | Custom hotkey (supports F1-F24, letters, Esc, Pause, etc.) |
| `-ScreenOff` | Turn off monitor power when overlay is shown (more convincing "away" look; any keyboard/mouse input wakes the monitor, but overlay remains) |
| `-DimBrightness` | Lower physical brightness to minimum when overlay is shown, auto-restore when hidden (fallback beyond `-ScreenOff`) |
| `-EatClicks` | Overlay eats mouse clicks (default: clicks pass through for AI; **enabling this also blocks AI mouse input**) |
| `-KeyboardOnly` | Block the keyboard only; mouse, touchpad and clicks all pass through (equivalent to `-BlockMouse:$false -BlockTouchpad:$false -EatClicks:$false`). Requires a password, otherwise the keyboard isn't swallowed at all |
| `-BlockMouse` (on by default) | **Block real mouse input** during overlay (movement, clicks, scroll all ignored); AI injected mouse input passes through. `-BlockMouse:$false` to disable |
| `-BlockTouchpad` (on by default) | **Disable entire precision touchpad** during overlay (3/4-finger gestures, tap all disabled), auto-restore on unlock. `-BlockTouchpad:$false` to disable |
| `-FixTouchpad` | Emergency: restore touchpad and exit (use if touchpad is stuck disabled) |
| `-RemoteDetect` (on by default) | Detect remote control (Sunlogin/AweSun) and don't interfere |
| `-RemoteHideOverlay` (on by default) | **Hide entire overlay** when remotely controlled, auto-restore on disconnect; `:$false` to only pass through input while keeping overlay |
| `-RemoteEndDelaySec 15` | Debounce seconds for disconnect detection (brief disappearance of detection criteria won't immediately restore overlay) |
| `-RemoteProcesses names` | Remote tool process names to monitor, default `AweSun,awesun_guard,SunloginClient,SunloginRemote` |
| `-RemoteSessionClasses classes` | 判定「被控标志窗口」的窗口类名片段（分号分隔），默认 `OrayPrivacy`。你的向日葵版本若用别的类名，先用 `-ScanRemote` 查出可见窗口的 class 再填这里 |
| `-ScanRemote` | Diagnostic: print remote tool process/window/TCP connections and detection result |
| `-SetupTouchpadDevice` | One-time setup: create scheduled tasks for touchpad device disable/enable (requires admin, UAC prompt) |
| `-RemoveTouchpadDevice` | Remove the two scheduled tasks and device record |
| `-TouchpadMode auto\|registry\|device\|off` | Touchpad blocking mode, default `auto` (device-level if configured, registry otherwise) |
| `-TouchpadInstanceId "ID"` | Manually specify touchpad device instance ID (when auto-detection is inaccurate) |
| `-Settings` | Open the graphical control panel at startup (tray app keeps running; closing the panel doesn't exit) |
| `-Replace` | Kill old Privacy Screen instances before starting (use when old instance holds the single-instance lock) |
| `-AntiBurn` (on by default) | Anti-burn-in: text/image drifts slightly every 20s + subtle background brightness change. `-AntiBurn:$false` to disable |
| `-HideConsole` | Hide console window (use with `silent-launch.exe` for completely windowless operation) |
| `-StartHidden` | Kept for compatibility only: startup **no longer auto-masks** (tray 『开始遮罩…』does), so this is a logged no-op |
| `-SelfTest` | Quick GDI self-test (use selfcheck.ps1 for full dual-path test) |
| `-CompileOnly` | Compile-check only, no windows |

Examples:

```bat
:: Maintenance overlay + password + screen-off (double protection)
powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Password 1234 -ScreenOff

:: No password (hotkey / tray toggles directly; start still asks no password)
powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Password ''

:: Lock screen wallpaper disguise
powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Mode lockstyle

:: Custom text (| separates lines) with password
powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -Text 'Running experiment|Do not touch|Be right back' -Password 1234

:: Silent windowless operation (daily use: just double-click silent-launch.exe)
powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -HideConsole

:: Keep physical mouse usable (rely only on touchpad disable for gestures)
powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -BlockMouse:$false

:: Keyboard-only blocking: mouse / touchpad / clicks keep working (needs a password)
powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -KeyboardOnly
```

---

## 鼠标 / 触控板 / 手势屏蔽 Mouse & Touchpad Blocking

Three layers of blocking during overlay:

| Layer | Parameter | Effect |
|---|---|---|
| Keyboard/mouse hook | `-BlockMouse` (on) | Blocks real mouse movement, clicks, scroll; AI injected input passes through |
| Touchpad disable | `-BlockTouchpad` (on) | Two modes: registry / device-level |
| Gesture switches | Follows touchpad | Registry mode also sets `ThreeFingerSlide/Tap`, `FourFingerSlide/Tap` to 0 |

**Why gestures need separate handling**: 3/4-finger gestures are processed by the system gesture engine directly and don't generate mouse/keyboard events, so hooks can't block them — the touchpad itself must be disabled.

### Registry mode (default, no admin needed)
Writes `HKCU\...\PrecisionTouchPad\Status\Enabled=0`.

> ⚠️ **On Win11 build 26200 this switch writes successfully but 3-finger gestures still work** — Windows doesn't apply it to the gesture engine in real time. Use as fallback only.

### Device-level mode (recommended, truly blocks gestures)
One-time setup (one UAC prompt, then no more elevation needed) — **just double-click `setup-touchpad.cmd`**, or run from this directory:

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File .\privacy-screen.ps1 -SetupTouchpadDevice
```

It auto-detects the touchpad device (use `-TouchpadInstanceId "ID"` to specify manually if detection is off) and creates two scheduled tasks `PrivacyScreen-TouchpadOff/On` (`pnputil /disable-device` and `/enable-device`, running with highest privileges). After that, starting Privacy Screen disables the touchpad device via the task — **pointer and 3/4-finger gestures all stop working** — and re-enables on unlock.

- Undo: `privacy-screen.ps1 -RemoveTouchpadDevice`
- Touchpad stuck disabled? Run `restore-touchpad.cmd` (device mode triggers the enable task and **verifies the actual device state**)
- **State is verified**: after disable/enable, device node status is confirmed via `cfgmgr32`, logs say "and confirmed working" or "not confirmed (status=… problem=…)"
- **Startup self-healing**: every launch checks touchpad state; if previous run was killed while disabled, it auto-restores
- Restore points: the moment you type password to hide overlay, and when you exit from tray
- Other options: `-TouchpadMode auto|registry|device|off`

### Notes

- Unlock is by password only (typing), so mouse block **requires a password**; if you pass `-Password ''`, the program auto-disables mouse block and warns
- Keep touchpad enabled: `-TouchpadMode off`
- **Emergency exit**: `Ctrl+Alt+Del` → Task Manager → End `Windows PowerShell`. This key combo is handled by the system and can't be blocked
- Mouse/keyboard hooks are global — a USB mouse will also be blocked

Every show/unlock event is logged to **`privacy-screen.log`** (e.g. "touchpad device disabled via scheduled task" or failure reason). Check it first when troubleshooting.

---

## 诊断 Diagnostics

For issues like "blocking not working" or "remote detection not triggering", run the diagnostic script to capture real signals:

```bat
diagnose.cmd
```

It guides you through three phases (idle baseline → connect with phone Sunlogin and do various operations/gestures → disconnect), takes ~100 seconds total, only listens — never blocks. Results written to **`diagnose.log`**, including:

- `injected` flag and `extra` info for every keyboard/mouse event (determines if input is "real HID" or "injected")
- Raw Input detected **input device names** (distinguishes touchpad / Sunlogin virtual HID / regular mouse)
- Sunlogin process count, windows (with visibility/class/title), TCP/UDP connection changes
- Touchpad and other PnP device list (for device-level disable setup)

---

## 卡死排障 Hang / Not Responding

2026-10-09 出现过一次被 Windows 判定为"停止响应"：事件查看器 → Windows 日志 → 应用程序 里记录为 **Application Hang**（来源 `powershell.exe`，时间 18:47:42），日志最后停在 18:39:22 的功能开关操作上。已定位并修复四类会卡住 UI / 输入线程的写法：

| 原因 | 现在的做法 |
|---|---|
| 在键盘/鼠标钩子回调里做耗时操作（会让**全系统输入**一起卡住，程序也会被判定挂起） | 钩子只登记意图，实际动作延后到消息循环执行（`RunDeferred`） |
| `Show()/Hide()` 里同步等待触控板设备任务（`WaitForExit` 最多 8 秒 + 20×400ms 轮询） | 全部移到后台线程（`DeviceWorkAsync`）；触控板禁用/启用由计划任务独立执行，程序退出也不影响其完成 |
| 灭屏用的**广播 `SendMessage`** 一旦遇到无响应窗口，会把 UI 线程永久拖住 | 改为**后台线程**发送、优先只发给桌面 shell 窗口（毫秒级返回），失败才回退带超时的广播；UI 线程绝不等待（2026-11-26 事故后收紧） |
| 事件处理里未捕获的异常会弹出**模态错误框**，而框在全屏遮罩后面看不见，表现就是卡死 | 统一改为写日志（`未处理异常(UI线程)` / `未处理异常(进程)`） |
| **启动时在 UI 线程上同步做远程检测**（`RemoteSession.IsActive` 要枚举进程+窗口+TCP 表，实测首次耗时数秒）→ 启动后 4~6 秒界面无响应 | 检测整体移到**后台线程**，结果再切回 UI 线程处理（`PollRemote` + `OnUiThread`），并记录单次耗时 |

另外有一次"**卡死 + 一闪一闪 + 密码不管用**"其实不是阻塞，而是**远程检测误判**：旧判据是"远程工具出现任意可见窗口"，于是你本机自己打开向日葵窗口就被当成"正在被远控" → 遮罩被自动收起、你盖上又被收起、反复切换看起来像闪烁，密码也"像没生效"。判据已收紧为只认被控标志窗口（见「远程控制联动」一节）。

还有一次"**锁屏伪装模式下整屏每秒闪一下**"（2026-11-26 真实用户反馈）是**渲染**问题，不是卡死：旧实现钟表显示 `HH:mm:ss`，文字放在 `Dock=Fill` 的全屏透明 `Label` 里，而 Label 挂在用拉伸壁纸做背景、**没有双缓冲**的 `Panel` 上 —— 每跳一秒就要把整屏壁纸重绘一遍，肉眼看就是整屏一闪。现在两处都改了：

- 时钟只显示 `HH:mm`（与真实 Windows 锁屏一致）；同一分钟内文字不变就**完全不重绘**，秒不会触发任何刷新
- 遮罩不再使用任何子控件，改为窗口自己**双缓冲自绘**（壁纸 + 文字一次画完，没有中间状态外露）；文字刷新只让文字所在的横条区域失效，壁纸不会整屏重画（实测 1280×720 下重绘区域 240px 高，约 1/3 屏）

2026-11-26 还做了一次**整体逻辑审查**（配合 `test-suite.ps1` 全局回归），修掉一批"平时不报错、久用才暴露"的问题：

| 问题 | 修复 |
|---|---|
| 日志无锁，后台线程与 UI 线程同时写会偶发"文件被占用"丢行 | 加锁 + 失败重试一次 |
| 每次收起/显示遮罩都漏掉整屏壁纸、字体和两个计时器（4K 屏每轮约 30MB） | `OverlayForm.Dispose` 全部释放（实测 25 轮开关后 GDI/USER 句柄与内存增量为 0） |
| 密码若含符号或大写字母，遮罩期间永远打不出来（钩子只认数字/小写字母，且没有输入法）= 自锁 | 保存时统一小写并剔除非法字符（托盘改密码会直接拒绝并提示）；`password.txt` 与命令行里的密码同样净化并告警 |
| 没有密码时键盘也被吞掉 | 无密码不装吞键逻辑，遮罩期间键盘照常可用（此时仍可用热键收起） |
| 创建遮罩途中失败会留下"看不见但置顶"的窗口 | 失败即清理已建窗口并写日志，不残留 |
| 托盘菜单重建时旧菜单泄漏、图标 HICON 泄漏、热键原生窗口泄漏、退出时远程定时器/菜单未释放 | 分别延迟释放旧菜单、`Clone` 后 `DestroyIcon`、改 `DestroyHandle`、退出统一清理 |
| 远控结束前用户手动收起遮罩，之后远程断开又被自动盖回 | 用户主动收起会清除"被远控收起"标记；远控进行中热键也不会把遮罩盖回去 |

2026-11-26 晚又踩到一次"**按密码没反应 + 屏幕在开关之间反复横跳**"（真实用户反馈）：

- 日志与看门狗证实 UI 线程连续 **约 2 分 20 秒**完全不响应（事件查看器同时记录了 `AppHangTransient`，来源 `powershell.exe`，时间 21:10:44），期间遮罩已经盖上，但**键盘钩子还没装好** —— 所以按密码毫无反应
- 根因在 `Show()`：盖遮罩后先同步广播 `SC_MONITORPOWER` 灭屏，再装输入钩子。广播虽然带 3 秒超时，但超时是**按窗口逐个计算**的；这台机器顶层窗口 750+，遇到无响应窗口会累积成分钟级阻塞。阻塞期间不同窗口反复处理电源消息，显示器就表现为**开/关反复横跳**
- 修复：灭屏/亮屏改为**后台线程串行发送**（UI 线程只登记目标状态并立即返回），优先发给桌面 shell 窗口（实测 4ms 返回），失败才回退广播；钩子安装不再被这件事挡在后面
- 新增日志便于事后定位这一步："开始遮罩：等待输入确认密码… / 密码确认通过 / 用户已确认，开始显示遮罩"，以及"遮罩窗口创建与显示耗时""输入钩子安装耗时"（≥500ms 才记）


现在日志里还会记录 UI 心跳，便于事后定位：

```
警告：UI 线程已约 N 秒无响应（可能被耗时操作或异常弹窗阻塞）。
UI 线程已恢复响应。
```

再遇到卡死，把 `隐私屏日志.txt` 最后几行 + 事件查看器里那条 Application Hang 的时间发我即可。

---

## 2026-12-12 缺陷修复 Fixed Issues

| 问题 | 修复 |
|---|---|
| **图片模式无法持久化**：托盘菜单没有图片模式，`LoadSettings` 也明确排除了 `image`，重启后悄悄丢失 | 配置文件保存/恢复 `ImagePath`，模式列表接纳 `image`；托盘与面板都能选图后切到图片模式 |
| **触控板禁用/恢复可能抢跑**：每次 Show/Hide 各起一个后台线程，"恢复"可能先完成、"禁用"后落地 —— 解锁后触控板仍是死的 | 改为「最新目标状态 + 单工作线程」串行执行（与显示器电源同一模式），最后落地的一定是最后一次请求 |
| **启动器破坏带空格的参数**：`silent-launch.exe` 把参数直接拼成一行，`-Text "hello world"`、含空格的图片路径会被拆成多个参数 | 按 `CommandLineToArgvW` 规则转义每个参数（反斜杠/引号完整处理） |
| **密码保存失败仍提示成功**：写 `password.txt` 的异常被吞掉，界面照旧说"已保存"，重启后悄悄恢复旧密码 | 保存失败会写日志并弹窗明确告知；关闭密码时若删不掉文件则改写为空文件，避免旧密码复活 |
| **配置读写静默失败**：`SaveSettings` / `LoadSettings` 的异常全部吞掉，磁盘只读、文件被占用时毫无提示 | 两侧都记日志；日志路径提前初始化，读取阶段失败也能落盘 |
| **热键解析接受多个主键**：`Ctrl+F11+F12` 只保留最后一个，注册出的热键与用户预期不符 | 直接拒绝含多个主键的写法；热键被占用时托盘/面板都会明确提示，原热键保持不变 |
| **设置被拒绝后菜单勾选状态不回滚**（例如无密码时勾"屏蔽鼠标"） | 托盘开关回调改为返回成功与否，被拒绝时立即重建菜单显示真实值 |
| **新增图形化控制面板** | 见上文「图形界面 Control Panel」，与托盘共用同一套设置入口；暗色现代化主题、分段式模式选择、自绘开关、深色标题栏 |
| **开始遮罩的二次确认被拆成可测试的编排** | `ConfirmStartCore(密码确认, 解锁提示)`：先验密码、再让用户看解锁方式并确认，任一步取消都不遮罩；所有入口（托盘/热键/双击/面板）都走同一函数 |
| **单项设置入口缺少冲突校验**（只靠启动时 `NormalizeConflicts` 收口，运行时仍可能写入冲突值） | 每个 `Set*` 入口在赋值前先校验并拒绝；图片模式现在同时要求文件真实存在；面板上对应开关立即置灰/回滚 |
| **与上游 review #3 对齐** | 保留 `-KeyboardOnly`、触控板串行 worker 的退出竞态加固（退出阶段只允许恢复）、`settings.conf` 写失败托盘气泡、`password.txt` 临时文件+回读校验、`silent-launch.vbs` 参数转义；本分支在此之上增加图形界面与运行时避让 |
| **关闭"屏蔽触控板"后触控板仍保持禁用**（PR #4 review） | 恢复以"本进程是否真的禁用过"为准（`_touchpadTaken` / `_touchpadDisabled`）：`Hide()`/退出都会恢复，不再依赖当前 `BlockTouchpad` 配置值 |
| **退出时可能重置用户自己的触控板/手势设置**（PR #4 review） | 从未禁用过就完全不调用 `Touchpad.Restore()`；只有确认落地过禁用才触发恢复或 `DeviceEnableFast` |
| **`-DemoMs`/异常退出时触控板恢复被进程退出腰斩**（演练时真机实测） | Demo 与 `Start()` 共用 `EnsureProcessExitHandler()` 兜底；`Shutdown()` 先等后台恢复（≤2 秒），进程退出处理再等 1.5 秒；超时只记日志不阻塞 |
| **面板「选择图片…」只能选一次**（PR #4 review） | 按钮每次都调用 `PickImageFile()`；新增 `UseImageFile()`，已处于图片模式时再次选图会替换并保存 |
| **改热键失败会连原热键一起失效**（PR #4 review） | 先在新 host 注册成功，再拆旧 host；失败时原组合保持有效，界面提示与实际一致 |
| **面板反复开关积累 GDI 对象 / 自绘控件无无障碍名称**（PR #4 review） | 字体改为按字号缓存复用（15 轮开关 GDI/USER 句柄零增长）；Toggle/Segment/输入框补 `AccessibleRole`/`AccessibleName`；开始遮罩时自动收起面板 |

---

## 远程控制联动 Remote Control Integration

Use case: you're away from your PC, controlling it via phone with Sunlogin; after disconnect, privacy protection auto-restores.

**Default behavior (`-RemoteHideOverlay`, tested and working)**:

- **判据（重要，2026-10-09 修订）**: 只有出现「被控标志窗口」才判定正在被远控 —— 实测标志窗口 class 含 `OrayPrivacy`（真被控时出现的提示/隐私窗口）。
  **本机自己打开向日葵主窗口不算**：`FlutterMultiWindow`、`FLUTTER_RUNNER_WIN32_WINDOW`、`MbToolTip`、`MiniBlinkTimerWindowClass`、`IME`、`GDI+ Hook Window Class` 等工具自身界面窗口会被忽略。否则会出现"遮罩被自动收起/反复切换、看起来像密码失灵"的误判。
  （旧版用的是"远程工具出现任意可见窗口"，这就是 10-09 那次闪烁的根因。）
  Detection criterion: only the marker window counts (class contains `OrayPrivacy` by default); the tool's own UI windows are ignored. Adjust the whitelist with `-RemoteSessionClasses` (semicolon-separated substrings).
- 检测在**后台线程**执行：`IsActive` 要枚举进程 + 顶层窗口 + TCP 表，实测首次调用可能耗时数秒，放在 UI 线程上会让程序被判「停止响应」
- **Remote control detected** → **auto-hides entire overlay**, restores mouse/keyboard/touchpad → remote side definitely sees real desktop, operations work normally (doesn't depend on whether Sunlogin respects screenshot exclusion)
- **Remote control ends** → **auto-restores overlay**, mouse block and touchpad device-level disable both come back
- **15-second debounce** (`-RemoteEndDelaySec`): brief disappearance of the detection criterion (e.g. prompt bar auto-hides) won't immediately restore, prevents flicker
- **Fallback hotkey `Ctrl+Shift+Alt+R`**: handled inside the keyboard hook, so it works **even when input is blocked**. Press once = manual remote mode (hide overlay), press again = exit immediately and restore overlay. Use this if auto-detection ever fails
- Keep overlay, only pass through input (relies on screenshot exclusion for remote to see desktop): `-RemoteHideOverlay:$false`
- Disable this feature: `-RemoteDetect:$false`

> ⚠️ Two trade-offs: ① While overlay is hidden, the physical screen shows your real desktop (people nearby can see). This is the cost of "remote must see the screen". If you don't want this, use `-RemoteHideOverlay:$false`. ② AweSun normally has 1-2 persistent TCP connections to its server when idle, so "having connections" can't be the detection criterion.

To debug detection: run `privacy-screen.ps1 -ScanRemote` during a remote session, or check `privacy-screen.log` for the reason logged each time the state changes (includes window class/title). If still stuck, run `diagnose.cmd` to capture real signals.

---

## 静默运行 Silent Launch

On Windows 11, the default terminal host is **Windows Terminal**, which ignores `-WindowStyle Hidden` and similar parameters — so launching via .vbs/.cmd still pops up a terminal window. The solution is to use a GUI-subsystem launcher (which doesn't create a console itself):

| Launcher | Description |
|---|---|
| `silent-launch.exe` (**recommended**) | GUI-subsystem program, launches main script with `CreateNoWindow` — zero windows pop up (Windows Terminal never gets invoked) |
| `silent-launch.vbs` | Fallback; may still flash on Windows Terminal default setups |
| `silent-launch.cmd` | Fallback; same as above, plus a brief flash |
| `run.cmd` | With console window (for debugging / first use, shows startup info and errors) |

`silent-launch.exe` supports passing through arguments, e.g. `silent-launch.exe -Mode black -Text "Training"` or `silent-launch.exe -Settings`（直接打开控制面板）. Arguments containing spaces are quoted correctly.
Launcher source is in `build-launcher.ps1`; run it to recompile.

With the console hidden, there's no window to close: exit via tray icon (type password to unlock first) or Task Manager; diagnostic info is in `privacy-screen.log`.

---

## 防烧屏 Anti-Burn-In

On by default (`-AntiBurn`). Long-running static images can cause burn-in on OLED/IPS displays. The program does three things:

- **Pixel drift**: text (or lock screen wallpaper) moves slowly within ±5 pixels every 20 seconds, barely perceptible
- **Brightness variation**: overlay background slowly cycles between several nearly-identical dark shades, preventing a perfectly constant full-screen image
- **Low brightness**: default background is nearly pure black (`#090C10`), OLED pixels barely emit light

To further reduce burn-in risk:

- Use `-Mode black`: pure black means OLED pixels are basically off — best choice for long absences
- Add `-DimBrightness`: also lower physical brightness to minimum
- Avoid long sessions with `-Mode lockstyle` (static wallpaper + large clock is the worst combination for image retention)

---

## 自定义文字 Custom Text (txt file)

Simplest way: edit **`overlay-text.txt`** in the same directory (one line per text line), save, and it takes effect next time the overlay shows — no command line changes needed.

- Priority: command line `-Text` > `overlay-text.txt` > built-in "System maintenance" animation
- Delete `overlay-text.txt` to restore the built-in animated maintenance screen
- UTF-8 and ANSI/GBK encodings are auto-detected
- `|` also works as a line separator within the file

```txt
System maintenance · Do not touch
Background task running, please do not touch keyboard or mouse
```

---

## 密码静默解锁 Silent Password Unlock

Default password: **1234**.

Three ways to change the password (choose one):

1. **Tray menu / 控制面板** (recommended): Right-click tray → 密码与热键 → 修改密码…（或控制面板 → 密码与热键 → 修改密码…）→ enter new password in the dialog. Effective immediately, auto-saved to `password.txt`.
2. **Edit file**: Create/edit **`password.txt`** in the same directory, write the password (digits and letters only), effective on next launch.
3. **Command line**: `-Password newpassword` parameter (for single-launch use).

Priority: `password.txt` > `-Password` parameter > default `1234`.

> **开始遮罩前会先要你输入一遍密码**（托盘『开始遮罩…』/ 热键 / 双击托盘都走这一步），确认你还记得它；随后弹出解锁方式说明（输密码在哪都能解锁、热键是什么），点确认才真正盖遮罩。这样不会出现"盖上之后才发现密码忘了"的死局。

> 密码只保留**数字和英文字母（统一小写）**：遮罩期间键盘被钩子吞掉且没有输入法，符号和大写字母根本打不出来，保留它们等于永久锁死。托盘改密码时含非法字符会直接拒绝并提示；`password.txt` / `-Password` 里的非法字符会被剔除并在控制台告警。

Clear password: Right-click tray → 密码与热键 → 关闭密码 (deletes `password.txt` and auto-disables mouse block), or `-Password ''`.

> **Num Lock is not blocked**: the Num Lock toggle works normally during overlay and won't be consumed.

While the overlay is shown, just type your password on the keyboard to unlock — **completely silent, no prompts**:

- No password box pops up, no asterisks shown, no feedback on wrong input
- Characters you type (including the password itself) are consumed and won't reach your project behind the overlay; random keystrokes from roommates won't affect your work
- AI injected keyboard input passes through, debugging works normally
- With password set: hotkey no longer hides the overlay, and tray 『停止遮罩…』asks for the password first (prevents bypass); starting the overlay always asks you to type the password once
- Mouse/touchpad blocking is on by default (see previous section), so "typing password" is the only human unlock method during overlay

---

## 开机自启 Auto-Start (optional)

注册登录自启（管理员执行一次）。**启动后本来就默认不遮罩**，所以命令里不再需要 `-StartHidden`（保留也不影响，只会记一条日志）：

```bat
schtasks /create /tn PrivacyScreen /tr "powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\path\to\privacy-screen.ps1" /sc onlogon /rl limited
```

开机后在托盘 → 『开始遮罩…』→ 确认密码 → 看解锁提示 → 开始。删除：`schtasks /delete /tn PrivacyScreen /f`

---

## 防误锁屏 Anti-Accidental Lock (optional)

If you're worried about someone pressing **Win+L** to lock the screen (which would interrupt your AI), disable the lock function (admin PowerShell, takes effect after restart; set back to 0 to revert):

```powershell
New-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\System' -Name DisableLockWorkstation -Value 1 -PropertyType DWord -Force
```

---

## 注意事项 Notes & Limitations

1. **System requirement**: Windows 10 2004 (build 19041) or later.
2. **Not a security lock**: Anyone with physical access can end the process via Task Manager (overlay disappears) or power off the machine. This is "privacy screen" not "anti-theft" — it prevents passersby from seeing screen content.
3. **Doesn't prevent physical camera/phone photos**: Screenshot exclusion only works for software capture; a phone photo of the screen still shows the overlay (which still hides the content).
4. **Some capture methods may not respect the exclusion**: Verify with `selfcheck.ps1`. If a particular capture path includes the overlay, AI screenshots will see "system maintenance" (harmless but full-screen) — suggest switching AI to mss/PIL-style capture, or use `-ScreenOff`.
5. **Brightness not restored after crash**: If you used `-DimBrightness` and the process was force-killed, run the script again and exit normally to restore brightness.
6. **Mixed-DPI multi-monitor**: Script handles DPI awareness, but mixed-scaling setups may have a few pixels of offset; single-monitor or same-scaling setups have no issue.
7. **DXGI exclusivity**: Only one program can use Desktop Duplication per monitor at a time; if your AI tool is capturing with DXGI, the DXGI part of selfcheck will report unavailable (close AI first).
8. Keep the console window open/minimized; closing it = exiting the program (overlay disappears). With silent launcher there's no console, exit via tray or Task Manager.
9. **Mouse and touchpad being completely unresponsive during overlay is normal**, not a crash: type your password to unlock; if truly stuck use `Ctrl+Alt+Del` to end the process; if touchpad is stuck disabled, run `restore-touchpad.cmd`. **Num Lock is an exception** — it always works normally.
10. Whether blocking actually works — check `privacy-screen.log` entries from each overlay show.
11. **After editing the script/upgrading you must restart**: the old instance holds the single-instance mutex, new processes will just say "already running". Use `silent-launch.exe -Replace` to let the new version take over, or exit the old instance from tray first.

---

## 文件清单 Project Structure

```
隐私屏/
├── privacy-screen.ps1      # 主程序 Main program
├── silent-launch.exe       # 推荐启动器（无窗口）Recommended launcher (windowless)
├── silent-launch.vbs       # 备用启动器 Fallback launcher
├── silent-launch.cmd       # 备用启动器 Fallback launcher
├── run.cmd                 # 带窗口启动 Console launcher (for debugging)
├── open-settings.cmd       # 打开图形化控制面板 Open the graphical control panel
├── build-launcher.ps1      # 编译 silent-launch.exe 的脚本 Build script for silent-launch.exe
├── restore-touchpad.cmd    # 触控板卡在禁用时手动恢复 Manual touchpad restore
├── setup-touchpad.cmd      # 配置触控板设备级屏蔽 Configure touchpad device-level blocking
├── selfcheck.ps1           # GDI+DXGI 截图豁免自检 Screenshot exclusion self-test
├── test-suite.ps1          # 全局回归测试（88 项）Global regression suite
├── diagnose.ps1            # 输入与远程诊断 Input & remote diagnostic
├── diagnose.cmd            # 诊断启动器 Diagnostic launcher
├── overlay-text.txt        # (可选) 自定义遮罩文字 Custom overlay text
├── touchpad-device.txt     # (自动生成) 触控板设备 ID Touchpad device ID
├── password.txt            # (自动生成) 密码 Password
├── settings.conf           # (自动生成) 开关持久化 Settings persistence
├── privacy-screen.log      # (自动生成) 运行日志 Runtime log
├── .gitignore              # Git 忽略规则 Git ignore rules
└── README.md               # 本说明 This file
```

> Files marked "(auto-generated)" or "(optional)" are excluded from git via `.gitignore`.

---

## 原理 How It Works

The overlay window sets `WDA_EXCLUDEFROMCAPTURE` via `SetWindowDisplayAffinity` — it's visible on the physical display, but Windows strips it from software captures, so AI screenshots see the real desktop underneath.

---

## 许可与免责 License & Disclaimer

### 非商用声明 Non-Commercial Use Only

本软件**仅供个人学习、研究和非商业用途**。禁止将本软件或其衍生作品用于任何商业目的，包括但不限于：
- 出售、出租、授权本软件
- 将本软件集成到商业产品或服务中
- 利用本软件提供付费服务

This software is **for personal learning, research, and non-commercial use only**. Commercial use of this software or any derivative works is strictly prohibited, including but not limited to:
- Selling, renting, or licensing the software
- Integrating the software into commercial products or services
- Using the software to provide paid services

### 免责条款 Disclaimer

本软件按"现状"提供，**不提供任何明示或暗示的保证**，包括但不限于适销性、特定用途适用性和非侵权性的保证。

使用本软件产生的**一切风险和后果由使用者自行承担**。作者不对任何直接、间接、偶然、特殊、惩罚性或后果性的损害承担责任，包括但不限于：
- 数据丢失或损坏
- 系统故障或死机
- 因误操作导致的工作中断
- 触控板/亮度等硬件状态异常
- 任何形式的经济损失

在任何情况下，作者均不对因使用或无法使用本软件而产生的任何索赔、损害或其他责任承担责任。

This software is provided **"AS IS"** without warranty of any kind, express or implied, including but not limited to the warranties of merchantability, fitness for a particular purpose, and noninfringement.

**Use at your own risk.** The author shall not be liable for any direct, indirect, incidental, special, punitive, or consequential damages arising from the use of this software, including but not limited to:
- Data loss or corruption
- System crashes or freezes
- Work interruption due to misuse
- Hardware state abnormalities (touchpad, brightness, etc.)
- Any form of economic loss

In no event shall the author be liable for any claim, damages, or other liability arising from the use or inability to use the software.

---

## License

MIT

### 附加条款 Additional Terms

在 MIT License 的基础上，附加以下条款：
1. **非商用**：不得用于商业用途（见上文"非商用声明"）
2. **后果自负**：使用本软件的一切风险由使用者承担（见上文"免责条款"）
3. **保留声明**：再分发时必须保留本许可与免责声明的完整内容

Additional terms on top of MIT License:
1. **Non-commercial**: No commercial use (see "Non-Commercial Use Only" above)
2. **Use at your own risk**: All risks are borne by the user (see "Disclaimer" above)
3. **Attribution**: Redistributions must retain this full license and disclaimer text
