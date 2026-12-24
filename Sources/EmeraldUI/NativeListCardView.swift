import SwiftUI

// MARK: - Native Inset-Grouped Bullet List Card

public struct NativeBulletListCardView: View {
    public let items: [String]
    @State private var hoveredIndex: Int?
    @State private var copied = false

    public init(items: [String]) {
        self.items = items
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                if idx > 0 {
                    Divider()
                        .padding(.leading, 32)
                        .opacity(0.5)
                }

                let parsed = ParsedListRow.parse(item)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Circle()
                        .fill(parsed.accentColor)
                        .frame(width: 6, height: 6)
                        .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 2 }

                    if let key = parsed.keyTitle, let rest = parsed.valueBody {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                inlineMarkdown(key)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.primary)

                                if let pill = parsed.trailingBadge {
                                    Spacer(minLength: 8)
                                    Text(pill.text)
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(pill.color.opacity(0.13))
                                        .foregroundStyle(pill.color)
                                        .clipShape(Capsule())
                                }
                            }
                            if !rest.isEmpty {
                                inlineMarkdown(rest)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineSpacing(2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        inlineMarkdown(item)
                            .font(.callout)
                            .lineSpacing(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(hoveredIndex == idx ? Color.emeraldAccent.opacity(0.05) : Color.clear)
                .onHover { hovering in
                    hoveredIndex = hovering ? idx : (hoveredIndex == idx ? nil : hoveredIndex)
                }
            }
        }
        .background(Color.emeraldCardBackground.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
    }

    private func inlineMarkdown(_ source: String) -> Text {
        if let attr = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(source)
    }
}

// MARK: - Native Numbered Step / Ordered List Card

public struct NativeOrderedListCardView: View {
    public let items: [OrderedListItem]
    @State private var hoveredIndex: Int?

    public init(items: [OrderedListItem]) {
        self.items = items
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                if idx > 0 {
                    Divider()
                        .padding(.leading, 42)
                        .opacity(0.5)
                }

                HStack(alignment: .top, spacing: 11) {
                    ZStack {
                        Circle()
                            .fill(Color.emeraldAccent.opacity(0.15))
                            .frame(width: 22, height: 22)
                        Text("\(item.number)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(Color.emeraldAccent)
                    }
                    .padding(.top, 1)

                    inlineMarkdown(item.text)
                        .font(.callout)
                        .lineSpacing(2.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(hoveredIndex == idx ? Color.emeraldAccent.opacity(0.05) : Color.clear)
                .onHover { hovering in
                    hoveredIndex = hovering ? idx : (hoveredIndex == idx ? nil : hoveredIndex)
                }
            }
        }
        .background(Color.emeraldCardBackground.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
    }

    private func inlineMarkdown(_ source: String) -> Text {
        if let attr = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(source)
    }
}

// MARK: - Native Checklist Card (- [ ] / - [x])

public struct NativeChecklistCardView: View {
    public let items: [ChecklistItem]

    public init(items: [ChecklistItem]) {
        self.items = items
    }

    private var completedCount: Int {
        items.filter(\.isChecked).count
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "checklist")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.emeraldAccent)
                Text("Checklist")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(completedCount)/\(items.count) done")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.emeraldAccent.opacity(0.14))
                    .foregroundStyle(Color.emeraldAccent)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.035))
            .emeraldLiquidSheen(cornerRadius: 0, intensity: 0.22)

            Divider().opacity(0.55)

            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                if idx > 0 {
                    Divider()
                        .padding(.leading, 36)
                        .opacity(0.45)
                }

                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.callout)
                        .foregroundStyle(item.isChecked ? Color.emeraldAccent : .secondary)

                    inlineMarkdown(item.text)
                        .font(.callout)
                        .strikethrough(item.isChecked, color: .secondary)
                        .foregroundStyle(item.isChecked ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .background(Color.emeraldCardBackground.opacity(0.8))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    private func inlineMarkdown(_ source: String) -> Text {
        if let attr = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(source)
    }
}

// MARK: - Native Callout Card (Blockquotes)

public struct NativeCalloutCardView: View {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    private var style: (icon: String, tint: Color, label: String?) {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("advice:") || lower.contains("top up") || lower.contains("tip:") {
            return ("lightbulb.fill", Color.emeraldAccent, nil)
        }
        if lower.contains("warning:") || lower.contains("alert:") || lower.contains("caution:") || lower.contains("retrying") {
            return ("exclamationmark.triangle.fill", .orange, nil)
        }
        if lower.contains("error:") || lower.contains("declined") || lower.contains("shortfall") {
            return ("exclamationmark.octagon.fill", .red, nil)
        }
        if lower.contains("note:") || lower.contains("info:") {
            return ("info.circle.fill", .blue, nil)
        }
        return ("quote.opening", Color.emeraldAccent, nil)
    }

    public var body: some View {
        let st = style
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: st.icon)
                .font(.callout.weight(.semibold))
                .foregroundStyle(st.tint)
                .padding(.top, 2)

            inlineMarkdown(text)
                .font(.callout)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(st.tint.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .emeraldLiquidSheen(cornerRadius: 10, intensity: 0.22)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(st.tint.opacity(0.24), lineWidth: 1)
        )
    }

    private func inlineMarkdown(_ source: String) -> Text {
        if let attr = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(source)
    }
}

// MARK: - Smart List Row Parser

private struct ParsedListRow {
    struct TrailingBadge {
        let text: String
        let color: Color
    }

    let keyTitle: String?
    let valueBody: String?
    let trailingBadge: TrailingBadge?
    let accentColor: Color

    static func parse(_ raw: String) -> ParsedListRow {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Pattern: `**Key**: Value`
        if trimmed.hasPrefix("**"),
           let closeBold = trimmed.range(of: "**:", range: trimmed.index(trimmed.startIndex, offsetBy: 2)..<trimmed.endIndex) {
            let key = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<closeBold.lowerBound])
            let rest = String(trimmed[closeBold.upperBound...]).trimmingCharacters(in: .whitespaces)

            // If `rest` is a clean standalone currency/short metric, promote it to a right-aligned pill!
            if isShortAmountOrMetric(rest) {
                let badgeColor = amountColor(rest)
                return ParsedListRow(
                    keyTitle: key,
                    valueBody: "",
                    trailingBadge: TrailingBadge(text: rest, color: badgeColor),
                    accentColor: badgeColor
                )
            }

            // If `rest` starts with a currency amount followed by detail (e.g. `£72.96 · 2 payments`), extract badge!
            if let (amt, remainder) = extractLeadingAmount(from: rest) {
                let badgeColor = amountColor(amt)
                return ParsedListRow(
                    keyTitle: key,
                    valueBody: remainder,
                    trailingBadge: TrailingBadge(text: amt, color: badgeColor),
                    accentColor: badgeColor
                )
            }

            return ParsedListRow(
                keyTitle: key,
                valueBody: rest,
                trailingBadge: nil,
                accentColor: statusDotColor(in: trimmed)
            )
        }

        return ParsedListRow(
            keyTitle: nil,
            valueBody: nil,
            trailingBadge: nil,
            accentColor: statusDotColor(in: trimmed)
        )
    }

    private static func isShortAmountOrMetric(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 20 else { return false }
        let hasCurrency = t.hasPrefix("£") || t.hasPrefix("-£") || t.hasPrefix("+£") || t.hasPrefix("$") || t.hasPrefix("-$")
        return hasCurrency && !t.contains(" ")
    }

    private static func extractLeadingAmount(from s: String) -> (String, String)? {
        let pattern = "^([+-]?£[0-9,]+(?:\\.[0-9]{2})?)\\s*(?:[·—–-]\\s*|\\()?"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let amtRange = Range(match.range(at: 1), in: s) else {
            return nil
        }
        let amount = String(s[amtRange])
        var tail = String(s[amtRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        for sep in ["·", "—", "–", "-"] {
            if tail.hasPrefix(sep) {
                tail = String(tail.dropFirst(sep.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        return (amount, tail)
    }

    private static func amountColor(_ amount: String) -> Color {
        if amount.hasPrefix("-") { return .red }
        return Color.emeraldAccent
    }

    private static func statusDotColor(in text: String) -> Color {
        let upper = text.uppercased()
        if upper.contains("RETRYING") { return .orange }
        if upper.contains("DECLINED") || upper.contains("ARREARS") || upper.contains("CANCELLED") { return .red }
        return Color.emeraldAccent.opacity(0.75)
    }
}
