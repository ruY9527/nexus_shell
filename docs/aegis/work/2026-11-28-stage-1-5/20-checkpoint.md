# 当前检查点

- Active：Stage 1 提交；随后进入 Stage 2。
- Completed：Stage 1 独立 sessionID、同服务器多会话、标签编号、新建菜单、命令补全与 9 个测试用例。
- Next：提交 Stage 1，再调研 NMSFTP 现有 API 与服务器凭据链路。
- Evidence：`90-evidence.md` 的 Stage 1 静态检查；未执行 Xcode/XCTest。
- Drift：无。若需要修改锁屏根视图、NMSSH 引擎或 TerminalBuffer，先回到父规格核查。
- Resume：先读本文件与 `10-intent.md`，再读当前 Stage 涉及源码和 `git status --short`。
