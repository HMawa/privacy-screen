# 安全策略 / Security Policy

## 支持的版本 / Supported versions

只有默认分支 `main` 上的最新提交接收安全修复。历史版本与本仓库的 fork 不单独维护。

Only the latest revision on `main` receives security fixes.

## 报告漏洞 / Reporting a vulnerability

请**不要**在公开 issue、讨论或 PR 中披露尚未修复的漏洞，也不要附带可被直接利用的细节。

请使用 GitHub 的私密漏洞报告：仓库页 → **Security** → **Advisories** → **Report a vulnerability**，或直接打开：

<https://github.com/HMawa/privacy-screen/security/advisories/new>

报告中请尽量说明：

- 受影响的提交或版本、Windows 版本与 PowerShell 版本；
- 复现步骤或最小样例；
- 实际影响（例如：截图豁免被绕过、遮罩被意外收起、密码或 `settings.conf` 泄露、权限提升、远程检测被欺骗）。

## 范围 / Scope

包含：本仓库内的 PowerShell 脚本、内嵌 C# 代码、启动/构建脚本与默认配置。
不包含：Windows 内核或图形驱动漏洞、第三方截屏/远程控制软件自身的问题、以及被第三方修改过的副本。

## 响应 / What to expect

这是个人维护的项目，不承诺固定的响应或修复时限；会尽力确认、修复，并在发布说明中致谢（如你愿意署名）。请在修复发布前保持报告私密。

## 安全研究 / Safe harbor

欢迎在**自己的设备**或**已获得明确授权**的环境中研究本项目；测试时请避免访问、修改或泄露他人的数据，不要对公共生产环境或他人设备进行测试。
