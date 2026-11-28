# Nexus Shell

iOS 17+ SSH 客户端，使用 Swift 5.9、SwiftUI、SwiftData 与 Observation。提供持久化终端会话、TOFU 主机密钥校验、SFTP 文件管理、批量命令、版本化备份和可复用 SSH 密钥库。

## 功能

- **服务器管理**：分组、标签、搜索、编辑与删除；删除时关闭该服务器的全部终端会话，并清理服务器凭据和命令历史。
- **终端**：基于 `TerminalBuffer` 的 ANSI 渲染、主题与字体设置、快捷命令、命令历史、特殊键和硬件键盘输入。
- **多会话与补全**：同一服务器可打开多个独立会话；按历史、Quick Commands 和常用命令给出前缀补全，点击建议只回填、不自动发送。
- **SSH 安全**：NMSSH 专用串行队列、显式连接状态、自动/手动重连、TOFU 新主机与指纹变更确认。
- **SFTP**：独立 NMSSH/NMSFTP 会话，目录导航、上传、下载、新建目录和主机密钥确认。
- **批量命令**：选择多台服务器并发执行，固定工作池最多 5 个任务，逐台展示输出、错误和耗时。
- **备份与恢复**：带 `schemaVersion` 的 JSON；按 UUID 合并服务器、Quick Commands 和设置。默认不导出密码、私钥、passphrase 或 KnownHost 指纹。
- **SSH Key Vault**：私钥和 passphrase 仅存入 Keychain；服务器保存 `sshKeyId` 引用，旧数据继续回退到 `server.id`；被引用的 Vault 密钥禁止删除。
- **iPhone / iPad**：iPhone 使用 TabView，regular width 使用 NavigationSplitView；保留锁屏、后台敏感内容遮罩和语言切换。
- **本地隐私与安全**：生物识别/设备密码解锁、自动锁定、Keychain 凭据、临时私钥 `0600` 权限及使用后覆写删除、关键错误 OSLog 与 UI 反馈。

## 唯一构建来源

**`project.yml` 是工程定义，`nexus_shell.xcodeproj` 是可直接打开的已生成工程。两者同步维护。** 旧版根目录 `Package.swift` 与 `Podfile` 已移除，不再支持 SPM 根包或 CocoaPods 作为另一套应用构建入口。

### 环境要求

- macOS 14+，Xcode 15+（Swift 5.9）
- iOS 17+ 模拟器或真机；当前只声明 `arm64` 真机架构
- NMSSH 作为本地 Swift Package，固定放在 `Vendor/NMSSH`

```bash
mkdir -p Vendor
git clone https://github.com/NMSSH/NMSSH.git Vendor/NMSSH
open nexus_shell.xcodeproj
```

`Vendor/NMSSH/` 被 `.gitignore` 排除，避免把依赖源码重复提交。`project.yml` 与 `.xcodeproj` 中的本地包路径均为 `Vendor/NMSSH`。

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

当前 `Tests/` 共 **12 个测试文件、72 个测试方法**（按源码静态计数）：

| 文件 | 覆盖范围 |
| --- | --- |
| `ANSIParserTests.swift` | CSI、SGR、OSC、控制序列与 UTF-8 文本解析 |
| `ANSIStyleTests.swift` | 样式合并、颜色与属性语义 |
| `ColorAndThemeTests.swift` | 颜色转换、主题调色板与终端主题 |
| `TerminalBufferTests.swift` | 光标、滚动、Span 合并、行 ID、reverse/dim、scrollback 裁剪 |
| `TerminalSessionManagerTests.swift` | 独立 sessionID、同服务器多开、切换、关闭及删除全部关联会话 |
| `CommandCompletionServiceTests.swift` | 历史/Quick Commands/common 命令优先级、大小写、去重与数量上限 |
| `RemoteFileItemTests.swift` | SFTP 路径规范化、`~` 与 `..`、根路径拼接、目录排序 |
| `BackupServiceTests.swift` | 版本化往返、秘密字段排除、不支持版本拒绝 |
| `BatchCommandServiceTests.swift` | 空批次、结果顺序、固定工作池峰值不超过 5 |
| `SSHKeyVaultTests.swift` | 旧凭据 ID 回退、Vault 绑定、引用保护、Codable 向后兼容与备份引用 |
| `ServerEditViewModelTests.swift` | 服务器校验、编辑与连接配置 |
| `ServerListViewModelTests.swift` | 搜索、分组及服务器列表状态 |

单元测试不能替代真实 SSH/SFTP 服务器、Keychain、文件选择器、锁屏/后台切换和 iPad 分栏的设备验证。发布前还应在 macOS/Xcode 上执行编译、全部 XCTest，以及新增/变更主机指纹、私钥上传下载、批量失败恢复、备份导入和 Vault 删除保护的端到端检查。

## 本地化

`Resources/Localizable.xcstrings` 维护英文与简体中文。新增用户可见文案必须同时提供 `en` 与 `zh-Hans`；动态系统错误可作为已本地化前缀后的详情拼接，不把密钥、密码或敏感凭据写入日志或备份。
