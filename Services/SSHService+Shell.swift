import Foundation
import Citadel
import NIOCore
import NIOSSH

// MARK: - 交互式 PTY 会话

extension SSHService {

    func startShell(outputHandler: @escaping (String) -> Void) async throws {
        connectionLock.lock()
        let client = self.client
        let size = self.lastSize
        connectionLock.unlock()

        guard let client = client else {
            throw SSHError.notConnected
        }

        let gate = PTYReadyGate()
        let term = "xterm-256color"
        let width = size?.width ?? 80
        let height = size?.height ?? 24

        let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: term,
            terminalCharacterWidth: width,
            terminalRowHeight: height,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])
        )

        let task = Task { [weak self] in
            do {
                // withPTY 的 perform 闭包返回后通道即关闭，所有输出处理都在闭包内完成。
                try await client.withPTY(ptyRequest) { inbound, outbound in
                    // 先放行就绪门闩：即使 self 已释放，startShell 的 wait() 也不会挂死。
                    // signalReady 与写入 ttyWriter 之间没有挂起点，wait() 恢复执行前
                    // ttyWriter 必定已就位。
                    gate.signalReady()
                    guard let self else { return }
                    self.connectionLock.lock()
                    self.ttyWriter = outbound
                    let currentSize = self.lastSize
                    self.connectionLock.unlock()

                    if let currentSize {
                        try? await outbound.changeSize(
                            cols: currentSize.width,
                            rows: currentSize.height,
                            pixelWidth: 0,
                            pixelHeight: 0
                        )
                    }

                    for try await output in inbound {
                        switch output {
                        case .stdout(let buffer):
                            let text = String(buffer: buffer)
                            DispatchQueue.main.async { outputHandler(text) }
                        case .stderr(let buffer):
                            let text = String(buffer: buffer)
                            DispatchQueue.main.async { outputHandler("[ERROR] \(text)") }
                        }
                    }
                }
                self?.handlePTYEnded()
            } catch {
                gate.signalFailure(SSHError.commandFailed(error.localizedDescription))
                self?.handlePTYEnded()
            }
        }

        connectionLock.lock()
        ptyTask = task
        connectionLock.unlock()

        try await gate.wait()
    }

    func handlePTYEnded() {
        connectionLock.lock()
        ptyTask = nil
        ttyWriter = nil
        let intentional = isIntentionalDisconnect
        connectionLock.unlock()

        if !intentional {
            handleUnexpectedDisconnect()
        }
    }
}
