# Nexus Shell Repository Instructions (AGENTS.md)

在修改本仓库任何代码之前，**必须先阅读并严格遵守 [docs/CODE_STANDARDS.md](docs/CODE_STANDARDS.md)**。

## 核心强制规则摘要
1. **双源同步**：本仓库同时维护 `project.yml` 和 `nexus_shell.xcodeproj/project.pbxproj`。新增、删除或移动任意 Swift 文件时，必须同步更新 `project.pbxproj`（`PBXFileReference`、`PBXBuildFile`、`PBXGroup`、`PBXSourcesBuildPhase`），不能只改 `project.yml`。
2. **Swift 5.9 / iOS 17 兼容**：
   - 访问 `@MainActor` ViewModel/Service 的 SwiftUI View 必须标注 `@MainActor`。
   - SwiftData `#Predicate` 中不得直接捕获 `@Model` 属性路径，必须先提取局部常量。
   - 禁用已废弃 API（`.autocapitalization`、`.disableAutocorrection`、`.cornerRadius`、`.alert(item:)` + `Alert`、`ToolbarItem(placement: .secondaryAction)` 纯图标按钮）。
   - `Data.write(to:options:)` 不存在 `atomically:` 参数；`Collection.first(where:)` 不可漏写 `where:`。
3. **DRY 与集中管理**：
   - `UserDefaults` key 统一使用 `AppDefaults.Keys`，禁止散落字符串字面量。
   - 临时私钥落盘（`0600` + 使用后覆写清零删除）统一使用共享辅助类，禁止在 ViewModel 中复制粘贴。
   - TOFU 主机密钥确认弹窗复用统一 `ViewModifier`。
4. **安全红线**：
   - 正式 SSH/SFTP 连接不得跳过 TOFU 主机密钥校验。
   - 日志与导出备份不得包含密码、私钥或 passphrase。
   - 禁止向 PTY stdin 写入保活探测字节。
5. **变更验收**：
   - 修改完成后，确保 `xcodebuild build` 与 `xcodebuild test` 通过（若在非 macOS 环境，必须做全量静态类型与 `project.pbxproj` 引用核对并明确说明）。
   - 新增用户可见文案需同步更新 `Resources/Localizable.xcstrings`（`en` / `zh-Hans`）。
