# 当前检查点

- Active：Stage 5 最终审查、静态 gate 与独立提交。
- Completed：Stage 1 `4d8741593e7435ba99ab07f13d78829030a8ad22`；Stage 2 `a1b1b45d2c56b355798869ad2b5b6afd1e2e9333`；Stage 3 `79bc588fe4b17f39ebde32ed94062d5e8e55dea1`；Stage 4 `25a914985b9310a25f3ee2cc31ceb5f27343c24f`。
- Stage 5：移除旧 Package.swift/Podfile，统一 Vendor/NMSSH，规范 pbxproj ID，补齐 Server Codable/TerminalBuffer MainActor，修复独立审查发现的 Keychain 初始化、异步断连、临时私钥冲突、TOFU 保存失败继续连接和非法尺寸问题；README 与证据已同步。
- Next：最终静态 gate、diff 审查和 Stage 5 独立提交，再汇总五阶段哈希与 macOS 待验证项。
- Evidence：`90-evidence.md`。当前静态审计为 54 个 Swift、12 个测试文件、72 个测试方法、152 个 pbxproj 对象、287 个双语 key；Windows 无 Xcode/Swift/XcodeGen。
- Drift：以当前磁盘与 git diff 为准；不得根据旧摘要恢复已变更接口。NMSSH 与 TerminalBuffer 未替换，锁屏/后台遮罩/TOFU/级联删除/语言切换保留。
- Resume：先读本文件、`10-intent.md`、`90-evidence.md`，再读 `git status --short` 和当前 Stage 5 变更源码。
