import Foundation

// MARK: - Base64URL & MIME Helpers

public enum GmailMIME {
    /// Decodes RFC 4648 base64url strings returned by Gmail API payloads.
    public static func decodeBase64URL(_ input: String) -> Data? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    /// Encodes raw bytes to unpadded RFC 4648 base64url strings required by Gmail API `raw` fields.
    public static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Strips basic HTML tags and decodes common entities into readable plain text.
    public static func stripHTML(_ html: String) -> String {
        var s = html
        // Remove <style> and <script> blocks
        s = s.replacingOccurrences(of: "(?is)<(style|script)[^>]*>.*?</\\1>", with: " ", options: .regularExpression)
        // Line breaks for block elements
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|li|tr|h[1-6])>", with: "\n", options: .regularExpression)
        // Strip remaining tags
        s = s.replacingOccurrences(of: "(?s)<[^>]+>", with: "", options: .regularExpression)
        // Decode common HTML entities
        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&pound;", "£"),
            ("&euro;", "€"),
            ("&mdash;", "—"),
            ("&ndash;", "–")
        ]
        for (k, v) in entities {
            s = s.replacingOccurrences(of: k, with: v)
        }
        // Collapse excessive blank lines
        s = s.replacingOccurrences(of: "\\r\\n", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "[ \\t]+\\n", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Composes a clean RFC 2822 email message and returns its base64url representation for Gmail API.
    public static func buildRawMessageBase64URL(
        to: String,
        subject: String,
        body: String,
        cc: String? = nil,
        bcc: String? = nil,
        inReplyTo: String? = nil,
        references: String? = nil
    ) -> String {
        var lines: [String] = []
        lines.append("To: \(sanitizeHeaderValue(to))")
        if let cc = cc?.trimmingCharacters(in: .whitespacesAndNewlines), !cc.isEmpty {
            lines.append("Cc: \(sanitizeHeaderValue(cc))")
        }
        if let bcc = bcc?.trimmingCharacters(in: .whitespacesAndNewlines), !bcc.isEmpty {
            lines.append("Bcc: \(sanitizeHeaderValue(bcc))")
        }
        lines.append("Subject: \(encodeHeaderIfNeeded(subject))")
        if let reply = inReplyTo?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty {
            lines.append("In-Reply-To: \(sanitizeHeaderValue(reply))")
        }
        if let refs = references?.trimmingCharacters(in: .whitespacesAndNewlines), !refs.isEmpty {
            lines.append("References: \(sanitizeHeaderValue(refs))")
        }
        lines.append("MIME-Version: 1.0")
        lines.append("Content-Type: text/plain; charset=\"UTF-8\"")
        lines.append("Content-Transfer-Encoding: 8bit")
        lines.append("")
        let normalizedBody = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
        lines.append(normalizedBody)

        let raw = lines.joined(separator: "\r\n")
        return encodeBase64URL(Data(raw.utf8))
    }

    private static func sanitizeHeaderValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func encodeHeaderIfNeeded(_ value: String) -> String {
        let clean = sanitizeHeaderValue(value)
        if clean.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) {
            return clean
        }
        let encoded = Data(clean.utf8).base64EncodedString()
        return "=?UTF-8?B?\(encoded)?="
    }
}
