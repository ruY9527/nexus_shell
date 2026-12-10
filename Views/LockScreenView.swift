import SwiftUI

@MainActor
struct LockScreenView: View {
    @Binding var isUnlocked: Bool
    @State private var showError: Bool = false
    @State private var errorMessage: String = ""

    private let bioType = BiometricService.shared.biometricType

    var body: some View {
        ZStack {
            // 暗色极光渐变背景
            LinearGradient(
                colors: [
                    Color(hex: "#0A0E17"),
                    Color(hex: "#131A27"),
                    Color(hex: "#1A1B3A")
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            // 径向光晕
            RadialGradient(
                colors: [Color(hex: "#6366F1").opacity(0.35), Color.clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 380
            )
            .ignoresSafeArea()

            // 毛玻璃卡片
            VStack(spacing: 26) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(
                            colors: [Color(hex: "#38BDF8"), Color(hex: "#6366F1")],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                        .frame(width: 84, height: 84)
                        .shadow(color: Color(hex: "#6366F1").opacity(0.5), radius: 20)

                    Image(systemName: bioType.iconName)
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 6) {
                    Text("Nexus Shell")
                        .font(.largeTitle.bold())
                        .foregroundStyle(.white)
                    Text("Authenticate to continue")
                        .font(.subheadline)
                        .foregroundStyle(Color(hex: "#93A1B5"))
                }

                Button {
                    Task { @MainActor in await unlock(usePasscode: false) }
                } label: {
                    Label(
                        String(localized: "Unlock with \(bioType.displayName)"),
                        systemImage: bioType.iconName
                    )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient(
                            colors: [Color(hex: "#38BDF8"), Color(hex: "#6366F1")],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal, 32)

                Button {
                    Task { @MainActor in await unlock(usePasscode: true) }
                } label: {
                    Label(String(localized: "Use Password"), systemImage: "key.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color(hex: "#93A1B5"))
                }
            }
            .padding(32)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .overlay {
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.4), radius: 30, y: 10)
            .padding(.horizontal, 24)
        }
        .alert("Authentication Error", isPresented: $showError) {
            Button("OK") { showError = false }
        } message: {
            Text(errorMessage)
        }
    }

    /// 认证失败 / 取消一律保持锁定，绝不静默放行。
    @MainActor
    private func unlock(usePasscode: Bool) async {
        do {
            let reason = String(localized: "Unlock Nexus Shell")
            let success = usePasscode
                ? try await BiometricService.shared.authenticateWithDevicePasscode(reason: reason)
                : try await BiometricService.shared.authenticate(reason: reason)
            if success {
                isUnlocked = true
            } else {
                errorMessage = String(localized: "Authentication failed")
                showError = true
                AppLogger.auth.warning("Unlock verification returned false; staying locked")
            }
        } catch {
            errorMessage = error.localizedDescription
            showError = true
            AppLogger.auth.error("Unlock failed: \(error.localizedDescription)")
        }
    }
}
