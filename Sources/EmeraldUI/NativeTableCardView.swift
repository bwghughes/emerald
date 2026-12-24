import SwiftUI

// MARK: - Native SwiftUI Table & Metric Card Widget

public struct NativeTableCardView: View {
    public let headers: [String]
    public let alignments: [MarkdownColumnAlignment]
    public let rows: [[String]]

    public init(headers: [String], alignments: [MarkdownColumnAlignment], rows: [[String]]) {
        self.headers = headers
        self.alignments = alignments
        self.rows = rows
    }

    enum DisplayStyle: String, CaseIterable {
        case cards = "Cards"
        case table = "Table"
    }

    @State private var displayStyle: DisplayStyle = .table
    @State private var didInitializeStyle = false
    @State private var filterText: String = ""
    @State private var hoveredRowIndex: Int?
    @State private var copiedCSV = false

    private var colCount: Int {
        max(headers.count, rows.map(\.count).max() ?? 0)
    }

    /// Detects compact 2-column metric/summary tables (e.g. `| Metric | Amount |` with <= 8 rows)
    /// that shine as native Apple-style KPI stat cards.
    private var supportsMetricCards: Bool {
        guard headers.count == 2, rows.count >= 2, rows.count <= 8 else { return false }
        let numericOrShortCount = rows.filter { row in
            guard row.count >= 2 else { return false }
            let val = stripMarkdownBold(row[1])
            return val.count <= 28 && (isNumericOrCurrency(val) || val.contains("£") || val.contains("%") || val.contains("tok/s"))
        }.count
        return numericOrShortCount >= max(2, rows.count / 2)
    }

    private var filteredRows: [(offset: Int, row: [String])] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let indexed = Array(rows.enumerated().map { (offset: $0.offset, row: $0.element) })
        guard !q.isEmpty else { return indexed }
        return indexed.filter { entry in
            entry.row.contains { $0.lowercased().contains(q) }
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader

            Divider().opacity(0.6)

            if displayStyle == .cards && supportsMetricCards {
                metricCardsGrid
            } else {
                nativeGridTable
            }
        }
        .background(Color.emeraldCardBackground.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.05), radius: 6, y: 2)
        .onAppear {
            if !didInitializeStyle {
                displayStyle = supportsMetricCards ? .cards : .table
                didInitializeStyle = true
            }
        }
    }

    // MARK: - Card Header

    private var cardHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: displayStyle == .cards ? "square.grid.2x2.fill" : "tablecells")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.emeraldAccent)

            Text(headerCaption)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            if rows.count >= 6 && displayStyle == .table {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    TextField("Filter...", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .frame(width: 110)
                    if !filterText.isEmpty {
                        Button {
                            filterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
            }

            if supportsMetricCards {
                Picker("", selection: $displayStyle) {
                    ForEach(DisplayStyle.allCases, id: \.self) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 112)
            }

            Button {
                copyCSV()
            } label: {
                Label(copiedCSV ? "Copied CSV" : "Copy CSV", systemImage: copiedCSV ? "checkmark" : "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(copiedCSV ? Color.emeraldAccent : .secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.035))
        .emeraldLiquidSheen(cornerRadius: 0, intensity: 0.24)
    }

    private var headerCaption: String {
        let shown = filteredRows.count
        if !filterText.isEmpty {
            return "\(shown) of \(rows.count) rows"
        }
        return "\(rows.count) row\(rows.count == 1 ? "" : "s") · \(colCount) col\(colCount == 1 ? "" : "s")"
    }

    // MARK: - KPI Metric Cards Grid (for 2-column summary tables)

    private var metricCardsGrid: some View {
        let columns = [
            GridItem(.adaptive(minimum: 165, maximum: 260), spacing: 10)
        ]

        return LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let rawLabel = row.indices.contains(0) ? row[0] : ""
                let rawValue = row.indices.contains(1) ? row[1] : ""
                let cleanLabel = stripMarkdownBold(rawLabel)
                let cleanValue = stripMarkdownBold(rawValue)
                let isEmphasized = isHighlightedRow(row)
                let valueColor = semanticValueColor(for: cleanValue, label: cleanLabel, emphasized: isEmphasized)

                VStack(alignment: .leading, spacing: 5) {
                    Text(cleanLabel)
                        .font(.caption.weight(isEmphasized ? .semibold : .medium))
                        .foregroundStyle(isEmphasized ? .primary : .secondary)
                        .lineLimit(2)

                    Text(cleanValue)
                        .font(.system(isEmphasized ? .title3 : .headline, design: .rounded).weight(.semibold).monospacedDigit())
                        .foregroundStyle(valueColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    isEmphasized
                        ? valueColor.opacity(0.09)
                        : Color.primary.opacity(0.03)
                )
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .emeraldLiquidSheen(cornerRadius: 9, intensity: isEmphasized ? 0.34 : 0.18)
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            isEmphasized ? valueColor.opacity(0.28) : Color.primary.opacity(0.07),
                            lineWidth: 1
                        )
                )
            }
        }
        .padding(12)
    }

    // MARK: - Native SwiftUI Grid Table (Pixel-Aligned Columns)

    private var nativeGridTable: some View {
        let colAlignments = resolvedColumnAlignments()

        return ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                // Header Row
                GridRow {
                    ForEach(0..<colCount, id: \.self) { colIdx in
                        let title = colIdx < headers.count ? stripMarkdownBold(headers[colIdx]) : ""
                        let align = colAlignments[colIdx]
                        Text(title.uppercased())
                            .font(.caption2.weight(.semibold))
                            .tracking(0.4)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: swiftUIAlignment(align))
                    }
                }
                .background(Color.primary.opacity(0.04))

                // Data Rows
                ForEach(filteredRows, id: \.offset) { item in
                    let rowIdx = item.offset
                    let row = item.row
                    let isTotal = isHighlightedRow(row)
                    let isHovered = hoveredRowIndex == rowIdx

                    Divider()
                        .gridCellUnsizedAxes(.horizontal)
                        .opacity(isTotal ? 0.9 : 0.45)

                    GridRow {
                        ForEach(0..<colCount, id: \.self) { colIdx in
                            let rawCell = colIdx < row.count ? row[colIdx] : ""
                            let align = colAlignments[colIdx]
                            tableCellView(
                                rawCell: rawCell,
                                colIndex: colIdx,
                                alignment: align,
                                isTotalRow: isTotal
                            )
                        }
                    }
                    .background(rowBackground(index: rowIdx, isTotal: isTotal, isHovered: isHovered))
                    .onHover { hovering in
                        hoveredRowIndex = hovering ? rowIdx : (hoveredRowIndex == rowIdx ? nil : hoveredRowIndex)
                    }
                }
            }
            .frame(minWidth: 360)
        }
    }

    @ViewBuilder
    private func tableCellView(
        rawCell: String,
        colIndex: Int,
        alignment: MarkdownColumnAlignment,
        isTotalRow: Bool
    ) -> some View {
        let clean = stripMarkdownBold(rawCell)

        Group {
            if let badge = StatusBadgeStyle.match(clean) {
                Text(badge.label)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(badge.color.opacity(0.14))
                    .foregroundStyle(badge.color)
                    .clipShape(Capsule())
            } else if isNumericOrCurrency(clean) {
                Text(clean)
                    .font(.callout.monospacedDigit().weight(isTotalRow || rawCell.contains("**") ? .semibold : .regular))
                    .foregroundStyle(semanticValueColor(for: clean, label: "", emphasized: isTotalRow))
            } else {
                inlineMarkdownCell(rawCell)
                    .font(.callout.weight(isTotalRow ? .semibold : .regular))
                    .foregroundStyle(colIndex == 0 ? Color.primary : Color.primary.opacity(0.9))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: swiftUIAlignment(alignment))
    }

    // MARK: - Helpers

    private func resolvedColumnAlignments() -> [MarkdownColumnAlignment] {
        (0..<colCount).map { idx in
            if idx < alignments.count && alignments[idx] != .leading {
                return alignments[idx]
            }
            // Auto-right-align columns where most non-empty cells are numeric/currency
            let samples = rows.compactMap { idx < $0.count ? stripMarkdownBold($0[idx]) : nil }
                .filter { !$0.isEmpty && $0 != "—" && $0 != "-" }
            guard !samples.isEmpty else { return .leading }
            let numericCount = samples.filter(isNumericOrCurrency).count
            if Double(numericCount) / Double(samples.count) >= 0.7 {
                return .trailing
            }
            return .leading
        }
    }

    private func swiftUIAlignment(_ align: MarkdownColumnAlignment) -> Alignment {
        switch align {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func rowBackground(index: Int, isTotal: Bool, isHovered: Bool) -> Color {
        if isHovered {
            return Color.emeraldAccent.opacity(0.08)
        }
        if isTotal {
            return Color.emeraldAccent.opacity(0.06)
        }
        return index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.02)
    }

    private func isHighlightedRow(_ row: [String]) -> Bool {
        guard let first = row.first else { return false }
        let lower = stripMarkdownBold(first).lowercased()
        if first.trimmingCharacters(in: .whitespaces).hasPrefix("**") && first.trimmingCharacters(in: .whitespaces).hasSuffix("**") {
            return true
        }
        return lower.hasPrefix("total") || lower.hasPrefix("base forecast") || lower.hasPrefix("worst-case") || lower.hasPrefix("net ")
    }

    private func stripMarkdownBold(_ s: String) -> String {
        s.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isNumericOrCurrency(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "0123456789.,+-£$€% ")
        if t.unicodeScalars.allSatisfy({ allowed.contains($0) }) && t.rangeOfCharacter(from: .decimalDigits) != nil {
            return true
        }
        if t.hasSuffix(" tok/s") || t.hasSuffix(" ms") || t.hasSuffix(" GiB") || t.hasSuffix(" tok") {
            return true
        }
        return false
    }

    private func semanticValueColor(for value: String, label: String, emphasized: Bool) -> Color {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let l = label.lowercased()
        if v.hasPrefix("-£") || v.hasPrefix("-$") || v.hasPrefix("-€") || v.hasPrefix("£-") {
            return .red
        }
        if v.hasPrefix("+£") || v.hasPrefix("+$") || v.hasPrefix("+€") {
            return Color.emeraldAccent
        }
        if emphasized && (l.contains("short") || l.contains("downside") || l.contains("arrears")) {
            return v.contains("-") ? .red : .primary
        }
        if emphasized && (l.contains("total") || l.contains("base") || l.contains("balance") || l.contains("spare")) {
            return Color.emeraldAccent
        }
        return .primary
    }

    private func inlineMarkdownCell(_ source: String) -> Text {
        if let attr = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(source)
    }

    private func copyCSV() {
        func escapeCSV(_ cell: String) -> String {
            let clean = stripMarkdownBold(cell)
            if clean.contains(",") || clean.contains("\"") || clean.contains("\n") {
                return "\"" + clean.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return clean
        }
        var lines: [String] = []
        lines.append(headers.map(escapeCSV).joined(separator: ","))
        for item in filteredRows {
            lines.append(item.row.map(escapeCSV).joined(separator: ","))
        }
        EmeraldClipboard.copy(lines.joined(separator: "\n"))
        copiedCSV = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedCSV = false
        }
    }
}

// MARK: - Semantic Status Badge Matcher

public struct StatusBadgeStyle: Sendable {
    public let label: String
    public let color: Color

    public static func match(_ raw: String) -> StatusBadgeStyle? {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch upper {
        case "RETRYING":
            return StatusBadgeStyle(label: "RETRYING", color: .orange)
        case "DECLINED", "FAILED", "ERROR", "CANCELLED":
            return StatusBadgeStyle(label: upper, color: .red)
        case "UPCOMING", "PENDING", "SCHEDULED":
            return StatusBadgeStyle(label: upper, color: .blue)
        case "SETTLED", "LIVE", "ACTIVE", "OK", "DONE", "CONNECTED", "COMPLETED":
            return StatusBadgeStyle(label: upper, color: Color.emeraldAccent)
        case "PAUSED", "DISCONNECTED", "REVERSED", "REFUNDED":
            return StatusBadgeStyle(label: upper, color: .secondary)
        default:
            return nil
        }
    }
}
