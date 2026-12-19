# Nexus Shell

iOS 17+ SSH 客户端，使用 Swift 5.9、SwiftUI、SwiftData 与 Observation。提供持久化终端会话、TOFU 主机密钥校验、SFTP 文件管理、批量命令、版本化备份和可复用 SSH 密钥库。

## 功能

- **服务器管理**：分组、标签、搜索、编辑与删除；删除时关闭该服务器的全部终端会话，并清理服务器凭据和命令历史。
- **终端**：基于 `TerminalBuffer` 的 ANSI 渲染、主题与字体设置、快捷命令、命令历史、特殊键和硬件键盘输入。
- **多会话与补全**：同一服务器可打开多个独立会话；按历史、Quick Commands 和常用命令给出前缀补全，点击建议只回填、不自动发送。
- **SSH 安全**：Citadel (swift-nio-ssh) 专用队列、显式连接状态、自动/手动重连、TOFU 新主机与指纹变更确认。
- **SFTP**：独立 Citadel SSHClient/SFTPClient 会话，目录导航、64KB 分块流式上传/下载（含进度与取消）、新建目录、重命名、删除、POSIX 权限、1MB 文本编辑和主机密钥确认。
- **实时资源监控（Live Monitor）**：独立只读 SSH 连接按 `1s` / `2s` / `5s` 采样 CPU、内存/Swap、网络 RX/TX、磁盘 I/O 与分区及 Top 进程，Swift Charts 趋势图（60 点窗口）与受控信号操作（`SIGTERM`/`SIGHUP`/`SIGKILL`，硬拦截 `PID <= 1`）。
- **服务与容器管理（Services & Containers）**：独立只读 + 受控 `start`/`stop`/`restart` 管理 Docker 容器与 `systemd` 服务，支持日志查看与严格防注入标识符校验。
- **日志尾随查看器（Log Tailer）**：独立 SSH 轮询文件（`tail -n`）与 `journald`（`journalctl -u`），支持常用路径预设、关键词过滤、错误/警告着色、暂停/恢复与 `.log` 导出。
- **SSH Config 导入导出**：解析 `~/.ssh/config`（`Host`/`HostName`/`User`/`Port`/`ProxyJump`），绝不读取或导出私钥路径与凭据，预览勾选后批量导入。
- **健康检查**：自定义巡检规则、并发探测、TOFU 未决处理与结果详情。
- **高级 SSH**：跳板机链、本地/远程端口转发、保活与网络感知。
- **批量命令与参数化片段**：支持 `{{参数}}` 模板与参数面板、批量预设、最多 5 并发工作池、结果筛选搜索与脱敏 Markdown 报告。
- **备份与恢复**：默认导出脱敏 JSON（`schemaVersion` v2，兼容 v1）；同时支持主密码加密归档 `.nexusbackup`（PBKDF2-HMAC-SHA256 后台派生 + AES-256-GCM 认证加密）。
- **SSH Key Vault**：CryptoKit 生成 Ed25519 密钥、OpenSSH 公钥导出与一键安全部署；私钥和 passphrase 仅存入 Keychain；被引用的 Vault 密钥禁止删除。
- **iPhone / iPad**：iPhone 使用 TabView，iPad regular width 支持双终端 / 终端+SFTP 分屏工作区与全套硬件键盘快捷键（含速查表）。
- **生态与工程门禁**：本地通知、`nexusshell://connect/<uuid>` Deep Link（遵守锁屏闭环）、Widget 只读摘要通道（`WidgetSharedStore`）与 GitHub Actions iOS CI 工作流。
- **本地隐私与安全**：生物识别/设备密码解锁、自动锁定、Keychain 凭据、临时私钥 `0600` 权限及使用后覆写删除、关键错误 OSLog 与 UI 反馈。

## 唯一构建来源

**`project.yml` 是工程定义，`nexus_shell.xcodeproj` 是可直接打开的已生成工程。两者同步维护。** 旧版根目录 `Package.swift` 与 `Podfile` 已移除，不再支持 SPM 根包或 CocoaPods 作为另一套应用构建入口。

### 环境要求

- macOS 14+，Xcode 15+（Swift 5.9）
- iOS 17+ 模拟器或真机；当前只声明 `arm64` 真机架构
- 依赖通过 Swift Package Manager 自动拉取 `Citadel` (swift-nio-ssh)，打开 `nexus_shell.xcodeproj` 即可构建

```bash
open nexus_shell.xcodeproj
```

修改 Target、源码目录或依赖后，可用 XcodeGen 重新生成工程：

```bash
xcodegen generate
```

新增/删除 Swift 文件时，本仓库仍要求同时核对 `project.yml` 的目录覆盖与 `project.pbxproj` 的文件、BuildFile、Group、Sources 引用；不要只依赖重新生成来掩盖引用缺失。

### 命令行验证

```bash
xcodebuild \
  -project nexus_shell.xcodeproj \
  -scheme nexus_shell \
  -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  build

xcodebuild \
  -project nexus_shell.xcodeproj \
  -scheme nexus_shell \
  -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  test
```

模拟器名称可按本机 `xcrun simctl list devices available` 调整。真机首次运行还需配置 Development Team 与签名。

## 目录结构

```text
App/                         应用入口与 SwiftData ModelContainer
Models/                      Server、SSHKey、KnownHost、QuickCommand、TerminalBuffer 等
Services/                    SSH、SFTP、Keychain、批量命令、备份、补全与会话管理
ViewModels/                  MainActor UI 状态与凭据/持久化协调
Views/
  Servers/                   服务器、编辑、SFTP 文件浏览、批量命令
  Terminal/                  终端、工具栏、多会话工作区
  Settings/                  设置、备份恢复、SSH Key Vault
  ContentView.swift          锁屏、后台遮罩、iPhone/iPad 根导航
Theme/                       NexusTheme 与 TerminalTheme
Utilities/                   ANSI 解析、扩展、日志、通用文件导出
Resources/                   Info.plist、Assets、Localizable.xcstrings
Tests/                       XCTest 单元测试
docs/aegis/work/              长任务意图、检查点与证据记录
project.yml                  唯一 XcodeGen 工程定义
nexus_shell.xcodeproj/        已生成并提交的 Xcode 工程
```

## 测试覆盖

当前 `Tests/` 共 **26 个测试文件、215 个测试方法**（按源码静态计数），覆盖：

- **终端与渲染**：`ANSIParserTests`、`ANSIStyleTests`、`ColorAndThemeTests`、`TerminalBufferTests`、`TerminalSessionManagerTests`、`CommandCompletionServiceTests`、`SnippetTemplateParserTests`
- **SSH / SFTP / 安全**：`SSHTransportSupportTests`、`SSHJumpHostTests`、`SSHKeyGeneratorTests`、`SSHKeyVaultTests`、`SSHConfigServiceTests`、`PortForwardRuleTests`、`RemoteFileItemTests`、`TemporaryPrivateKeyFileTests`
- **运维与监控**：`ServerMonitorParserTests`、`ServiceControlParserTests`、`LogTailerParserTests`、`HealthCheckServiceTests`、`BatchCommandServiceTests`
- **备份与生态**：`BackupServiceTests`、`EncryptedBackupServiceTests`、`DeepLinkRouterTests`、`WidgetSummaryTests`
- **视图模型**：`ServerEditViewModelTests`、`ServerListViewModelTests`

单元测试不能替代真实 SSH/SFTP 服务器、Keychain、文件选择器、锁屏/后台切换和 iPad 分栏的设备验证。发布前还应在 macOS/Xcode 上执行编译、全部 XCTest，以及新增/变更主机指纹、私钥上传下载、批量失败恢复、备份导入和 Vault 删除保护的端到端检查。

## 本地化

`Resources/Localizable.xcstrings` 维护英文与简体中文。新增用户可见文案必须同时提供 `en` 与 `zh-Hans`；动态系统错误可作为已本地化前缀后的详情拼接，不把密钥、密码或敏感凭据写入日志或备份。
