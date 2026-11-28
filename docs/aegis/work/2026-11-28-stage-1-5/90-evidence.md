# 阶段证据

## Stage 1 — 同服务器多会话与命令补全

- Commit：`4d8741593e7435ba99ab07f13d78829030a8ad22`。
- 覆盖：独立 `sessionID`、同服务器多会话、关闭与级联删除、标签编号、新建菜单、历史/Quick Commands/常用命令补全。
- 测试：`TerminalSessionManagerTests` 5 个用例；`CommandCompletionServiceTests` 4 个用例。
- 静态检查：新增 pbxproj 引用、对象 ID、双语字符串、分隔符和 `git diff --check` 通过。
- 未覆盖：Windows 无 Xcode/Swift，未执行编译、XCTest 或设备 UI 验证。证据等级 B。

## Stage 2 — SFTP 文件浏览与传输

- Commit：`a1b1b45d2c56b355798869ad2b5b6afd1e2e9333`。
- 覆盖：独立 SFTPService 串行队列、目录导航、上传、下载、新建目录、TOFU、Keychain 与临时私钥清理。
- 测试：`RemoteFileItemTests` 覆盖路径规范化、根目录拼接和目录优先排序。
- 静态检查：4 个新增文件的 pbxproj 引用、219 个本地化 key 双语完整、`git diff --check` 通过。
- 纠错：修复本地化条目误嵌套、动态错误文案插值和 `~` 被本机路径展开的问题。
- 未覆盖：真实 NMSSH/SFTP 服务器与 iOS 文件选择器需 macOS/设备验证。证据等级 B。

## Stage 3 — 版本化备份与批量命令

- Commit：`79bc588fe4b17f39ebde32ed94062d5e8e55dea1`。
- 覆盖：schemaVersion=1 备份、UUID 合并、导入失败 rollback、默认秘密排除；固定 worker 池最多 5 并发且结果保序。
- 测试：`BackupServiceTests` 与 `BatchCommandServiceTests` 覆盖往返、秘密排除、版本拒绝、空批次、顺序和并发峰值。
- 静态检查：9 个新增文件引用、245 个本地化 key、分隔符与 `git diff --check` 通过。
- 纠错：使用 Sendable 连接快照，避免 SwiftData 对象进入并发任务；统一安全本地化插入。
- 未覆盖：真实多服务器认证/TOFU 失败路径需 macOS 与测试服务器验证。证据等级 B。

## Stage 4 — SSH Key Vault 与 iPad 分栏

- Commit：`25a914985b9310a25f3ee2cc31ceb5f27343c24f`。
- 覆盖：SSHKey 元数据、Keychain UUID 凭据、`sshKeyId ?? server.id` 回退、引用删除保护、备份非敏感引用、NavigationSplitView。
- 测试：新增 `SSHKeyVaultTests`；预览容器注册 SSHKey；保留锁屏、后台遮罩、级联删除和语言切换。
- 静态检查：工程引用、269 个本地化 key、Vault 凭据路径和 `git diff --check` 通过。
- 未覆盖：真实 Keychain、Vault 文件导入与 iPad 分栏交互需设备验证。证据等级 B。

## Stage 5 — 构建治理与全量静态复查

- 构建来源：移除过时的根 `Package.swift` 与 `Podfile`；保留并同步 `project.yml` 和已提交 `.xcodeproj`。
- 依赖路径：`/tmp/NMSSH` 及历史相对路径统一为 `Vendor/NMSSH`；README 给出克隆、XcodeGen 和 xcodebuild 步骤。
- pbxproj：自定义 23 位 ID 统一为 24 位大写 hex；152 个对象定义唯一、引用全部闭合；54 个 Swift 文件均有 Sources 条目；补齐 Assets.xcassets 与 Localizable.xcstrings 的 Resources build phase、Resources group 和 zh-Hans knownRegion。
- 模型修复：补齐 `Server.sshKeyId` 的 init/Codable；`TerminalBuffer` 增加 `@MainActor`；新增旧 JSON 回退与 Codable roundtrip 测试。
- 安全/并发修复：KeychainService 使用 `.shared`；异步 SSH 断连强持有到清理完成；测试连接 `defer` 断连；临时私钥文件名追加 UUID；TOFU 持久化失败保持阻断；非法终端尺寸在 UInt 转换前返回；删除批量目标冗余 authMethod。
- 本地化：补齐 Stage 4 漏项、TOFU 保存失败、动态占位符和资源相关文案；最终 287 个 key 均有 en/zh-Hans。
- 文档：README 同步功能、唯一构建来源、目录、12 个测试文件与 72 个测试方法及设备验证范围。
- UI/测试审查修复：备份测试改按 JSON 字段断言秘密排除；TerminalBufferTests 增加 @MainActor；Key Vault 导入页显示 ViewModel 错误；TOFU 确认显式传递 Alert 捕获的 decision，避免 dismiss 清空 pendingHostKey 的竞态。
- 静态 gate：plist/XML、project.yml YAML、xcstrings JSON、guard 出口、Swift 分隔符、用户文案目录、源码/资源引用和 `git diff --check` 通过。
- 限制：本机无 Xcode/Swift；NMSSH 上游“同一线程”说明与项目专用串行队列约束仍需 macOS 对实际 `Vendor/NMSSH` 依赖验证；未声称编译、XCTest 或设备测试已通过。证据等级 B。
