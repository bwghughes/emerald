import SwiftUI
import AppKit
import EmeraldCore

extension Color {
    static let emeraldAccent = Color(red: 0.06, green: 0.72, blue: 0.51)
}

struct MessageBubbleView: View {
    @Environment(AppState.self) private var appState

    let message: ChatMessage
    let isLastMessage: Bool

    @State private var isHovering = false
    @State private var isEditing = false
    @State private var editDraft = ""
    @State private var copied = false

    var body: some View {
        Group {
            switch message.role {
            case .user:
                userMessageView
            case .assistant:
                assistantMessageView
            case .system, .tool:
                EmptyView()
            }
        }
        .onHover { hovering in
            isHovering = hovering
        }
    }

    // MARK: - User Message

    private var userMessageView: some View {
        HStack {
            Spacer(minLength: 60)
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    FlowAttachmentRow(attachments: message.attachments)
                }

                if isEditing {
                    VStack(alignment: .trailing, spacing: 8) {
                        TextEditor(text: $editDraft)
                            .font(.body)
                            .frame(minHeight: 70, maxHeight: 200)
                            .padding(6)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color.emeraldAccent, lineWidth: 1.5)
                            )
                        HStack(spacing: 8) {
                            Button("Cancel") {
                                isEditing = false
                            }
                            .buttonStyle(.bordered)
                            Button("Save & Rerun") {
                                isEditing = false
                                appState.editAndRerunUserMessage(messageID: message.id, newContent: editDraft)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.emeraldAccent)
                        }
                    }
                    .frame(minWidth: 320, maxWidth: 580)
                } else if !message.content.isEmpty {
                    Text(message.content)
                        .font(.body)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.emeraldAccent.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.emeraldAccent.opacity(0.28), lineWidth: 1)
                        )
                }

                HStack(spacing: 10) {
                    Button {
                        copyToClipboard(message.content)
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)

                    if !appState.isGenerating {
                        Button {
                            editDraft = message.content
                            isEditing = true
                        } label: {
                            Label("Edit", systemImage: "pencil")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }
                .opacity(isHovering && !isEditing ? 1 : 0)
                .animation(.easeInOut(duration: 0.15), value: isHovering)
            }
        }
    }

    // MARK: - Assistant Message

    private var assistantMessageView: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.emeraldAccent.opacity(0.15))
                    .frame(width: 28, height: 28)
                Image(systemName: "diamond.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.emeraldAccent)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 10) {
                // Collapsible Thinking block
                if appState.settings.showThinkingBlocks && !message.reasoning.isEmpty {
                    ThinkingDisclosureView(
                        reasoning: message.reasoning,
                        isStreaming: isLastMessage && appState.isGenerating && message.content.isEmpty && message.toolCalls.isEmpty,
                        expandedByDefault: appState.settings.expandThinkingByDefault
                    )
                }

                // Streaming placeholder before first token
                if isLastMessage && appState.isGenerating && message.content.isEmpty && message.reasoning.isEmpty && message.toolCalls.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Waiting for model...")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                // Markdown content
                if !message.content.isEmpty {
                    MarkdownRendererView(text: message.content)
                }

                // MCP Tool Call cards
                if !message.toolCalls.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(message.toolCalls) { call in
                            ToolCallCardView(record: call)
                        }
                    }
                }

                // Error callout
                if let errorText = message.errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(errorText)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.red.opacity(0.25), lineWidth: 1)
                    )
                }

                // Footer metrics & actions
                HStack(spacing: 12) {
                    if let metrics = message.metrics {
                        Text(formatMetrics(metrics))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }

                    Spacer()

                    if !appState.isGenerating {
                        HStack(spacing: 10) {
                            if !message.content.isEmpty {
                                Button {
                                    copyToClipboard(message.content)
                                } label: {
                                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                            }

                            Button {
                                appState.regenerateFromAssistantMessage(messageID: message.id)
                            } label: {
                                Label("Regenerate", systemImage: "arrow.clockwise")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                        }
                        .opacity(isHovering || isLastMessage ? 1 : 0)
                        .animation(.easeInOut(duration: 0.15), value: isHovering)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copied = false
        }
    }

    private func formatMetrics(_ m: MessageMetrics) -> String {
        var parts: [String] = []
        if let tps = m.decodeTokensPerSecond, tps > 0 {
            parts.append(String(format: "%.1f tok/s", tps))
        }
        if let comp = m.completionTokens {
            parts.append("\(comp) tok")
        }
        if let think = m.reasoningTokens, think > 0 {
            parts.append("\(think) think")
        }
        if let prompt = m.promptTokens, prompt > 0, let cached = m.cachedTokens, cached > 0 {
            let pct = Int((Double(cached) / Double(prompt)) * 100.0)
            parts.append("\(pct)% cached")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Collapsible Thinking Block

struct ThinkingDisclosureView: View {
    let reasoning: String
    let isStreaming: Bool
    let expandedByDefault: Bool

    @State private var isExpanded: Bool = false
    @State private var didInitialize = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Image(systemName: "brain")
                        .font(.caption)
                        .foregroundStyle(Color.emeraldAccent)
                    Text(isStreaming ? "Thinking..." : "Thinking")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if isStreaming {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Text("(\(reasoning.count) chars)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                    .opacity(0.5)
                ScrollView {
                    Text(reasoning)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 260)
            }
        }
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .onAppear {
            if !didInitialize {
                isExpanded = expandedByDefault
                didInitialize = true
            }
        }
    }
}

// MARK: - MCP Tool Call Card (with Inline Approval)

struct ToolCallCardView: View {
    @Environment(AppState.self) private var appState
    let record: ToolCallRecord

    @State private var isExpanded = false
    @State private var showRawJSON = false

    private struct StructuredBankingPreview: Decodable {
        var headline: String
        var adviceLine: String
        var summaryMarkdown: String?
    }

    private var bankingPreview: StructuredBankingPreview? {
        guard record.status == .completed,
              !record.isError,
              let text = record.resultText,
              let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(StructuredBankingPreview.self, from: data),
              !decoded.headline.isEmpty else {
            return nil
        }
        return decoded
    }

    private var isAwaitingUserDecision: Bool {
        appState.pendingApprovalToolCallIDs.contains(record.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    statusIcon
                    Text(record.serverName)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.emeraldAccent.opacity(0.14))
                        .foregroundStyle(Color.emeraldAccent)
                        .clipShape(Capsule())

                    Text(record.toolName)
                        .font(.callout.monospaced().weight(.medium))
                        .foregroundStyle(.primary)

                    Spacer()

                    if let ms = record.durationMs {
                        Text(ms >= 1000 ? String(format: "%.1fs", ms / 1000.0) : String(format: "%.0fms", ms))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }

                    Text(statusLabel)
                        .font(.caption)
                        .foregroundStyle(statusColor)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Native Banking Summary Banner when a Starling tool returns a structured report
            if let preview = bankingPreview, !isAwaitingUserDecision {
                let isShortfall = preview.headline.lowercased().contains("short")
                    || preview.adviceLine.lowercased().contains("top up")
                let accent: Color = isShortfall ? .orange : Color.emeraldAccent

                Divider().opacity(0.5)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: isShortfall ? "exclamationmark.triangle.fill" : "sterlingsign.circle.fill")
                        .font(.callout)
                        .foregroundStyle(accent)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(preview.headline)
                            .font(.callout.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                        if !preview.adviceLine.isEmpty {
                            Text(preview.adviceLine)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(accent.opacity(0.06))
            }

            // Approval Bar when waiting on user
            if isAwaitingUserDecision {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Arguments")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(prettyJSON(record.argumentsJSON))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 6))

                    HStack(spacing: 8) {
                        Button {
                            appState.resolveToolApproval(toolCallID: record.id, decision: .allowOnce)
                        } label: {
                            Label("Allow Once", systemImage: "checkmark")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)
                        .controlSize(.small)

                        Button {
                            appState.resolveToolApproval(toolCallID: record.id, decision: .alwaysAllow)
                        } label: {
                            Label("Always Allow", systemImage: "checkmark.shield")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(role: .destructive) {
                            appState.resolveToolApproval(toolCallID: record.id, decision: .deny)
                        } label: {
                            Label("Deny", systemImage: "xmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()
                    }
                }
                .padding(12)
                .background(Color.orange.opacity(0.06))
            } else if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if let preview = bankingPreview, let md = preview.summaryMarkdown, !md.isEmpty, !showRawJSON {
                        HStack {
                            Text("Formatted Report")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Show Raw JSON") { showRawJSON = true }
                                .font(.caption2)
                                .buttonStyle(.borderless)
                        }
                        MarkdownRendererView(text: md)
                    } else {
                        HStack {
                            Text("Arguments")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if bankingPreview?.summaryMarkdown != nil {
                                Button("Show Formatted Report") { showRawJSON = false }
                                    .font(.caption2)
                                    .buttonStyle(.borderless)
                            }
                        }
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(prettyJSON(record.argumentsJSON))
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 6))

                        if let res = record.resultText {
                            Text("Result")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ScrollView {
                                Text(res)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(record.isError ? .red : .primary)
                                    .textSelection(.enabled)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 220)
                            .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .padding(12)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isAwaitingUserDecision ? Color.orange.opacity(0.55) : Color.primary.opacity(0.11),
                    lineWidth: isAwaitingUserDecision ? 1.5 : 1
                )
        )
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch record.status {
        case .awaitingApproval:
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(.orange)
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.emeraldAccent)
        case .denied:
            Image(systemName: "nosign")
                .foregroundStyle(.orange)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private var statusLabel: String {
        switch record.status {
        case .awaitingApproval: return isAwaitingUserDecision ? "Approval needed" : "Pending"
        case .running: return "Running..."
        case .completed: return "Done"
        case .denied: return "Denied"
        case .failed: return "Error"
        }
    }

    private var statusColor: Color {
        switch record.status {
        case .awaitingApproval: return .orange
        case .running: return .secondary
        case .completed: return Color.emeraldAccent
        case .denied: return .orange
        case .failed: return .red
        }
    }

    private func prettyJSON(_ raw: String) -> String {
        if let val = JSONValue.parse(raw) {
            return val.prettyPrinted()
        }
        return raw
    }
}

struct FlowAttachmentRow: View {
    let attachments: [ChatAttachment]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(attachments) { att in
                HStack(spacing: 5) {
                    Image(systemName: att.kind == .mcpResource ? "cube.transparent" : "doc.text")
                        .font(.caption2)
                        .foregroundStyle(Color.emeraldAccent)
                    Text(att.name)
                        .font(.caption)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
            }
        }
    }
}
