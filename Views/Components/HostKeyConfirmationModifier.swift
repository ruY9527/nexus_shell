import SwiftUI

/// TOFU 主机密钥确认弹窗的统一实现，使用 iOS 15+ 现代 `.alert(_:isPresented:presenting:)` API。
/// TerminalView 与 FileBrowserView 共用，取代两处重复且已废弃的 item 绑定式 Alert。
@MainActor
struct HostKeyConfirmationModifier: ViewModifier {
    let decision: HostKeyDecision?
    let onTrust: (HostKeyDecision) -> Void
    let onReject: () -> Void
    let onDismiss: () -> Void

    private var isPresented: Binding<Bool> {
        Binding(
            get: { decision != nil },
            set: { _ in onDismiss() }
        )
    }

    private var item: HostKeyConfirmation? {
        decision.map { HostKeyConfirmation(decision: $0) }
    }

    func body(content: Content) -> some View {
        content.alert(
            Text(title),
            isPresented: isPresented,
            presenting: item
        ) { item in
            if item.isChanged {
                Button(role: .destructive) {
                    onTrust(item.decision)
                } label: {
                    Text(String(localized: "Trust New Key", comment: "Trust changed key"))
                }
            } else {
                Button {
                    onTrust(item.decision)
                } label: {
                    Text(String(localized: "Trust", comment: "Trust host key"))
                }
            }
            Button(role: .cancel) {
                onReject()
            } label: {
                Text(String(localized: "Cancel", comment: "Cancel button"))
            }
        } message: { item in
            Text(item.message)
        }
    }

    private var title: String {
        switch decision {
        case .changed:
            return String(localized: "Host Key Changed", comment: "Host key changed title")
        default:
            return String(localized: "New Host Key", comment: "Host key alert title")
        }
    }
}

extension View {
    /// 展示 TOFU 主机密钥确认弹窗，确认/拒绝/关闭分别走对应回调。
    @MainActor
    func hostKeyConfirmation(
        decision: HostKeyDecision?,
        onTrust: @escaping (HostKeyDecision) -> Void,
        onReject: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) -> some View {
        modifier(HostKeyConfirmationModifier(
            decision: decision,
            onTrust: onTrust,
            onReject: onReject,
            onDismiss: onDismiss
        ))
    }
}

/// `.alert(... presenting:)` 所需的 Identifiable 包装，保留与原 `HostKeyAlert` 一致的 id 规则。
private struct HostKeyConfirmation: Identifiable {
    let decision: HostKeyDecision

    var id: String {
        switch decision {
        case .newHost(let host, let port, let fingerprint):
            return "new-\(host)-\(port)-\(fingerprint)"
        case .changed(let host, let port, _, let fingerprint):
            return "changed-\(host)-\(port)-\(fingerprint)"
        }
    }

    var isChanged: Bool {
        if case .changed = decision { return true }
        return false
    }

    var message: String {
        switch decision {
        case .newHost(let host, let port, let fingerprint):
            return String(localized: "First time connecting to \(host):\(port).\nFingerprint: \(fingerprint)\nTrust this host?", comment: "Host key first trust message")
        case .changed(let host, let port, let previous, let current):
            return String(localized: "WARNING: The host key for \(host):\(port) changed. This may indicate a man-in-the-middle attack.\nPrevious: \(previous)\nCurrent: \(current)\nDo you trust the new key?", comment: "Host key changed warning")
        }
    }
}
