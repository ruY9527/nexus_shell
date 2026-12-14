import SwiftUI
import SwiftData

@main
struct NexusShellApp: App {
    @AppStorage(AppDefaults.Keys.colorScheme) private var colorScheme: String = "System"
    @AppStorage(AppDefaults.Keys.appLanguage) private var appLanguage: String = "System"

    init() {
        // 冷启动第一时间注册默认值，锁屏超时等设置项才不会被误判为 0 / Never
        AppDefaults.register()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                // 不重建根视图：切换语言不再把用户踢回锁屏、不再断开 SSH 会话
                .preferredColorScheme(resolvedColorScheme)
                .environment(\.locale, resolvedLocale)
        }
        .modelContainer(for: [
            Server.self,
            ServerGroup.self,
            CommandHistory.self,
            QuickCommand.self,
            KnownHost.self,
            SSHKey.self,
            HealthCheckRule.self,
            PortForwardRule.self
        ])
    }

    private var resolvedColorScheme: ColorScheme? {
        switch colorScheme {
        case "Light": return .light
        case "Dark": return .dark
        default: return nil
        }
    }

    private var resolvedLocale: Locale {
        switch appLanguage {
        case "en": return Locale(identifier: "en")
        case "zh-Hans": return Locale(identifier: "zh-Hans")
        default: return Locale.current
        }
    }
}

/// 所有 UserDefaults 键与启动默认值，必须在 App 启动第一时间统一注册。
enum AppDefaults {
    /// 全项目 UserDefaults 键名集中收口，禁止在业务代码中散落字符串字面量。
    enum Keys {
        static let biometricEnabled = "biometric_enabled"
        static let autoLockTimeout = "auto_lock_timeout"
        static let defaultPort = "default_port"
        static let sshConnectionTimeout = "ssh_connection_timeout"
        static let sshCommandTimeout = "ssh_command_timeout"
        static let terminalFontSize = "terminal_font_size"
        static let terminalFontName = "terminal_font_name"
        static let terminalTheme = "terminal_theme"
        static let colorScheme = "color_scheme"
        static let hapticFeedback = "haptic_feedback"
        static let appLanguage = "app_language"
        static let hasSeededDefaultGroups = "has_seeded_default_groups"
        static let hasSeededDefaultQuickCommands = "has_seeded_default_quick_commands"
        /// 本地通知总开关（关闭后单个开关一律不生效）
        static let notificationsEnabled = "notifications_enabled"
        /// 批量命令完成通知
        static let notifyBatchCompletion = "notify_batch_completion"
        /// 健康巡检异常通知
        static let notifyHealthAlerts = "notify_health_alerts"
        /// 实时资源监控采样周期（秒），取值见 MonitorRefreshInterval
        static let monitorRefreshInterval = "monitor_refresh_interval"
    }

    static func register() {
        UserDefaults.standard.register(defaults: [
            Keys.hapticFeedback: true,
            Keys.autoLockTimeout: 300.0,
            Keys.sshConnectionTimeout: 10.0,
            Keys.sshCommandTimeout: 30.0,
            Keys.terminalFontSize: 14.0,
            Keys.defaultPort: "22",
            Keys.terminalFontName: "Menlo",
            Keys.notificationsEnabled: true,
            Keys.notifyBatchCompletion: true,
            Keys.notifyHealthAlerts: true,
            Keys.monitorRefreshInterval: 2.0
        ])
    }
}
