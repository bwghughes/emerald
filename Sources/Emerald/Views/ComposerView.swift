import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EmeraldCore

// MARK: - Native NSTextView Composer (Return sends, Shift+Return inserts newline)

struct PromptTextView: NSViewRepresentable {
    @Binding var text: String
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = SubmittingNSTextView()
        textView.delegate = context.coordinator
        textView.onSubmit = onSubmit
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        textView.textColor = NSColor.labelColor
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? SubmittingNSTextView else { return }
        textView.onSubmit = onSubmit
        if textView.string != text {
            textView.string = text
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite,
              let editor = nsView.documentView as? NSTextView, let font = editor.font else { return nil }
        let inset = editor.textContainerInset
        let padding = editor.textContainer?.lineFragmentPadding ?? 0
        let lineWidth = max(1, width - 2 * (inset.width + padding))
        // Include a final empty line when the draft ends with a newline.
        let draft = text.hasSuffix("\n") ? text + " " : text
        let bounds = (draft as NSString).boundingRect(
            with: NSSize(width: lineWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return CGSize(width: width, height: min(150, max(36, ceil(bounds.height) + 2 * inset.height)))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptTextView

        init(_ parent: PromptTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

final class SubmittingNSTextView: NSTextView {
    var onSubmit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Return / Enter without Shift submits
        if (event.keyCode == 36 || event.keyCode == 76),
           !event.modifierFlags.contains(.shift),
           !event.modifierFlags.contains(.option),
           !event.modifierFlags.contains(.control) {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Composer View

struct ComposerView: View {
    @Environment(AppState.self) private var appState

    @State private var isDropTargeted = false
    @State private var showResourcesPopover = false
    @State private var showPromptsPopover = false
    @State private var showToolsPopover = false
    @State private var activePromptForArgs: MCPPrompt?

    var body: some View {
        @Bindable var state = appState
        let disabledServers = appState.selectedConversation?.disabledMCPServers ?? []
        let activeTools = appState.mcpManager.activeTools(excluding: disabledServers)
        let activeResources = appState.mcpManager.activeResources(excluding: disabledServers)
        let activePrompts = appState.mcpManager.activePrompts(excluding: disabledServers)

        VStack(alignment: .leading, spacing: 8) {
            // Draft attachments chips
            if !appState.draftAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(appState.draftAttachments) { att in
                            HStack(spacing: 5) {
                                Image(systemName: att.kind == .mcpResource ? "cube.transparent" : "doc.text")
                                    .font(.caption)
                                    .foregroundStyle(Color.emeraldAccent)
                                Text(att.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(att.byteCount), countStyle: .file))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Button {
                                    appState.removeDraftAttachment(id: att.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                        }
                    }
                }
            }

            // Text input area
            ZStack(alignment: .topLeading) {
                if appState.composerText.isEmpty {
                    Text("Message \(appState.activeBot.name)")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .allowsHitTesting(false)
                }

                PromptTextView(
                    text: $state.composerText,
                    onSubmit: {
                        appState.sendCurrentComposer()
                    }
                )
                .accessibilityLabel("Message")
                .help("Return to send, Shift-Return for a new line")
            }

            // Bottom Action Bar
            HStack(spacing: 12) {
                // Local File Attachment button
                Button {
                    pickLocalFiles()
                } label: {
                    Image(systemName: "paperclip")
                        .font(.body)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Attach local text or code files")

                // MCP Resources Picker
                Button {
                    showResourcesPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cube.transparent")
                        if !activeResources.isEmpty {
                            Text("\(activeResources.count)")
                                .font(.caption2.monospacedDigit())
                        }
                    }
                    .font(.body)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Attach MCP Resource")
                .popover(isPresented: $showResourcesPopover, arrowEdge: .top) {
                    MCPResourcesPopover(resources: activeResources) { resource in
                        showResourcesPopover = false
                        Task {
                            await appState.attachMCPResource(resource)
                        }
                    }
                }

                // MCP Prompts Picker
                Button {
                    showPromptsPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.badge.star")
                        if !activePrompts.isEmpty {
                            Text("\(activePrompts.count)")
                                .font(.caption2.monospacedDigit())
                        }
                    }
                    .font(.body)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Insert MCP Prompt")
                .popover(isPresented: $showPromptsPopover, arrowEdge: .top) {
                    MCPPromptsPopover(prompts: activePrompts) { prompt in
                        showPromptsPopover = false
                        if prompt.arguments.isEmpty {
                            Task {
                                await appState.applyMCPPrompt(prompt, arguments: [:])
                            }
                        } else {
                            activePromptForArgs = prompt
                        }
                    }
                }

                // Active MCP Tools indicator
                Button {
                    showToolsPopover.toggle()
                } label: {
                    Label(activeTools.isEmpty ? "Tools" : "Tools (\(activeTools.count))", systemImage: "wrench.and.screwdriver")
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Manage MCP tools")
                .popover(isPresented: $showToolsPopover, arrowEdge: .top) {
                    MCPQuickTogglePopover()
                }

                Spacer()

                if appState.isGenerating {
                    Button {
                        appState.stopGeneration()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 27))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .help("Stop generation")
                } else {
                    let canSend = !appState.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !appState.draftAttachments.isEmpty
                    Button {
                        appState.sendCurrentComposer()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 27))
                            .foregroundStyle(canSend ? Color.emeraldAccent : Color.secondary.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help("Send message (Return)")
                }
            }
            .padding(.leading, 8)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.emeraldAccent : Color.primary.opacity(0.12),
                    lineWidth: isDropTargeted ? 2 : 0.75
                )
        )
        .emeraldIridescentBorder(
            cornerRadius: 20,
            lineWidth: 1.25,
            isActive: appState.isGenerating || appState.activeRelayJobStatusText != nil,
            enabled: appState.settings.enableMetalShaders
        )
        .shadow(color: Color.black.opacity(0.06), radius: 10, y: 3)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        appState.attachLocalFile(url: url)
                    }
                }
            }
            return true
        }
        .sheet(item: $activePromptForArgs) { prompt in
            MCPPromptArgumentsSheet(prompt: prompt) { args, sendImmediately in
                Task {
                    await appState.applyMCPPrompt(prompt, arguments: args, sendImmediately: sendImmediately)
                }
            }
        }
    }

    private func pickLocalFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Select text, markdown, or code files to attach"
        if panel.runModal() == .OK {
            for url in panel.urls {
                appState.attachLocalFile(url: url)
            }
        }
    }
}

// MARK: - MCP Popovers & Prompt Arguments Sheet

struct MCPResourcesPopover: View {
    let resources: [MCPResource]
    let onSelect: (MCPResource) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MCP Resources")
                .font(.headline)
            if resources.isEmpty {
                Text("No MCP resources available. Connect an MCP server that exposes resources in Settings (⌘,).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 260, alignment: .leading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(resources) { res in
                            Button {
                                onSelect(res)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(res.name)
                                            .font(.callout.weight(.medium))
                                        Spacer()
                                        Text(res.serverName)
                                            .font(.caption2)
                                            .foregroundStyle(Color.emeraldAccent)
                                    }
                                    Text(res.uri)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .frame(width: 300)
                .frame(maxHeight: 260)
            }
        }
        .padding(12)
    }
}

struct MCPPromptsPopover: View {
    let prompts: [MCPPrompt]
    let onSelect: (MCPPrompt) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MCP Prompts")
                .font(.headline)
            if prompts.isEmpty {
                Text("No MCP prompts available. Connect an MCP server that exposes prompts in Settings (⌘,).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 260, alignment: .leading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(prompts) { prompt in
                            Button {
                                onSelect(prompt)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(prompt.name)
                                            .font(.callout.weight(.medium))
                                        Spacer()
                                        Text(prompt.serverName)
                                            .font(.caption2)
                                            .foregroundStyle(Color.emeraldAccent)
                                    }
                                    if let desc = prompt.description, !desc.isEmpty {
                                        Text(desc)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .frame(width: 300)
                .frame(maxHeight: 260)
            }
        }
        .padding(12)
    }
}

struct MCPPromptArgumentsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let prompt: MCPPrompt
    let onApply: ([String: String], Bool) -> Void

    @State private var values: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("MCP Prompt: \(prompt.name)")
                .font(.headline)
            if let desc = prompt.description, !desc.isEmpty {
                Text(desc)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Form {
                ForEach(prompt.arguments) { arg in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(arg.name)
                                .font(.callout.weight(.medium))
                            if arg.required {
                                Text("required")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                        if let desc = arg.description, !desc.isEmpty {
                            Text(desc)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        TextField(arg.name, text: Binding(
                            get: { values[arg.name] ?? "" },
                            set: { values[arg.name] = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Insert in Composer") {
                    onApply(values, false)
                    dismiss()
                }
                Button("Send Now") {
                    onApply(values, true)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

struct MCPQuickTogglePopover: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("MCP Servers (This Chat)")
                    .font(.headline)
                Spacer()
                SettingsLink {
                    Text("Configure...")
                        .font(.caption)
                }
            }

            if appState.mcpManager.servers.isEmpty {
                Text("No MCP servers configured yet. Open Settings (⌘,) → MCP Servers to add stdio or HTTP/SSE servers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(appState.mcpManager.servers) { srv in
                    let isDisabledForChat = appState.selectedConversation?.disabledMCPServers.contains(srv.config.name) ?? false
                    HStack {
                        Circle()
                            .fill(srv.connectionState.isConnected ? Color.emeraldAccent : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(srv.config.name)
                                .font(.callout.weight(.medium))
                            Text("\(srv.tools.count) tools · \(srv.connectionState.label)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { !isDisabledForChat },
                            set: { enabled in
                                appState.updateSelectedConversation { conv in
                                    if enabled {
                                        conv.disabledMCPServers.remove(srv.config.name)
                                    } else {
                                        conv.disabledMCPServers.insert(srv.config.name)
                                    }
                                }
                            }
                        ))
                        .labelsHidden()
                        .disabled(!srv.connectionState.isConnected)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
