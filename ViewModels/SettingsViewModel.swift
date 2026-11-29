import Foundation
import SwiftData

@MainActor
@Observable
final class SettingsViewModel {
    var biometricEnabled: Bool = false
    var biometricType: BiometricService.BiometricType = .none
    var autoLockTimeout: TimeInterval = 300
    var defaultPort: String = "22"
    var sshConnectionTimeout: TimeInterval = 10
    var sshCommandTimeout: TimeInterval = 30
    var terminalFontSize: Double = 14
    var terminalFontName: String = "Menlo"
    var colorScheme: ColorSchemeOption = .system
    var hapticFeedback: Bool = true
    var quickCommands: [QuickCommand] = []
    var language: LanguageOption = .system
    /// 持久化失败时展示给用户的错误信息（OSLog 之外必须有 UI 反馈）
    var errorMessage: String?

    var isDefaultPortValid: Bool {
        guard let port = Int(defaultPort) else { return false }
        return (1...65535).contains(port)
    }

    private var modelContext: ModelContext

    enum LanguageOption: String, CaseIterable {
        case system = "System"
        case en = "en"
        case zhHans = "zh-Hans"

        var displayName: String {
            switch self {
            case .system: return String(localized: "System", comment: "Language option")
            case .en: return "English"
            case .zhHans: return "简体中文"
            }
        }

        var localeIdentifier: String? {
            switch self {
            case .system: return nil
            case .en: return "en"
            case .zhHans: return "zh-Hans"
            }
        }
    }

    enum ColorSchemeOption: String, CaseIterable {
        case system = "System"
        case light = "Light"
        case dark = "Dark"

        var displayName: String {
            switch self {
            case .system: return String(localized: "System", comment: "Color scheme option")
            case .light: return String(localized: "Light", comment: "Color scheme option")
            case .dark: return String(localized: "Dark", comment: "Color scheme option")
            }
        }
    }

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
        self.biometricType = BiometricService.shared.biometricType
        loadSettings()
    }

    func loadSettings() {
        let defaults = UserDefaults.standard
        // 启动默认值由 AppDefaults.register() 统一注册，这里不再重复注册
        biometricEnabled = defaults.bool(forKey: "biometric_enabled")
        autoLockTimeout = defaults.double(forKey: "auto_lock_timeout")
        defaultPort = defaults.string(forKey: "default_port") ?? "22"
        sshConnectionTimeout = defaults.double(forKey: "ssh_connection_timeout")
        sshCommandTimeout = defaults.double(forKey: "ssh_command_timeout")
        terminalFontSize = defaults.double(forKey: "terminal_font_size")
        terminalFontName = defaults.string(forKey: "terminal_font_name") ?? "Menlo"
        colorScheme = ColorSchemeOption(rawValue: defaults.string(forKey: "color_scheme") ?? "System") ?? .system
        hapticFeedback = defaults.bool(forKey: "haptic_feedback")
        language = LanguageOption(rawValue: defaults.string(forKey: "app_language") ?? "System") ?? .system

        let descriptor = FetchDescriptor<QuickCommand>(sortBy: [SortDescriptor(\.sortOrder)])
        do {
            quickCommands = try modelContext.fetch(descriptor)
        } catch {
            AppLogger.database.error("Failed to fetch quick commands: \(error.localizedDescription)")
            quickCommands = []
            errorMessage = String(localized: "Failed to load quick commands")
        }

        // 用标记防止用户删光默认命令后再次冷启动被重新种入
        if quickCommands.isEmpty && !defaults.bool(forKey: "has_seeded_default_quick_commands") {
            let seeds = QuickCommand.defaultCommands
            for (index, command) in seeds.enumerated() {
                command.sortOrder = index
                modelContext.insert(command)
            }
            do {
                try modelContext.save()
                quickCommands = seeds
                defaults.set(true, forKey: "has_seeded_default_quick_commands")
            } catch {
                AppLogger.database.error("Failed to seed default quick commands: \(error.localizedDescription)")
                errorMessage = String(localized: "Failed to save quick commands")
            }
        }
    }

    func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(biometricEnabled, forKey: "biometric_enabled")
        defaults.set(autoLockTimeout, forKey: "auto_lock_timeout")
        if isDefaultPortValid {
            defaults.set(defaultPort, forKey: "default_port")
        }
        defaults.set(sshConnectionTimeout, forKey: "ssh_connection_timeout")
        defaults.set(sshCommandTimeout, forKey: "ssh_command_timeout")
        defaults.set(terminalFontSize, forKey: "terminal_font_size")
        defaults.set(terminalFontName, forKey: "terminal_font_name")
        defaults.set(colorScheme.rawValue, forKey: "color_scheme")
        defaults.set(hapticFeedback, forKey: "haptic_feedback")
        defaults.set(language.rawValue, forKey: "app_language")
    }

    /// 开启和关闭生物识别锁都必须先验证身份；验证失败保持原状态，Toggle 自动回弹。
    func setBiometricEnabled(_ enabled: Bool) async {
        let reason = enabled
            ? String(localized: "Enable biometric lock for Nexus Shell", comment: "Biometric toggle reason")
            : String(localized: "Disable biometric lock for Nexus Shell", comment: "Biometric toggle reason")
        do {
            let success = try await BiometricService.shared.authenticateWithDevicePasscode(reason: reason)
            if success {
                biometricEnabled = enabled
                saveSettings()
            } else {
                AppLogger.auth.warning("Biometric toggle verification returned false; keeping \(enabled ? "on" : "off") request unapplied")
            }
        } catch {
            AppLogger.auth.error("Biometric toggle verification failed: \(error.localizedDescription)")
            // 取消 / 失败：不改变 biometricEnabled，Toggle 绑定读回旧值即回弹
        }
    }

    /// 重置设置属于安全敏感操作（会关闭生物识别锁），必须先通过生物识别 / 系统密码验证。
    /// 验证失败保持所有设置不变。
    @discardableResult
    func resetToDefaultsWithAuthentication() async -> Bool {
        let reason = String(localized: "Authenticate to reset Nexus Shell settings", comment: "Reset settings auth reason")
        do {
            let success = try await BiometricService.shared.authenticateWithDevicePasscode(reason: reason)
            if success {
                resetToDefaults()
            } else {
                AppLogger.auth.warning("Reset verification returned false; reset cancelled")
            }
            return success
        } catch {
            AppLogger.auth.error("Reset verification failed: \(error.localizedDescription)")
            return false
        }
    }

    func addQuickCommand(_ command: QuickCommand) {
        modelContext.insert(command)
        quickCommands.append(command)
        do {
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to add quick command: \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to save quick command")
        }
    }

    func deleteQuickCommand(_ command: QuickCommand) {
        modelContext.delete(command)
        quickCommands.removeAll { $0.id == command.id }
        do {
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to delete quick command: \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to delete quick command")
        }
    }

    /// 就地更新已有快捷命令，保留 id 与 sortOrder。
    func updateQuickCommand(_ command: QuickCommand, name: String, command text: String, icon: String, category: String) {
        command.name = name
        command.command = text
        command.icon = icon
        command.category = category
        do {
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to update quick command: \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to save quick command")
        }
    }

    func resetToDefaults() {
        let defaults = UserDefaults.standard
        let keys = ["biometric_enabled", "auto_lock_timeout", "default_port",
                    "ssh_connection_timeout", "ssh_command_timeout",
                    "terminal_font_size", "terminal_font_name",
                    "color_scheme", "haptic_feedback", "app_language"]
        keys.forEach { defaults.removeObject(forKey: $0) }
        loadSettings()
    }

    func clearAllHistory() {
        do {
            try modelContext.delete(model: CommandHistory.self)
            try modelContext.save()
        } catch {
            AppLogger.database.error("Failed to clear command history: \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to clear history")
        }
    }
}
