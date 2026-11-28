# Stage 1–5 功能扩展

- 目标：依次完成多会话与命令补全、SFTP、备份与批量命令、密钥库与 iPad 分屏、工程治理。
- 基线：`main@8071621d3063d8118151fe724b919b1544281e40`，工作树干净，唯一 worktree。
- 边界：每阶段单独中文 commit；保留现有 NMSSH、TerminalBuffer、NexusTheme、TOFU、锁屏遮罩与数据删除逻辑。
- 并发：可观察状态只在 MainActor 修改；NMSSH/NMSFTP 只在各自专用串行队列访问。
- 验证：Windows 无 Xcode/Swift，执行源码契约、工程引用、JSON/YAML 和 diff 静态检查；macOS 编译与 UI 行为列为待验证。
- TDD Route：off；每阶段补回归测试，但不声明已执行 XCTest。
