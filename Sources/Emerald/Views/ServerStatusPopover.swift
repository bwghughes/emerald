import SwiftUI
import AppKit
import EmeraldCore

struct ServerStatusPillButton: View {
    @Environment(AppState.self) private var appState
    @State private var showPopover = false

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(pillText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06))
            .clipShape(Capsule())
            .emeraldIridescentBorder(
                cornerRadius: 12,
                lineWidth: 1.4,
                isActive: isStatusActive,
                enabled: appState.settings.enableMetalShaders
            )
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            ServerStatusPopoverView()
        }
    }

    private var isStatusActive: Bool {
        if appState.isGenerating || appState.activeRelayJobStatusText != nil {
            return true
        }
        if appState.settings.syncConfig.hostRelayMode == .macMiniHost {
            return true
        }
        if case .minillmOnline(let status) = appState.telemetryState {
            return (status.scheduler?.slotsActive ?? 0) > 0
                || (status.state?.lowercased() != "idle" && status.state != nil)
        }
        return false
    }

    private var dotColor: Color {
        switch appState.telemetryState {
        case .unknown:
            return .secondary
        case .minillmOnline(let status):
            let active = (status.scheduler?.slotsActive ?? 0) > 0 || (status.state?.lowercased() != "idle" && status.state != nil)
            return active ? .orange : Color.emeraldAccent
        case .genericOnline, .onDeviceOnline:
            return Color.emeraldAccent
        case .offline:
            return .red
        }
    }

    private var pillText: String {
        switch appState.telemetryState {
        case .unknown:
            return "Checking..."
        case .minillmOnline(let status):
            let stateLabel = (status.state ?? "online").capitalized
            if let tps = status.latestDecodeTPS, tps > 0 {
                return "\(stateLabel) · \(String(format: "%.1f", tps)) tok/s"
            }
            return stateLabel
        case .genericOnline:
            return "Online"
        case .onDeviceOnline:
            return "On-Device"
        case .offline:
            return "Offline"
        }
    }
}

struct ServerStatusPopoverView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let profile = appState.effectiveProfile(for: appState.selectedConversation)

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name)
                        .font(.headline)
                    Text(profile.normalizedBaseURL)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await appState.pollTelemetryOnce() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh status")
            }

            Divider()

            switch appState.telemetryState {
            case .minillmOnline(let status):
                minillmDetailsView(status: status, profile: profile)

            case .onDeviceOnline(let modelName):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Apple On-Device Model Ready", systemImage: "sparkles")
                        .foregroundStyle(Color.emeraldAccent)
                        .font(.callout.weight(.medium))
                    Text("\(modelName) runs locally via Apple Intelligence with zero network calls and full MCP tool support.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .genericOnline(let modelCount):
                VStack(alignment: .leading, spacing: 6) {
                    Label("OpenAI-Compatible Server Online", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.emeraldAccent)
                        .font(.callout.weight(.medium))
                    Text("\(modelCount) model\(modelCount == 1 ? "" : "s") discovered via /v1/models.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .offline(let reason):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Server Unreachable", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.callout.weight(.medium))
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        SettingsLink {
                            Text("Endpoint Settings...")
                                .font(.caption)
                        }
                        if reason.localizedCaseInsensitiveContains("Local Network") {
                            Button("Open Local Network Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }

            case .unknown:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking server...")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    @ViewBuilder
    private func minillmDetailsView(status: MinillmStatus, profile: EndpointProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Loaded Model")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(status.displayModelName)
                    .font(.callout.monospaced())
                    .lineLimit(2)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                MetricTile(
                    label: "State",
                    value: (status.state ?? "idle").capitalized
                )
                MetricTile(
                    label: "Decode Speed",
                    value: status.latestDecodeTPS.map { String(format: "%.1f tok/s", $0) } ?? "—"
                )
                MetricTile(
                    label: "Context Window",
                    value: status.engine?.ctxSize.map { "\($0 / 1024)k" } ?? "—"
                )
                MetricTile(
                    label: "Prompt Cache Hit",
                    value: status.cache?.promptCacheHitRate.map { String(format: "%.1f%%", $0 * 100) } ?? "—"
                )
                MetricTile(
                    label: "Memory Footprint",
                    value: status.memory?.physFootprintGiB.map { String(format: "%.2f GiB", $0) } ?? "—"
                )
                MetricTile(
                    label: "Slots / Queue",
                    value: "\(status.scheduler?.slotsActive ?? 0)/\(status.scheduler?.slotsTotal ?? 1) (Q: \(status.scheduler?.queueLen ?? 0))"
                )
            }

            if let cls = status.cls {
                Divider()
                clsSectionView(cls)
            }

            if let recent = status.recentRequests?.first {
                Divider()
                HStack {
                    Text("Last Request")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(recent.promptTokens ?? 0) in · \(recent.decodedTokens ?? 0) out")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let webURL = EndpointURLNormalizer.statusWebURL(baseURL: profile.baseURL) {
                Divider()
                HStack {
                    Button {
                        NSWorkspace.shared.open(webURL)
                    } label: {
                        Label("Open Live /status Dashboard", systemImage: "safari")
                            .font(.caption)
                    }
                    .buttonStyle(.link)
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private func clsSectionView(_ cls: MinillmStatus.CLS) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Hybrid CLS-v2")
                    .font(.caption.weight(.semibold))
                if let mode = cls.mode, !mode.isEmpty {
                    Text(mode.uppercased())
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background((cls.isActive ? Color.emeraldAccent : Color.secondary).opacity(0.16))
                        .foregroundStyle(cls.isActive ? Color.emeraldAccent : .secondary)
                        .clipShape(Capsule())
                }
                Spacer()
                let neo = cls.neocortexMode ?? "off"
                let sal = cls.salienceMode ?? "hybrid"
                Text("\(neo) · \(sal)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                MetricTile(
                    label: "Active Sessions",
                    value: "\(cls.activeSessions ?? 0) (\(cls.totalCLSRequests ?? 0) req)"
                )
                MetricTile(
                    label: "Warm / Diff Hits",
                    value: "\(cls.warmHits ?? 0) warm · \(cls.diffUpdates ?? 0) diff"
                )
                MetricTile(
                    label: "Avg Noise Shed",
                    value: cls.avgNoiseShedRatio.map { String(format: "%.0f%%", $0 * 100.0) } ?? "—"
                )
                MetricTile(
                    label: "Register Size",
                    value: Self.formatByteCount(cls.totalRegisterBytes ?? 0)
                )
                MetricTile(
                    label: "Escalations / 422",
                    value: "\(cls.escalationsToStandardKV ?? 0) esc · \(cls.failClosedSpills ?? 0) spill"
                )
                if let threshold = cls.thresholdTokens {
                    MetricTile(
                        label: "Trigger / Hippo",
                        value: "\(threshold / 1024)k · \(cls.maxHippoTokens ?? 0)"
                    )
                }
            }
        }
    }

    private static func formatByteCount(_ bytes: Int) -> String {
        if bytes <= 0 { return "0 B" }
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024.0)
        }
        return String(format: "%.2f MB", Double(bytes) / (1024.0 * 1024.0))
    }
}

private struct MetricTile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold).monospacedDigit())
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}
