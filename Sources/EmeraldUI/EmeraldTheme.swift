import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - Cross-Platform EmeraldUI Theme & Surface Helpers

public extension Color {
    static let emeraldAccent: Color = {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.22, green: 0.83, blue: 0.64, alpha: 1)
                : NSColor(srgbRed: 0, green: 0.46, blue: 0.34, alpha: 1)
        })
        #elseif canImport(UIKit)
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.22, green: 0.83, blue: 0.64, alpha: 1)
                : UIColor(red: 0, green: 0.46, blue: 0.34, alpha: 1)
        })
        #else
        Color.accentColor
        #endif
    }()

    static var emeraldCardBackground: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #elseif canImport(UIKit)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color.primary.opacity(0.05)
        #endif
    }

    static var emeraldCodeBackground: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #elseif canImport(UIKit)
        Color(uiColor: .tertiarySystemGroupedBackground)
        #else
        Color.primary.opacity(0.06)
        #endif
    }
}

public enum EmeraldClipboard {
    public static func copy(_ string: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = string
        #endif
    }
}

// MARK: - Reusable Collapsible Thinking Card

public struct ThinkingDisclosureView: View {
    public let reasoning: String
    public let isStreaming: Bool
    public let expandedByDefault: Bool

    @State private var isExpanded: Bool = false
    @State private var didInitialize = false

    public init(reasoning: String, isStreaming: Bool, expandedByDefault: Bool = false) {
        self.reasoning = reasoning
        self.isStreaming = isStreaming
        self.expandedByDefault = expandedByDefault
    }

    public var body: some View {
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
                    Text(isStreaming ? "Thinking…" : "Thinking")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if isStreaming {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Spacer()
                }
                .padding(.horizontal, isExpanded ? 10 : 0)
                .padding(.vertical, 8)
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
        .background(isExpanded ? Color.primary.opacity(0.045) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        .onAppear {
            if !didInitialize {
                isExpanded = expandedByDefault
                didInitialize = true
            }
        }
    }
}

// MARK: - Reusable Banking Summary Banner

public struct EmeraldBankingSummaryBanner: View {
    public let headline: String
    public let adviceLine: String

    public init(headline: String, adviceLine: String) {
        self.headline = headline
        self.adviceLine = adviceLine
    }

    private var isShortfall: Bool {
        headline.lowercased().contains("short") || adviceLine.lowercased().contains("top up")
    }

    public var body: some View {
        let accent: Color = isShortfall ? .orange : Color.emeraldAccent
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isShortfall ? "exclamationmark.triangle.fill" : "sterlingsign.circle.fill")
                .font(.callout)
                .foregroundStyle(accent)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(headline)
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                if !adviceLine.isEmpty {
                    Text(adviceLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(accent.opacity(0.06))
        .emeraldLiquidSheen(cornerRadius: 0, intensity: isShortfall ? 0.18 : 0.30)
    }
}
