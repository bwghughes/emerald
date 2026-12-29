import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EmeraldCore

struct MainView: View {
    @Environment(AppState.self) private var appState

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showInspector = false
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(isSearchFocused: $isSearchFocused)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            ChatView()
                .inspector(isPresented: $showInspector) {
                    ChatInspectorView()
                        .inspectorColumnWidth(min: 250, ideal: 290, max: 360)
                }
        }
        .navigationTitle(appState.selectedConversation?.title ?? "Emerald")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    _ = appState.createNewConversation()
                } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                }
                .help("New Chat (⌘N)")
            }

            ToolbarItem(placement: .principal) {
                EndpointAndModelPicker()
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if appState.settings.showServerStatusPill {
                    ServerStatusPillButton()
                }

                Menu {
                    Button {
                        exportSelected(markdown: true)
                    } label: {
                        Label("Export as Markdown...", systemImage: "doc.richtext")
                    }
                    Button {
                        exportSelected(markdown: false)
                    } label: {
                        Label("Export as JSON...", systemImage: "curlybraces")
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(appState.selectedConversation == nil)
                .help("Export Conversation")

                Button {
                    withAnimation {
                        showInspector.toggle()
                    }
                } label: {
                    Label("Chat Options", systemImage: "sidebar.right")
                }
                .help("Toggle Chat Inspector (System Prompt, Parameters, MCP)")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .emeraldFocusSearch)) { _ in
            isSearchFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .emeraldToggleInspector)) { _ in
            withAnimation {
                showInspector.toggle()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .emeraldExportMarkdown)) { _ in
            exportSelected(markdown: true)
        }
        .sheet(isPresented: Binding(
            get: { appState.botSettingsSheetTargetID != nil },
            set: { if !$0 { appState.botSettingsSheetTargetID = nil } }
        )) {
            if let targetID = appState.botSettingsSheetTargetID {
                BotSettingsSheet(botID: targetID)
                    .environment(appState)
            }
        }
        .sheet(isPresented: Binding(
            get: { appState.showSchedulesSheet },
            set: { appState.showSchedulesSheet = $0 }
        )) {
            SchedulesSheet()
                .environment(appState)
        }
    }

    private func exportSelected(markdown: Bool) {
        guard let conv = appState.selectedConversation else { return }
        let panel = NSSavePanel()
        let safeTitle = conv.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        if markdown {
            panel.nameFieldStringValue = "\(safeTitle).md"
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        } else {
            panel.nameFieldStringValue = "\(safeTitle).json"
            panel.allowedContentTypes = [.json]
        }
        if panel.runModal() == .OK, let url = panel.url {
            let text = markdown ? conv.exportMarkdown() : appState.exportConversationJSON(conv)
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

private struct EndpointAndModelPicker: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let activeProfile = appState.effectiveProfile(for: appState.selectedConversation)
        let fallback = appState.fallbackProfile(for: appState.selectedConversation)
        let currentModel = appState.effectiveModel(for: appState.selectedConversation)
        let isBotPinned = appState.activeBot.preferredProfileID != nil

        Menu {
            Section(isBotPinned ? "\(appState.activeBot.name) Primary Endpoint" : "Endpoint Profiles") {
                ForEach(appState.settings.endpointProfiles) { profile in
                    Button {
                        appState.selectActiveProfile(id: profile.id)
                    } label: {
                        HStack {
                            Text("\(profile.name) (\(profile.providerKind.shortBadge))")
                            if profile.id == activeProfile.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            if let fallback {
                Section("Failover Backup") {
                    Label("Auto-failover → \(fallback.name)", systemImage: "arrow.triangle.branch")
                }
            }

            if !activeProfile.isOnDevice && !activeProfile.availableModels.isEmpty {
                Section("Models on \(activeProfile.name)") {
                    ForEach(activeProfile.availableModels, id: \.self) { model in
                        Button {
                            appState.selectModelForActiveProfile(model)
                        } label: {
                            HStack {
                                Text(model.replacingOccurrences(of: ".gguf", with: ""))
                                if model == currentModel {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            Divider()

            Button {
                Task {
                    await appState.pollTelemetryOnce()
                    await appState.refreshModelsForActiveProfile(silent: false)
                }
            } label: {
                Label(
                    activeProfile.isOnDevice ? "Check On-Device Model Availability" : "Refresh Models",
                    systemImage: "arrow.clockwise"
                )
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: profileIcon(for: activeProfile))
                    .font(.caption)
                    .foregroundStyle(Color.emeraldAccent)
                Text(activeProfile.isOnDevice ? "Apple On-Device" : toolbarModelName(currentModel))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 170)
                if fallback != nil {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.caption2)
                        .foregroundStyle(Color.emeraldAccent)
                        .help("Automatic failover enabled")
                }
            }
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .help("\(activeProfile.name) · \(currentModel)")
    }

    private func toolbarModelName(_ model: String) -> String {
        // Keep shard numbers in the picker, out of the compact toolbar label.
        model.replacingOccurrences(of: #"(-[0-9]{5}-of-[0-9]{5})?\.gguf$"#, with: "", options: .regularExpression)
    }

    private func profileIcon(for profile: EndpointProfile) -> String {
        switch profile.providerKind {
        case .appleFoundationModel: return "sparkles"
        case .anthropic: return "bolt.fill"
        case .openAICompatible: return profile.pollMinillmStatus ? "cpu" : "cloud.fill"
        }
    }
}
