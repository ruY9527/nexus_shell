import SwiftUI
import SwiftData

@main
struct NexusShellApp: App {
    @AppStorage("color_scheme") private var colorScheme: String = "System"
    @AppStorage("app_language") private var appLanguage: String = "System"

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
            SSHKey.self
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

/// 所有 UserDefaults 键的启动默认值，必须在 App 启动第一时间统一注册。
enum AppDefaults {
    static func register() {
        UserDefaults.standard.register(defaults: [
            "haptic_feedback": true,
            "auto_lock_timeout": 300.0,
            "ssh_connection_timeout": 10.0,
            "ssh_command_timeout": 30.0,
            "terminal_font_size": 14.0,
            "default_port": "22",
            "terminal_font_name": "Menlo"
        ])
    }
}
