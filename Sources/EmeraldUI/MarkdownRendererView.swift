import SwiftUI

public struct MarkdownRendererView: View {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        let blocks = MarkdownBlockParser.parse(text)
        VStack(alignment: .leading, spacing: 12) {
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
                .lineSpacing(3.5)

        case .codeBlock(_, let language, let code):
            CodeBlockView(language: language, code: code)

        case .bulletList(_, let items):
            NativeBulletListCardView(items: items)

        case .checklist(_, let items):
            NativeChecklistCardView(items: items)

        case .orderedList(_, let items):
            NativeOrderedListCardView(items: items)

        case .blockquote(_, let content):
            NativeCalloutCardView(text: content)

        case .table(_, let headers, let alignments, let rows):
            NativeTableCardView(headers: headers, alignments: alignments, rows: rows)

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

// MARK: - Syntax Highlighted Code Block Card

public struct CodeBlockView: View {
    public let language: String
    public let code: String
    @State private var copied = false

    public init(language: String, code: String) {
        self.language = language
        self.code = code
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.caption2)
                        .foregroundStyle(Color.emeraldAccent)
                    Text(language.isEmpty ? "code" : language.lowercased())
                        .font(.caption.monospaced().weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    EmeraldClipboard.copy(code)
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
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.04))

            Divider().opacity(0.6)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(CodeSyntaxHighlighter.highlight(code: code, language: language))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.emeraldCodeBackground.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.04), radius: 5, y: 1)
    }
}

public enum CodeSyntaxHighlighter {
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

    public static func highlight(code: String, language: String) -> AttributedString {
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
