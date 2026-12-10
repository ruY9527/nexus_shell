import SwiftUI

/// 待填参数的片段载荷（值类型，避免把 SwiftData 模型直接当作路由值）。
struct SnippetRequest: Identifiable, Equatable {
    let id: UUID
    let name: String
    let template: String
}

/// 片段参数填写面板：把 `{{name}}` / `{{name:default}}` 替换成用户输入后再插入或执行。
///
/// 独立二级页面（Sheet / NavigationStack destination），不直接触碰 SSHService，
/// 只通过 `onInsert` / `onRun` 回调交还渲染好的命令文本。
@MainActor
struct SnippetParameterSheet: View {
    let snippetName: String
    let template: String
    let onInsert: (String) -> Void
    let onRun: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var values: [String: String] = [:]

    private var palette: NexusTheme.Palette { NexusTheme.palette(colorScheme) }

    private var parameters: [SnippetTemplateParser.Parameter] {
        SnippetTemplateParser.parameters(in: template)
    }
    private var rendered: String {
        SnippetTemplateParser.render(template, values: values)
    }
    private var missing: [SnippetTemplateParser.Parameter] {
        SnippetTemplateParser.missingParameters(in: template, values: values)
    }
    private var canSubmit: Bool { missing.isEmpty && !rendered.isEmpty }

    var body: some View {
        Form {
            Section {
                ForEach(parameters) { parameter in
                    parameterField(parameter)
                }
            } header: {
                Text("Parameters")
            } footer: {
                Text("Values are inserted verbatim. Leave a field blank to keep its default.")
            }

            Section {
                Text(rendered.isEmpty ? String(localized: "(empty)", comment: "Empty snippet preview") : rendered)
                    .font(NexusTheme.mono(12))
                    .foregroundStyle(canSubmit ? palette.primaryText : palette.muted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } header: {
                Text("Preview")
            } footer: {
                if !missing.isEmpty {
                    Text("Fill in: \(missing.map(\.name).joined(separator: ", "))")
                        .foregroundStyle(palette.error)
                }
            }
        }
        .navigationTitle(snippetName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItemGroup(placement: .confirmationAction) {
                Button {
                    onInsert(rendered)
                } label: {
                    Label("Insert", systemImage: "text.append")
                }
                .disabled(!canSubmit)

                Button {
                    onRun(rendered)
                } label: {
                    Label("Run", systemImage: "play.fill")
                }
                .disabled(!canSubmit)
            }
        }
    }

    private func parameterField(_ parameter: SnippetTemplateParser.Parameter) -> some View {
        HStack(spacing: 12) {
            Text(parameter.name)
                .font(.callout)
                .foregroundStyle(palette.primaryText)
            if !parameter.isOptional {
                Text("required")
                    .font(.caption2)
                    .foregroundStyle(palette.error)
            }
            Spacer()
            TextField(parameter.defaultValue ?? "", text: binding(for: parameter))
                .multilineTextAlignment(.trailing)
                .font(NexusTheme.mono(13))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .frame(maxWidth: 180)
        }
        .accessibilityElement(children: .combine)
    }

    /// 输入框直接绑定到字典：未输入时展示默认值，输入后覆盖（默认值本身不被改写）。
    private func binding(for parameter: SnippetTemplateParser.Parameter) -> Binding<String> {
        Binding(
            get: { values[parameter.name] ?? parameter.defaultValue ?? "" },
            set: { values[parameter.name] = $0 }
        )
    }
}
