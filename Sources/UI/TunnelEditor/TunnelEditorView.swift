import SwiftUI
import MyTunnelDomain

/// 隧道编辑器的 SwiftUI Sheet。
///
/// **布局**（对应 [DESIGN §6.3 Detail 面板草图](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L396-L402) 的可编辑版）：
/// - General：Name / Auto-start / Auto-reconnect / Max retries；
/// - Connection：Hostname / Port / User / Auth / Password（仅 `.password` 时显示）；
/// - Local Forward：Listen host / Listen port / Target host / Target port。
///
/// **本 sprint 边界**（[PLAN T2.9](file:///Users/puqingrui/workspace/Projects/MyTunnel/PLAN.md#L114-L114) "仅 Local Forward 字段"）：
/// - 隧道方向锁死 `.local`；Remote / Dynamic 面板留给后续 sprint；
/// - 单条转发（99% 场景足够，多条批量编辑走 T3.x）。
public struct TunnelEditorView: View {
    /// 用 `@StateObject` 而非 `@ObservedObject`：sheet 期间父视图 body 可能因搜索/lastError 变化而多次重求值，
    /// `@ObservedObject` 不持有生命周期，会让每次重建都装填一个新 vm 并把用户已输入的 draft 抹掉。
    /// `@StateObject` 保证 SwiftUI 只在视图首次装配时构造一次，后续重求值复用同一实例。
    @StateObject var viewModel: TunnelEditorViewModel
    /// Cancel / Save 完成后被父视图用来关闭 sheet。
    var onDismiss: () -> Void

    public init(viewModel: @autoclosure @escaping () -> TunnelEditorViewModel, onDismiss: @escaping () -> Void) {
        // `@autoclosure` + `StateObject(wrappedValue:)`：把构造推迟到 SwiftUI 首次装配时执行，
        // 避免 `@ViewBuilder` 中 `let vm = ...()` 每次 body 求值都新建实例的问题。
        self._viewModel = StateObject(wrappedValue: viewModel())
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                generalSection
                connectionSection
                forwardSection
            }
            .formStyle(.grouped)
            .frame(minWidth: 480, minHeight: 520)

            if let err = viewModel.lastError {
                errorBanner(err)
            }

            Divider()
            footer
        }
        .frame(minWidth: 520)
        .task { await viewModel.loadIfNeeded() }
        .fileImporter(
            isPresented: $showingIdentityPicker,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { viewModel.draft.identityFile = url }
            case .failure:
                break
            }
        }
    }

    @State private var showingIdentityPicker: Bool = false

    // MARK: Header

    private var header: some View {
        HStack {
            Text(viewModel.editingID == nil ? "New Tunnel" : "Edit Tunnel")
                .font(.title2.bold())
            Spacer()
        }
        .padding()
    }

    // MARK: Sections

    private var generalSection: some View {
        Section("General") {
            TextField("Name", text: $viewModel.draft.name)
                .textFieldStyle(.roundedBorder)
            Toggle("Auto-start on launch", isOn: $viewModel.draft.autoStart)
            Toggle("Auto-reconnect on failure", isOn: $viewModel.draft.autoReconnect)
            Stepper(
                value: $viewModel.draft.maxRetries,
                in: 0...20
            ) {
                HStack {
                    Text("Max retries")
                    Spacer()
                    Text(viewModel.draft.maxRetries == 0
                         ? "∞"
                         : String(viewModel.draft.maxRetries))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .help("0 = 无限次重试")
        }
    }

    private var connectionSection: some View {
        Section("Connection") {
            TextField("Hostname (e.g. bastion.prod)", text: $viewModel.draft.hostname)
                .textFieldStyle(.roundedBorder)
            portField(
                label: "Port",
                value: $viewModel.draft.hostPort,
                range: 1...65_535
            )
            TextField("User", text: $viewModel.draft.user)
                .textFieldStyle(.roundedBorder)

            Picker("Auth", selection: authBinding) {
                Text("Password").tag(AuthPickerOption.password)
                Text("Public key").tag(AuthPickerOption.publicKey)
            }
            .pickerStyle(.segmented)

            if viewModel.draft.auth == .password {
                SecureField(
                    viewModel.editingID == nil ? "Password" : "Password (留空 = 保持不变)",
                    text: $viewModel.draft.password
                )
                .textFieldStyle(.roundedBorder)
            } else if viewModel.draft.auth.isPublicKey {
                publicKeyFields
            }
        }
    }

    // MARK: - Public-key sub-fields (T3.2)

    private var publicKeyFields: some View {
        Group {
            HStack {
                Text("Private key")
                Spacer()
                Text(viewModel.draft.identityFile?.lastPathComponent ?? "未选择")
                    .foregroundStyle(viewModel.draft.identityFile == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Choose…") { showingIdentityPicker = true }
            }
            Toggle("Passphrase-protected (存 Keychain)", isOn: $viewModel.draft.usePassphrase)
            if viewModel.draft.usePassphrase {
                SecureField(
                    viewModel.editingID == nil ? "Passphrase" : "Passphrase (留空 = 保持不变)",
                    text: $viewModel.draft.passphrase
                )
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    // MARK: - Forwarding (T3.4 dynamic form)

    private var forwardSection: some View {
        Section(forwardSectionTitle) {
            Picker("Direction", selection: $viewModel.draft.kind) {
                Text("Local  (-L)").tag(TunnelKind.local)
                Text("Remote (-R)").tag(TunnelKind.remote)
                Text("Dynamic (SOCKS5)").tag(TunnelKind.dynamic)
            }
            .pickerStyle(.segmented)

            TextField(listenHostPlaceholder, text: $viewModel.draft.listenHost)
                .textFieldStyle(.roundedBorder)
            portField(
                label: listenPortLabel,
                value: $viewModel.draft.listenPort,
                range: listenPortRange
            )

            if viewModel.draft.kind != .dynamic {
                TextField("Target host (远端可达)", text: $viewModel.draft.targetHost)
                    .textFieldStyle(.roundedBorder)
                portField(
                    label: "Target port",
                    value: $viewModel.draft.targetPort,
                    range: 1...65_535
                )
            }
        }
    }

    private var forwardSectionTitle: String {
        switch viewModel.draft.kind {
        case .local: return "Local Forward (-L)"
        case .remote: return "Remote Forward (-R)"
        case .dynamic: return "Dynamic Forward (-D, SOCKS5)"
        }
    }

    private var listenHostPlaceholder: String {
        switch viewModel.draft.kind {
        case .local, .dynamic: return "Listen host (本地)"
        case .remote: return "Listen host (远端 bind，空 = *)"
        }
    }

    private var listenPortLabel: String {
        // dynamic 必填端口；local/remote 允许 0 = 随机 / 由服务端分配。
        (viewModel.draft.kind == .dynamic) ? "Listen port" : "Listen port (0 = random)"
    }

    private var listenPortRange: ClosedRange<Int> {
        (viewModel.draft.kind == .dynamic) ? 1...65_535 : 0...65_535
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) {
                onDismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button {
                Task {
                    await viewModel.save()
                    if viewModel.didSave { onDismiss() }
                }
            } label: {
                if viewModel.isSaving {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Save")
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(viewModel.isSaving)
        }
        .padding()
    }

    // MARK: Helpers

    private func errorBanner(_ err: TunnelEditorError) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(err.localizedDescription)
                .font(.callout)
                .foregroundStyle(.red)
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(.red.opacity(0.08))
    }

    private func portField(
        label: String,
        value: Binding<Int>,
        range: ClosedRange<Int>
    ) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("", value: value, formatter: Self.portFormatter(range: range))
                .textFieldStyle(.roundedBorder)
                .frame(width: 100)
                .multilineTextAlignment(.trailing)
        }
    }

    private static func portFormatter(range: ClosedRange<Int>) -> NumberFormatter {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.allowsFloats = false
        f.minimum = NSNumber(value: range.lowerBound)
        f.maximum = NSNumber(value: range.upperBound)
        return f
    }

    // Auth picker 只在 password / publicKey 之间切换；`publicKey` 关联值默认 false。
    private var authBinding: Binding<AuthPickerOption> {
        Binding(
            get: {
                switch viewModel.draft.auth {
                case .password: return .password
                case .publicKey: return .publicKey
                case .agent, .keyboardInteractive: return .publicKey
                }
            },
            set: { option in
                switch option {
                case .password:
                    viewModel.draft.auth = .password
                case .publicKey:
                    viewModel.draft.auth = .publicKey(passphraseInKeychain: false)
                }
            }
        )
    }
}

// MARK: - AuthPickerOption

private enum AuthPickerOption: Hashable {
    case password
    case publicKey
}
