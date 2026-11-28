# 阶段证据

## Stage 1

- 覆盖：独立 `sessionID`、同服务器多会话、关闭与级联删除、标签编号、新建菜单、历史/Quick Commands/常用命令补全。
- 测试：`TerminalSessionManagerTests` 5 个用例；`CommandCompletionServiceTests` 4 个用例，均已加入 Tests target。
- 静态检查：200 个本地化 key 的新增项双语完整；pbxproj 新文件四处引用与对象 ID 唯一性通过；8 个变更 Swift 文件分隔符扫描通过；`git diff --check` 通过。
- 保留：TerminalSessionManager 环境注入、SwiftData import、原有复用会话入口、锁屏/TOFU/终端引擎未改。
- 未覆盖：Windows 无 Xcode/Swift，未执行编译、XCTest 或设备 UI 验证。证据等级 B（静态目标证据）。
