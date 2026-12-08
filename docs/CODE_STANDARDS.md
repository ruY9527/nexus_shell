# Nexus Shell 代码规范（Swift 5.9 / iOS 17+）

> 本规范适用于 `nexus_shell` 仓库内所有 Swift 源码、单元测试与工程配置。所有新增代码与重构必须严格遵守以下条款。

---

## 1. 架构与目录职责

| 目录 | 职责 | 禁止事项 |
| --- | --- | --- |
| `App/` | 应用入口、SwiftData 容器初始化、全局默认配置 | 不写业务逻辑与复杂视图 |
| `Models/` | SwiftData `@Model` 实体、纯值类型与领域状态 | 不导入 `SwiftUI`（纯颜色/渲染模型除外），不访问 Keychain/网络 |
| `Services/` | SSH/SFTP 传输、Keychain、生物识别、备份、历史、补全等无 UI 服务 | 不直接依赖 SwiftUI View；状态回调切回主线程 |
| `ViewModels/` | `@MainActor @Observable` 页面状态与用例编排 | 不直接构造 UIKit/SwiftUI 视图组件 |
| `Views/` | 声明式 SwiftUI 页面与可复用子视图 | 不直接执行网络/SSH/Keychain 底层调用 |
| `Theme/` | `NexusTheme`、`TerminalTheme` 颜色/字体/间距 Token | 禁止在业务 View 中散落硬编码配色或不存在的色板属性 |
| `Utilities/` | 通用工具（日志、ANSI 解析、安全临时文件、`AppDefaults` 常量等） | 不反向依赖具体 ViewModel 或 View |
| `Tests/` | 单元测试（与生产代码同构命名 `*Tests.swift`） | 禁止在测试中污染全局 `UserDefaults` 而不清理 |

### 文件规模与拆分原则
- **单文件上限**：建议 ≤ 350 行；超过 400 行必须按独立子视图（Sheet/Row/Card）或职责模块拆分。
- **一文件一主类型**：独立的 Sheet / 二级页面（如 `KnownHostsView`、`QuickCommandEditorSheet`、`GroupEditorSheet`）应独立成文件，避免在主页面文件末尾堆叠多个大视图。

---

## 2. Swift 5.9 并发与主线程规范

1. **ViewModel 隔离**：所有 `@Observable` ViewModel 必须标注 `@MainActor`。
2. **SwiftUI View 隔离**：任何直接持有、初始化或通过辅助方法访问 `@MainActor` ViewModel/Service 的 `View` 结构体，必须显式标注 `@MainActor`（避免 Swift 5.9 中非隔离 helper 方法或 `init` 编译报错）。
3. **跨线程回调**：
   - `@Observable` 状态写入与 UI 回调（`onHostKeyDecision`、`onUnexpectedDisconnect`、`outputHandler`）必须在主线程执行。
   - Escaping 闭包（如 `Task`、`.lazy.compactMap`、`DispatchQueue`）访问实例属性时必须显式写 `self.`，并按需使用 `[weak self]` 防止循环引用。
4. **泛型并发约束**：封装 `withThrowingTaskGroup` 等并发工具函数时，泛型返回类型必须显式约束 `T: Sendable`，操作闭包标注 `@Sendable`。
5. **禁止使用 `try!` / `as!` / `fatalError`（预览/不可达分支除外）**；禁止在生产代码中留下 `print()`，统一使用 `AppLogger`（OSLog）。

---

## 3. SwiftUI & iOS 17+ 现代 API 规范

1. **禁用已废弃的旧版修饰符**：
   - ❌ `.autocapitalization(.none)` → ✅ `.textInputAutocapitalization(.never)`
   - ❌ `.disableAutocorrection(true)` → ✅ `.autocorrectionDisabled(true)`
   - ❌ `.cornerRadius(r)` → ✅ `.clipShape(RoundedRectangle(cornerRadius: r))`
   - ❌ `.alert(item:)` + `Alert(...)` → ✅ `.alert(_:isPresented:presenting:actions:message:)`
2. **导航栏与手势交互规范**：
   - 禁止用 `ToolbarItem(placement: .secondaryAction)` 包裹纯图标按钮（在 iOS 上会隐式折叠成不可控的 `...` 菜单）；需要更多菜单时显式使用 `ToolbarItemGroup(placement: .topBarTrailing)` + `Menu` + `Label(title, systemImage:)`。
   - 在 `List` 行内同时存在「整行点击」与「行内 `Menu`/`Button`」时，禁止把 `.onTapGesture` 挂在包含 `Menu` 的最外层容器上；应将主内容区与右侧 `Menu` 拆分为同级兄弟视图，避免手势冲突。
3. **主题色板规范**：
   - 统一通过 `NexusTheme.palette(colorScheme)` 读取语义颜色（`surfaceCanvas`、`card`、`elevated`、`brand`、`brandAccent`、`primaryText`、`secondaryText`、`muted`、`error`、`connected`），禁止编造不存在的色板属性。
4. **SwiftData `#Predicate` 规范**：
   - 在 `#Predicate` 宏内禁止直接读取外部 `@Model` 对象的属性路径（如 `$0.host == server.host`），必须先提取为局部常量（`let host = server.host`）再传入 `#Predicate`。

---

## 4. 安全与凭据处理规范（红线）

1. **私钥临时文件必须集中管理（严禁复制粘贴）**：
   - 凡需将 Keychain 中的私钥写入临时文件传给 SSH/SFTP，必须统一使用 `TemporaryPrivateKeyFile`（先创建空文件 → 设置 `0600` 权限 → `Data.write(to:options:[])` 写入 → 使用后覆写清零并删除），禁止在各 ViewModel 中重复手写临时文件逻辑。
2. **TOFU 主机密钥校验**：
   - 正式 SSH 与 SFTP 连接严禁跳过主机密钥校验（仅「测试连接」在显式 `trustAllHostKeys == true` 时允许）。
   - 首次连接与指纹变更均必须阻断握手并弹窗交由用户确认。
3. **日志与备份脱敏**：
   - `AppLogger` 严禁打印密码、私钥内容或 passphrase。
   - 导出备份 JSON 严禁包含密码、私钥、passphrase 或 `KnownHost` 指纹。
4. **终端保活安全**：
   - 严禁向交互式 PTY 的 stdin 写入任何保活探测字节，防止破坏 `vim`/`nano`/`top` 等全屏程序。

---

## 5. 配置常量与本地化规范

1. **`UserDefaults` 强类型键**：
   - 所有 `UserDefaults` key 必须集中定义在 `AppDefaults.Keys`（禁止在业务代码中散落魔法字符串）。
2. **本地化**：
   - 所有面向用户的可见文案必须支持本地化（`String(localized:)` 或 SwiftUI `LocalizedStringKey`），并在 `Resources/Localizable.xcstrings` 中同步维护 `en` 与 `zh-Hans`。

---

## 6. 工程文件与验证规范

1. **双源同步**：`project.yml` 与 `nexus_shell.xcodeproj/project.pbxproj` 必须始终同步。每当新增、重命名或删除 `.swift` 文件时，必须同时检查 `PBXFileReference`、`PBXBuildFile`、`PBXGroup` 与对应 Target 的 `PBXSourcesBuildPhase`。
2. **依赖治理**：底层 SSH/SFTP 依赖通过 SwiftPM 远程拉取 `orlandos-nl/Citadel`，禁止引入本机绝对路径或 `/tmp` 路径依赖。
3. **提交前必检**：
   - `xcodebuild -project nexus_shell.xcodeproj -scheme nexus_shell -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 16' build`
   - `xcodebuild -project nexus_shell.xcodeproj -scheme nexus_shell -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 16' test`
   - 若新增工具类、状态机或安全逻辑，必须补充对应的单元测试。
