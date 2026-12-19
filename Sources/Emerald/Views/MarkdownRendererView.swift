import SwiftUI
import AppKit
import EmeraldCore

struct MarkdownRendererView: View {
    let text: String

    var body: some View {
        let blocks = MarkdownBlockParser.parse(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                blockView(block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(_, let level, let content):
            inlineMarkdownText(content)
                .font(headingFont(for: level))
                .fontWeight(.semibold)
                .padding(.top, level <= 2 ? 6 : 2)

        case .paragraph(_, let content):
            inlineMarkdownText(content)
                .font(.body)
                .lineSpacing(3)

        case .codeBlock(_, let language, let code):
            CodeBlockView(language: language, code: code)

        case .bulletList(_, let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .fontWeight(.bold)
                            .foregroundStyle(.secondary)
                        inlineMarkdownText(item)
                            .lineSpacing(2)
                    }
                }
            }
            .padding(.leading, 4)

        case .orderedList(_, let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(item.number).")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        inlineMarkdownText(item.text)
                            .lineSpacing(2)
                    }
                }
            }
            .padding(.leading, 4)

        case .blockquote(_, let content):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.accentColor.opacity(0.6))
                    .frame(width: 3)
                inlineMarkdownText(content)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
            .padding(.vertical, 2)

        case .table(_, let headers, let rows):
            MarkdownTableView(headers: headers, rows: rows)

        case .thematicBreak:
            Divider()
                .padding(.vertical, 4)
        }
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .title2
        case 2: return .title3
        case 3: return .headline
        default: return .subheadline
        }
    }

    private func inlineMarkdownText(_ source: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return Text(attributed)
        }
        return Text(source)
    }
}

// MARK: - Syntax Highlighted Code Block

struct CodeBlockView: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language.lowercased())
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(copied ? Color.emeraldAccent : .secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05))

            Divider()

            ScrollView(.horizontal, showsIndicators: true) {
                Text(CodeSyntaxHighlighter.highlight(code: code, language: language))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }
}

enum CodeSyntaxHighlighter {
    private static let commonKeywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "actor", "protocol", "extension",
        "import", "return", "if", "else", "guard", "switch", "case", "default", "for",
        "while", "in", "try", "catch", "throw", "throws", "async", "await", "public",
        "private", "internal", "static", "self", "nil", "true", "false", "init", "deinit",
        "def", "from", "as", "with", "yield", "lambda", "None", "True", "False", "pass",
        "const", "function", "export", "interface", "type", "new", "null", "undefined",
        "fn", "pub", "mut", "impl", "match", "use", "mod", "crate", "SELECT", "FROM",
        "WHERE", "INSERT", "UPDATE", "DELETE", "JOIN", "CREATE", "TABLE"
    ]

    static func highlight(code: String, language: String) -> AttributedString {
        var result = AttributedString(code)
        let nsCode = code as NSString
        let fullRange = NSRange(location: 0, length: nsCode.length)

        func applyColor(pattern: String, color: Color, options: NSRegularExpression.Options = []) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            for match in regex.matches(in: code, range: fullRange) {
                if let strRange = Range(match.range, in: code),
                   let attrStart = AttributedString.Index(strRange.lowerBound, within: result),
                   let attrEnd = AttributedString.Index(strRange.upperBound, within: result) {
                    result[attrStart..<attrEnd].foregroundColor = color
                }
            }
        }

        // Numbers
        applyColor(pattern: "\\b\\d+(?:\\.\\d+)?\\b", color: .orange)
        // Keywords
        let kwPattern = "\\b(" + commonKeywords.joined(separator: "|") + ")\\b"
        applyColor(pattern: kwPattern, color: .purple)
        // Strings (double & single quoted)
        applyColor(pattern: "\"(?:\\\\.|[^\"\\\\])*\"", color: .green)
        applyColor(pattern: "'(?:\\\\.|[^'\\\\])*'", color: .green)
        // Comments (// and # for non-C/Swift)
        applyColor(pattern: "//[^\\n]*", color: .secondary)
        let lang = language.lowercased()
        if lang == "python" || lang == "py" || lang == "bash" || lang == "sh" || lang == "zsh" || lang == "yaml" || lang == "toml" {
            applyColor(pattern: "#[^\\n]*", color: .secondary)
        }

        return result
    }
}

// MARK: - Markdown Table

struct MarkdownTableView: View {
    let headers: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { idx, header in
                        Text(header)
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(minWidth: 100, alignment: .leading)
                        if idx < headers.count - 1 {
                            Divider()
                        }
                    }
                }
                .background(Color.primary.opacity(0.06))

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    Divider()
                    HStack(spacing: 0) {
                        ForEach(0..<max(headers.count, row.count), id: \.self) { colIdx in
                            let cell = colIdx < row.count ? row[colIdx] : ""
                            Text(cell)
                                .font(.callout)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(minWidth: 100, alignment: .leading)
                            if colIdx < max(headers.count, row.count) - 1 {
                                Divider()
                            }
                        }
                    }
                    .background(rowIdx.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.02))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }
}
