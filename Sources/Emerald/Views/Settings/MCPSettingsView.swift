import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EmeraldCore

struct MCPSettingsView: View {
    @Environment(AppState.self) private var appState

    enum EditorMode: String, CaseIterable {
        case ui = "Servers UI"
        case json = "mcpServers JSON"
    }

    @State private var mode: EditorMode = .ui
    @State private var selectedServerName: String?
    @State private var rawJSON: String = ""
    @State private var jsonSavedNotice = false
    @State private var showAddServerSheet = false

    var body: some View {
        VStack(spacing: 0) {
            // Top bar: Mode toggle + Approval policy
            HStack(spacing: 12) {
                Picker("Mode", selection: $mode) {
                    ForEach(EditorMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)

                Spacer()

                Picker("Tool Approval:", selection: Binding(
                    get: { appState.settings.globalToolApprovalMode },
                    set: {
                        appState.settings.globalToolApprovalMode = $0
                        appState.saveSettings()
                    }
                )) {
                    ForEach(ToolApprovalMode.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                .frame(maxWidth: 330)

                if !appState.settings.alwaysAllowedTools.isEmpty {
                    Button("Clear Allowed (\(appState.settings.alwaysAllowedTools.count))") {
                        appState.settings.alwaysAllowedTools.removeAll()
                        appState.saveSettings()
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if mode == .ui {
                serversUIMode
            } else {
                rawJSONMode
            }
        }
        .onAppear {
            rawJSON = appState.mcpManager.exportRawJSON()
            if selectedServerName == nil {
                selectedServerName = appState.mcpManager.servers.first?.config.name
            }
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .json {
                rawJSON = appState.mcpManager.exportRawJSON()
            }
        }
        .sheet(isPresented: $showAddServerSheet) {
            AddMCPServerSheet { newConfig in
                Task {
                    await appState.mcpManager.upsertServer(newConfig)
                    selectedServerName = newConfig.name
                    rawJSON = appState.mcpManager.exportRawJSON()
                }
            }
        }
    }

    // MARK: - Servers UI Mode

    private var serversUIMode: some View {
        HSplitView {
            // Left list
            VStack(spacing: 0) {
                if appState.mcpManager.servers.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("No MCP Servers")
                            .font(.callout.weight(.medium))
                        Text("Add a stdio or HTTP/SSE server, or paste Claude Desktop JSON.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selectedServerName) {
                        ForEach(appState.mcpManager.servers) { srv in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(statusColor(for: srv.connectionState))
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(srv.config.name)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(srv.config.transport.rawValue) · \(srv.tools.count) tools")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { srv.config.enabled },
                                    set: { enabled in
                                        Task {
                                            await appState.mcpManager.setServerEnabled(named: srv.config.name, enabled: enabled)
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .controlSize(.mini)
                            }
                            .tag(srv.config.name)
                        }
                    }
                    .listStyle(.inset)
                }

                Divider()

                HStack(spacing: 8) {
                    Button {
                        showAddServerSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Add MCP Server")

                    Button {
                        if let name = selectedServerName {
                            Task {
                                await appState.mcpManager.deleteServer(named: name)
                                selectedServerName = appState.mcpManager.servers.first?.config.name
                            }
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.borderless)
                    .disabled(selectedServerName == nil)
                    .help("Delete Selected Server")

                    Spacer()

                    Button {
                        Task { await appState.mcpManager.connectAllEnabled() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Reconnect All Enabled")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .frame(minWidth: 200, idealWidth: 225, maxWidth: 260)

            // Right detail editor & live inspector
            if let name = selectedServerName,
               let runtime = appState.mcpManager.servers.first(where: { $0.config.name == name }) {
                MCPServerDetailEditor(runtime: runtime) { updated, oldName in
                    Task {
                        await appState.mcpManager.upsertServer(updated, originalName: oldName)
                        selectedServerName = updated.name
                    }
                }
                .id(runtime.config.name)
            } else {
                ContentUnavailableView(
                    "Select or Add an MCP Server",
                    systemImage: "puzzlepiece.extension",
                    description: Text("Connect local stdio servers (npx, uvx, python, binaries) or remote Streamable HTTP / SSE servers.")
                )
            }
        }
    }

    // MARK: - Raw mcpServers JSON Mode

    private var rawJSONMode: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Compatible with Claude Desktop / Cursor `mcpServers` JSON format.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Import JSON File...") {
                    importJSONFile()
                }
                .controlSize(.small)
                Button("Reveal File in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([appState.mcpManager.configFileURL])
                }
                .controlSize(.small)
            }

            TextEditor(text: $rawJSON)
                .font(.system(.callout, design: .monospaced))
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )

            if let err = appState.mcpManager.lastJSONError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                if jsonSavedNotice {
                    Label("Applied & reconnecting servers...", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.emeraldAccent)
                }
                Spacer()
                Button("Revert") {
                    rawJSON = appState.mcpManager.exportRawJSON()
                    appState.mcpManager.lastJSONError = nil
                }
                Button("Apply & Connect") {
                    Task {
                        let ok = await appState.mcpManager.applyRawJSON(rawJSON)
                        if ok {
                            rawJSON = appState.mcpManager.exportRawJSON()
                            jsonSavedNotice = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                                jsonSavedNotice = false
                            }
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
            }
        }
        .padding(14)
    }

    private func importJSONFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url,
           let str = try? String(contentsOf: url, encoding: .utf8) {
            rawJSON = str
        }
    }

    private func statusColor(for state: MCPConnectionState) -> Color {
        switch state {
        case .connected: return Color.emeraldAccent
        case .connecting: return .orange
        case .failed: return .red
        case .disconnected: return .secondary.opacity(0.4)
        }
    }
}

// MARK: - Detail Editor & Live Capabilities Inspector

private struct MCPServerDetailEditor: View {
    @Environment(AppState.self) private var appState
    let runtime: MCPServerRuntimeState
    let onSave: (MCPServerConfig, String) -> Void

    @State private var name: String
    @State private var transport: MCPTransportType
    @State private var command: String
    @State private var argsText: String
    @State private var envText: String
    @State private var workingDirectory: String
    @State private var url: String
    @State private var headersText: String
    @State private var approvalOverride: MCPServerApprovalOverride
    @State private var inspectTab: Int = 0

    init(runtime: MCPServerRuntimeState, onSave: @escaping (MCPServerConfig, String) -> Void) {
        self.runtime = runtime
        self.onSave = onSave
        let cfg = runtime.config
        _name = State(initialValue: cfg.name)
        _transport = State(initialValue: cfg.transport)
        _command = State(initialValue: cfg.command)
        _argsText = State(initialValue: cfg.args.joined(separator: "\n"))
        _envText = State(initialValue: cfg.env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n"))
        _workingDirectory = State(initialValue: cfg.workingDirectory ?? "")
        _url = State(initialValue: cfg.url)
        _headersText = State(initialValue: cfg.headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
        _approvalOverride = State(initialValue: cfg.approvalOverride)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Header status & action buttons
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(runtime.config.name)
                                    .font(.headline)
                                if let info = runtime.serverInfoName {
                                    Text("(\(info) \(runtime.serverInfoVersion ?? ""))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(runtime.connectionState.label)
                                .font(.caption)
                                .foregroundStyle(runtime.connectionState.isConnected ? Color.emeraldAccent : .secondary)
                        }
                        Spacer()
                        if runtime.connectionState.isConnected {
                            Button("Disconnect") {
                                Task { await appState.mcpManager.disconnectServer(named: runtime.config.name) }
                            }
                            .controlSize(.small)
                        }
                        Button("Save & Connect") {
                            saveConfig()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)
                        .controlSize(.small)
                    }

                    Divider()

                    // Form fields
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("Name").font(.callout).foregroundStyle(.secondary)
                            TextField("server-name", text: $name)
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text("Transport").font(.callout).foregroundStyle(.secondary)
                            Picker("", selection: $transport) {
                                ForEach(MCPTransportType.allCases) { t in
                                    Text(t.displayName).tag(t)
                                }
                            }
                            .labelsHidden()
                        }
                        GridRow {
                            Text("Approval").font(.callout).foregroundStyle(.secondary)
                            Picker("", selection: $approvalOverride) {
                                ForEach(MCPServerApprovalOverride.allCases) { a in
                                    Text(a.displayName).tag(a)
                                }
                            }
                            .labelsHidden()
                        }

                        if transport == .stdio {
                            GridRow {
                                Text("Command").font(.callout).foregroundStyle(.secondary)
                                TextField("e.g. npx, uvx, python3, /path/to/bin", text: $command)
                                    .font(.body.monospaced())
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("Arguments\n(1 per line)").font(.caption).foregroundStyle(.secondary)
                                TextEditor(text: $argsText)
                                    .font(.caption.monospaced())
                                    .frame(height: 58)
                                    .padding(4)
                                    .background(Color(nsColor: .textBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                            }
                            GridRow {
                                Text("Env Vars\n(KEY=VAL)").font(.caption).foregroundStyle(.secondary)
                                TextEditor(text: $envText)
                                    .font(.caption.monospaced())
                                    .frame(height: 50)
                                    .padding(4)
                                    .background(Color(nsColor: .textBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                            }
                            GridRow {
                                Text("Working Dir").font(.callout).foregroundStyle(.secondary)
                                TextField("Optional path", text: $workingDirectory)
                                    .font(.body.monospaced())
                                    .textFieldStyle(.roundedBorder)
                            }
                        } else {
                            GridRow {
                                Text("Endpoint URL").font(.callout).foregroundStyle(.secondary)
                                TextField("http://localhost:3000/mcp or .../sse", text: $url)
                                    .font(.body.monospaced())
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("Headers\n(Key: Val)").font(.caption).foregroundStyle(.secondary)
                                TextEditor(text: $headersText)
                                    .font(.caption.monospaced())
                                    .frame(height: 58)
                                    .padding(4)
                                    .background(Color(nsColor: .textBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                            }
                        }
                    }

                    Divider()

                    // Live capabilities inspector
                    Picker("", selection: $inspectTab) {
                        Text("Tools (\(runtime.tools.count))").tag(0)
                        Text("Resources (\(runtime.resources.count))").tag(1)
                        Text("Prompts (\(runtime.prompts.count))").tag(2)
                        Text("Logs (\(runtime.logs.count))").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Group {
                        switch inspectTab {
                        case 0:
                            if runtime.tools.isEmpty {
                                Text("No tools discovered.")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(runtime.tools) { tool in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(tool.name)
                                                .font(.callout.monospaced().weight(.medium))
                                            if !tool.description.isEmpty {
                                                Text(tool.description)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(0.04))
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }
                                }
                            }
                        case 1:
                            if runtime.resources.isEmpty {
                                Text("No resources discovered.")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(runtime.resources) { res in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(res.name).font(.callout.weight(.medium))
                                            Text(res.uri).font(.caption.monospaced()).foregroundStyle(.secondary)
                                        }
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(0.04))
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }
                                }
                            }
                        case 2:
                            if runtime.prompts.isEmpty {
                                Text("No prompts discovered.")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(runtime.prompts) { p in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(p.name).font(.callout.weight(.medium))
                                            if let d = p.description {
                                                Text(d).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(0.04))
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }
                                }
                            }
                        default:
                            ScrollView {
                                Text(runtime.logs.isEmpty ? "No logs yet." : runtime.logs.joined(separator: "\n"))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                            }
                            .frame(height: 120)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private func saveConfig() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }

        let args = argsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var env: [String: String] = [:]
        for line in envText.components(separatedBy: .newlines) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let v = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { env[k] = v }
        }

        var headers: [String: String] = [:]
        for line in headersText.components(separatedBy: .newlines) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { headers[k] = v }
        }

        let updated = MCPServerConfig(
            name: cleanName,
            enabled: true,
            transport: transport,
            command: command.trimmingCharacters(in: .whitespacesAndNewlines),
            args: args,
            env: env,
            workingDirectory: workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : workingDirectory,
            url: url.trimmingCharacters(in: .whitespacesAndNewlines),
            headers: headers,
            approvalOverride: approvalOverride
        )
        onSave(updated, runtime.config.name)
    }
}

private struct AddMCPServerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onAdd: (MCPServerConfig) -> Void

    @State private var name = ""
    @State private var transport: MCPTransportType = .stdio
    @State private var command = "npx"
    @State private var argsLine = "-y\n@modelcontextprotocol/server-filesystem\n/tmp"
    @State private var url = "http://localhost:3000/mcp"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add MCP Server")
                .font(.headline)

            Form {
                TextField("Server Name (e.g. filesystem)", text: $name)
                Picker("Transport", selection: $transport) {
                    ForEach(MCPTransportType.allCases) { t in
                        Text(t.displayName).tag(t)
                    }
                }
                if transport == .stdio {
                    TextField("Command", text: $command)
                        .font(.body.monospaced())
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Arguments (one per line)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $argsLine)
                            .font(.caption.monospaced())
                            .frame(height: 80)
                    }
                } else {
                    TextField("Server URL", text: $url)
                        .font(.body.monospaced())
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Add & Connect") {
                    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let args = argsLine.components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    let cfg = MCPServerConfig(
                        name: cleanName.isEmpty ? "mcp-server" : cleanName,
                        enabled: true,
                        transport: transport,
                        command: command.trimmingCharacters(in: .whitespacesAndNewlines),
                        args: args,
                        url: url.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    onAdd(cfg)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}
