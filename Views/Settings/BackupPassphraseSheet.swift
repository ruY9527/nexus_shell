import SwiftUI

/// 加密备份口令面板（导出 / 导入两模式，独立文件）。
///
/// 安全约束：口令只存在于本视图的 `@State`，提交后立即清空；
/// 不写 Keychain、不进日志、不进任何导出产物。
@MainActor
struct BackupPassphraseSheet: View {
    /// 面板模式：导出需要两次输入 + 强度校验，导入只收单次口令。
    enum Mode: String, Identifiable {
        case export
        case importBackup

        var id: String { rawValue }

        var isExport: Bool { self == .export }

        var title: String {
            switch self {
            case .export:
                return String(localized: "Encrypt Backup", comment: "Encrypted export sheet title")
            case .importBackup:
                return String(localized: "Decrypt Backup", comment: "Encrypted import sheet title")
            }
        }

        var actionTitle: String {
            switch self {
            case .export:
                return String(localized: "Encrypt", comment: "Encrypted export confirm action")
            case .importBackup:
                return String(localized: "Decrypt", comment: "Encrypted import confirm action")
            }
        }
    }

    let mode: Mode
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var passphrase = ""
    @State private var confirmation = ""
    @State private var isRevealed = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case passphrase
        case confirmation
    }

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    secretField(text: $passphrase, prompt: "Passphrase", field: .passphrase)
                    if mode.isExport {
                        secretField(text: $confirmation, prompt: "Confirm Passphrase", field: .confirmation)
                    }
                } header: {
                    Text("Passphrase")
                } footer: {
                    if mode.isExport {
                        Text("This passphrase protects your passwords, private keys and passphrases. It cannot be recovered — store it somewhere safe.")
                    } else {
                        Text("A wrong passphrase or a tampered file is rejected without changing any existing data.")
                    }
                }

                if mode.isExport {
                    Section {
                        requirementRow(isMet: isLongEnough,
                                        text: String(localized: "At least 12 characters", comment: "Passphrase length requirement"))
                        requirementRow(isMet: isConfirmed,
                                        text: String(localized: "Both entries match", comment: "Passphrase confirmation requirement"))
                    } header: {
                        Text("Requirements")
                    } footer: {
                        strengthHint
                    }
                }

                Section {
                    Toggle(isOn: $isRevealed) {
                        Label(String(localized: "Show Passphrase", comment: "Reveal passphrase toggle"), systemImage: isRevealed ? "eye.slash" : "eye")
                    }
                } footer: {
                    Text("The passphrase is never stored. Losing it makes the encrypted backup unrecoverable.")
                }
            }
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        clearSecrets()
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode.actionTitle) {
                        let value = trimmedPassphrase
                        clearSecrets()
                        onSubmit(value)
                    }
                    .disabled(!canSubmit)
                }
            }
            .onAppear { focusedField = .passphrase }
        }
    }

    // MARK: - 输入控件

    @ViewBuilder
    private func secretField(text: Binding<String>, prompt: LocalizedStringKey, field: Field) -> some View {
        Group {
            if isRevealed {
                TextField(prompt, text: text)
            } else {
                SecureField(prompt, text: text)
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled(true)
        .focused($focusedField, equals: field)
        .submitLabel(field == .passphrase && mode.isExport ? .next : .done)
        .onSubmit {
            if field == .passphrase && mode.isExport {
                focusedField = .confirmation
            }
        }
    }

    @ViewBuilder
    private func requirementRow(isMet: Bool, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isMet ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isMet ? palette.connected : palette.secondaryText)
            Text(text)
                .foregroundStyle(isMet ? palette.primaryText : palette.secondaryText)
        }
    }

    /// 强度提示：长度达标后按字符类别数量给出 Strong / Fair。
    private var strengthHint: some View {
        Group {
            if !isLongEnough {
                Text("Too short")
                    .foregroundStyle(palette.error)
            } else if characterClassCount >= 3 {
                Text("Strong passphrase")
                    .foregroundStyle(palette.connected)
            } else {
                Text("Fair — mix upper case, lower case, digits and symbols")
                    .foregroundStyle(palette.connecting)
            }
        }
    }

    // MARK: - 校验

    private var trimmedPassphrase: String {
        passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isLongEnough: Bool {
        trimmedPassphrase.count >= EncryptedBackupService.minimumPassphraseLength
    }

    private var isConfirmed: Bool {
        !trimmedPassphrase.isEmpty
            && trimmedPassphrase == confirmation.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var characterClassCount: Int {
        var count = 0
        if trimmedPassphrase.contains(where: { $0.isLowercase }) { count += 1 }
        if trimmedPassphrase.contains(where: { $0.isUppercase }) { count += 1 }
        if trimmedPassphrase.contains(where: { $0.isNumber }) { count += 1 }
        if trimmedPassphrase.contains(where: { !$0.isLetter && !$0.isNumber }) { count += 1 }
        return count
    }

    private var canSubmit: Bool {
        mode.isExport ? (isLongEnough && isConfirmed) : !trimmedPassphrase.isEmpty
    }

    /// 提交/取消后立刻擦除内存中的口令副本。
    private func clearSecrets() {
        passphrase = ""
        confirmation = ""
        isRevealed = false
        focusedField = nil
    }
}
