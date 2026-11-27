import Foundation
import LocalAuthentication

/// 生物识别与设备密码认证服务。所有 UI 状态更新都在 @MainActor 上执行。
@MainActor
final class BiometricService {
    static let shared = BiometricService()

    private init() {}

    enum BiometricType {
        case none
        case faceID
        case touchID

        var displayName: String {
            switch self {
            case .none: return "Passcode"
            case .faceID: return "Face ID"
            case .touchID: return "Touch ID"
            }
        }

        var iconName: String {
            switch self {
            case .faceID: return "faceid"
            case .touchID: return "touchid"
            case .none: return "lock.fill"
            }
        }
    }

    enum BiometricError: LocalizedError {
        case notAvailable
        case authenticationFailed(String)
        case userCancel
        case userFallback

        var errorDescription: String? {
            switch self {
            case .notAvailable: return "Biometric authentication is not available"
            case .authenticationFailed(let reason): return reason
            case .userCancel: return "Authentication was cancelled"
            case .userFallback: return "User requested fallback"
            }
        }
    }

    /// 当前设备支持的生物识别类型。
    var biometricType: BiometricType {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            return .none
        }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        @unknown default: return .none
        }
    }

    /// 是否可以使用生物识别（仅生物识别，不含设备密码）。
    var isBiometricAvailable: Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    /// 是否可以使用设备密码（锁屏密码）认证。
    var isPasscodeAvailable: Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    /// 仅生物识别认证，用于解锁界面。用户取消 / 回退都会被明确抛错，绝不静默放行。
    func authenticate(reason: String) async throws -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            AppLogger.auth.error("Biometric policy unavailable: \(error?.localizedDescription ?? "unknown")")
            throw BiometricError.notAvailable
        }
        return try await evaluate(context: context, policy: .deviceOwnerAuthenticationWithBiometrics, reason: reason)
    }

    /// 设备密码（或生物识别）认证，用于锁屏「使用密码」和开关生物识别时的二次验证。
    func authenticateWithDevicePasscode(reason: String) async throws -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            AppLogger.auth.error("Device passcode policy unavailable: \(error?.localizedDescription ?? "unknown")")
            throw BiometricError.notAvailable
        }
        return try await evaluate(context: context, policy: .deviceOwnerAuthentication, reason: reason)
    }

    private func evaluate(context: LAContext, policy: LAPolicy, reason: String) async throws -> Bool {
        do {
            return try await context.evaluatePolicy(policy, localizedReason: reason)
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel:
                throw BiometricError.userCancel
            case .userFallback:
                throw BiometricError.userFallback
            default:
                AppLogger.auth.error("Authentication failed: \(error.localizedDescription)")
                throw BiometricError.authenticationFailed(error.localizedDescription)
            }
        } catch {
            AppLogger.auth.error("Authentication failed: \(error.localizedDescription)")
            throw BiometricError.authenticationFailed(error.localizedDescription)
        }
    }
}
