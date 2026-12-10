import Foundation

// MARK: - 连接活性监测（绝不写 stdin）

extension SSHService {

    /// 协议层探活说明：Citadel 0.12.1 / NIOSSH 未暴露 `keepalive@openssh.com`
    /// 全局请求，也没有 transport keepalive 配置项。这里退化为「命令通道探活」：
    /// 周期性在独立 exec 通道执行空命令 `:`，**绝不向交互式 PTY 的 stdin 写入任何字节**。
    func startLivenessProbe() {
        stopLivenessProbe()
        guard config.keepAliveInterval > 0 else { return }
        let interval = config.keepAliveInterval
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.connectionLock.lock()
                let current = self.client
                self.connectionLock.unlock()
                guard let current else { return }
                do {
                    _ = try await current.executeCommand(":")
                } catch {
                    AppLogger.ssh.error("Liveness probe failed: \(error.localizedDescription, privacy: .public)")
                    self.handleUnexpectedDisconnect()
                    return
                }
            }
        }
    }

    func stopLivenessProbe() {
        keepAliveTask?.cancel()
        keepAliveTask = nil
    }
}
