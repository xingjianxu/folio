import SwiftUI

struct NetworkSettings: View {
    let mounts: NetworkMounts
    @State private var editing: NetworkConnection?
    @State private var removing: NetworkConnection?
    @State private var failure: String?
    private let settings = SettingsStore.shared

    var body: some View {
        Form {
            Section {
                if mounts.unreadable {
                    Text("无法读取网络连接文件。请检查 network-connections.json。").foregroundStyle(.red)
                } else if mounts.connections.isEmpty {
                    Text("添加服务器后，可从侧边栏的网络卷连接。").foregroundStyle(.secondary)
                }
                ForEach(mounts.connections) { spec in
                    connection(spec)
                }
                Button("添加连接…", systemImage: "plus") {
                    editing = NetworkConnection(profile: settings.active.id)
                }
                .accessibilityIdentifier("network-add")
                .disabled(mounts.unreadable || settings.readError != nil)
            } header: {
                Text("我的连接 · \(settings.active.name)")
            } footer: {
                Text("连接后在 Folio 中打开。退出 Folio 会保留网络卷，请在断开网络前卸载。")
            }
            Section("挂载组件") {
                dependency("SMB · macOS", installed: true)
                dependency("macFUSE", installed: mounts.tools.fuse)
                dependency("SFTP · sshfs-mac", installed: mounts.tools.sshfs != nil)
                dependency("FTP · gromgit/fuse/rclone-mac", installed: mounts.tools.rclone != nil)
                Button("重新检测") { mounts.refresh() }
                if #available(macOS 26, *), mounts.tools.fuse {
                    Text("首次挂载 SFTP 或 FTP 时，请在「系统设置 → 通用 → 登录项与扩展 → 文件系统扩展」中启用 macFUSE。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !mounts.tools.fuse || mounts.tools.rclone == nil || mounts.tools.sshfs == nil {
                    Text("请用 Homebrew 安装缺少的组件，并在系统设置中启用 macFUSE 文件系统扩展。")
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { mounts.refresh() }
        .onChange(of: mounts.addRequested, initial: true) {
            guard mounts.addRequested else { return }
            mounts.addRequested = false
            if !mounts.unreadable, settings.readError == nil, editing == nil {
                editing = NetworkConnection(profile: settings.active.id)
            }
        }
        .sheet(item: $editing) { draft in ConnectionEditor(mounts: mounts, draft: draft) }
        .confirmationDialog("删除这个连接及其已存密码？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { spec in
            Button("删除连接", role: .destructive) { remove(spec) }
        } message: { spec in Text("服务器上的文件会保留。") }
        .alert("无法更新连接", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") {}
        } message: { Text(failure ?? "") }
    }

    private func dependency(_ name: String, installed: Bool) -> some View {
        LabeledContent(name) {
            Label(installed ? "已安装" : "未安装", systemImage: installed ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(installed ? Color.secondary : .orange)
        }
    }

    private func remove(_ spec: NetworkConnection, passwordOnly: Bool = false) {
        Task {
            do { try await mounts.remove(spec, passwordOnly: passwordOnly) }
            catch { failure = error.localizedDescription }
        }
    }

    private func connection(_ spec: NetworkConnection) -> some View {
        let id = spec.id
        let busy = mounts.busy(id)
        let volume = mounts.volume(id)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: volume == nil ? "network" : "externaldrive.connected.to.line.below")
                    .foregroundStyle(volume == nil ? Color.secondary : .accentColor)
                VStack(alignment: .leading) {
                    Text(verbatim: spec.name).fontWeight(.medium)
                    Text("\(spec.kind.rawValue) · \(spec.host)\(spec.readOnly ? " · 只读" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1)
                Spacer()
                if busy {
                    ProgressView().controlSize(.small)
                    if !mounts.disconnecting.contains(id) {
                        Button("取消") { mounts.cancel(id) }
                    }
                } else if volume != nil {
                    Button("打开") { mounts.open(id) }
                    Button("卸载") { mounts.disconnect(spec) }
                } else {
                    Button(mounts.messages[id] == nil ? "连接" : "重试") { mounts.connect(spec) }
                        .accessibilityIdentifier("network-connect-" + spec.name)
                    Button("编辑…") { editing = spec }
                        .accessibilityIdentifier("network-edit-" + spec.name)
                    if spec.usesPassword {
                        Button("忘记密码") { remove(spec, passwordOnly: true) }
                    }
                    Button("删除", systemImage: "trash", role: .destructive) { removing = spec }
                        .labelStyle(.iconOnly).accessibilityIdentifier("network-delete-" + spec.name)
                }
            }
            if let volume {
                HStack {
                    Text(verbatim: volume.path).textSelection(.enabled).truncationMode(.middle).lineLimit(1)
                    Button("复制路径", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(volume.path, forType: .string)
                    }.labelStyle(.iconOnly)
                }.font(.caption).foregroundStyle(.secondary)
                if spec.kind == .ftp {
                    if let queue = mounts.queues[id] {
                        Text("待上传及上传中 \(queue.uploads) · 错误 \(queue.errors)").font(.caption)
                    } else { Text("正在核对 FTP 上传状态…").font(.caption) }
                }
            }
            if let message = mounts.messages[id] {
                Text(message).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            }
        }.padding(.vertical, 4)
    }
}

private struct ConnectionEditor: View {
    let mounts: NetworkMounts
    @State var draft: NetworkConnection
    @Environment(\.dismiss) private var dismiss
    @State private var port = ""
    @State private var password = ""
    @State private var hosts = [String]()
    @State private var query = ""
    @State private var discovery = SMBDiscovery()
    @State private var discovering = false
    @State private var failure: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(mounts.connections.contains { $0.id == draft.id } ? "编辑连接" : "添加远程存储").font(.headline).padding()
            Form {
                Section {
                    Picker("协议", selection: $draft.kind) {
                        ForEach(NetworkProtocol.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    TextField("名称", text: $draft.name, prompt: Text("默认使用主机名"))
                        .accessibilityIdentifier("network-name")
                    TextField("主机", text: $draft.host, prompt: Text("域名、IP 或 \(draft.kind.rawValue.lowercased()):// 地址"))
                        .accessibilityIdentifier("network-host")
                    if draft.kind == .smb { discoveryPicker }
                    if draft.kind == .sftp { sshPicker }
                    TextField("端口", text: $port, prompt: Text(draft.kind == .sftp ? "沿用 SSH 配置" : String(draft.defaultPort)))
                    TextField(draft.kind == .smb ? "共享名称" : "远程目录", text: $draft.directory,
                              prompt: Text(draft.kind == .smb ? "留空，连接时选择" : "留空使用登录目录"))
                    Toggle("以只读方式挂载", isOn: $draft.readOnly)
                }
                Section("身份验证") {
                    if draft.kind == .ftp {
                        Picker("安全性", selection: $draft.transport) {
                            ForEach(FTPTransport.allCases) { Text($0.label).tag($0) }
                        }
                        if draft.transport == .plain {
                            Text("明文传输会暴露密码和文件内容。").foregroundStyle(.orange)
                        }
                    }
                    if draft.kind != .sftp {
                        Toggle(draft.kind == .ftp ? "匿名登录" : "以客人身份连接", isOn: $draft.guest)
                    }
                    if !draft.guest {
                        TextField("用户名", text: $draft.user, prompt: Text(draft.kind == .sftp ? "沿用 SSH 配置" : ""))
                        if draft.kind == .sftp {
                            Text("使用 OpenSSH 配置、密钥和 SSH Agent。需要密码、密钥口令或首次确认指纹时会单独提示。")
                                .foregroundStyle(.secondary)
                        } else if !draft.user.isEmpty {
                            SecureField("存入钥匙串", text: $password, prompt: Text("留空不更改，未保存时连接再询问"))
                        }
                    }
                }
            }.formStyle(.grouped)
            Divider()
            if let failure { Text(failure).foregroundStyle(.red).padding(.horizontal) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save(connect: false) }
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("network-save")
                Button("保存并连接") { save(connect: true) }
                    .accessibilityIdentifier("network-save-connect")
            }.padding()
        }
        .frame(width: 520, height: 610)
        .disabled(saving)
        .onAppear { port = draft.port.map(String.init) ?? "" }
        .onChange(of: draft.kind) {
            port = ""; password = ""; draft.guest = false; draft.directory = ""; failure = nil
        }
        .onChange(of: draft.host) { password = "" }
        .onChange(of: port) { password = "" }
        .onChange(of: draft.user) { password = "" }
        .onChange(of: draft.guest) { password = "" }
        .onChange(of: draft.transport) { password = "" }
    }

    private var discoveryPicker: some View {
        Group {
            if !discovering {
                Button("发现附近的 SMB 设备", systemImage: "network") {
                    discovering = true
                    discovery.start()
                }
            } else if let failure = discovery.failure { Text(failure).foregroundStyle(.secondary) }
            else {
                Picker("附近的设备", selection: Binding(get: { draft.host }, set: { host in
                    if let server = discovery.servers.first(where: { $0.host == host }) {
                        draft.host = server.host
                        port = server.port == 445 ? "" : String(server.port)
                    }
                })) {
                    Text(discovery.servers.isEmpty ? "正在查找 SMB 设备…" : "选择服务器").tag(draft.host)
                    ForEach(discovery.servers.filter { $0.host != draft.host }) { Text($0.name).tag($0.host) }
                }
            }
        }.onDisappear { discovery.stop(); discovering = false }
    }

    private var sshPicker: some View {
        Group {
            if !hosts.isEmpty {
                TextField("搜索 SSH 配置", text: $query)
                Picker("SSH 主机", selection: $draft.host) {
                    Text(draft.host.isEmpty ? "选择别名" : draft.host).tag(draft.host)
                    ForEach(hosts.filter { $0 != draft.host && (query.isEmpty || $0.localizedCaseInsensitiveContains(query)) },
                            id: \.self) { Text($0).tag($0) }
                }
            } else { Text("可直接输入 ~/.ssh/config 中的别名。").foregroundStyle(.secondary) }
        }.task { hosts = await Task.detached { SSHHosts.read() }.value }
    }

    private func save(connect: Bool) {
        guard port.isEmpty || Int(port) != nil else { failure = "请输入有效端口。"; return }
        draft.port = Int(port)
        saving = true
        Task {
            do {
                let connection = try await mounts.save(draft, password: password)
                dismiss()
                if connect { mounts.connect(connection) }
            } catch { failure = error.localizedDescription; saving = false }
        }
    }
}
