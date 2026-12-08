import SwiftUI

/// 终端内直达当前服务器 SFTP 浏览器的独立 Sheet。
/// SFTP 使用独立通道，关闭本 Sheet 不会影响当前 SSH 会话。
@MainActor
struct TerminalSFTPSheet: View {
    let server: Server

    var body: some View {
        FileBrowserView(server: server)
    }
}
