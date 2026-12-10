import SwiftUI
import UIKit
import UserNotifications

/// 本地通知设置：总开关 + 两类事件独立开关 + 系统权限状态提示。
///
/// 所有 UserDefaults 键收口在 `AppDefaults.Keys`，通知正文由 `NotificationService`
/// 统一约束为「仅计数与耗时」，绝不包含凭据、命令输出或服务器名。
@MainActor
struct NotificationSettingsSection: View {
    @AppStorage(AppDefaults.Keys.notificationsEnabled) private var masterEnabled = true
    @AppStorage(AppDefaults.Keys.notifyBatchCompletion) private var batchEnabled = true
    @AppStorage(AppDefaults.Keys.notifyHealthAlerts) private var healthEnabled = true
    @State private var authorizationStatus: UNAuthorizationStatus = .notDetermined

    var body: some View {
        Section {
            Toggle(isOn: $masterEnabled) {
                Label(String(localized: "Local Notifications", comment: "Notification master toggle"), systemImage: "bell")
            }
            Toggle(isOn: $batchEnabled) {
                Label(String(localized: "Batch Command Results", comment: "Batch notification toggle"), systemImage: "checkmark.double")
            }
            .disabled(!masterEnabled)
            Toggle(isOn: $healthEnabled) {
                Label(String(localized: "Health Check Alerts", comment: "Health notification toggle"), systemImage: "heartbeat")
            }
            .disabled(!masterEnabled)

            if authorizationStatus == .denied {
                Button {
                    openSystemSettings()
                } label: {
                    Label(String(localized: "Open Notification Settings", comment: "Open iOS notification settings"), systemImage: "gearshape")
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Notifications contain only counts and duration — never credentials, command output or server names.")
        }
        .task {
            if masterEnabled, authorizationStatus == .notDetermined {
                _ = await NotificationService.shared.requestAuthorizationIfNeeded()
            } else {
                await NotificationService.shared.refreshAuthorizationStatus()
            }
            authorizationStatus = NotificationService.shared.authorizationStatus
        }
        .onChange(of: masterEnabled) { _, enabled in
            guard enabled else { return }
            Task { @MainActor in
                _ = await NotificationService.shared.requestAuthorizationIfNeeded()
                authorizationStatus = NotificationService.shared.authorizationStatus
            }
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
