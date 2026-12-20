import Foundation
import FoundationModels
import GmailEngine
import MCP

// MARK: - Shared Server Context

public struct GmailMCPContext: Sendable {
    public let registry: GmailAccountRegistry

    public init(registry: GmailAccountRegistry) {
        self.registry = registry
    }

    /// Parses the optional bot-enforced `_allowed_account_ids` CSV string injected by Emerald.
    public static func parseAllowedIDs(_ raw: String?) -> Set<UUID>? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let ids = raw
            .split(separator: ",")
            .compactMap { UUID(uuidString: String($0).trimmingCharacters(in: .whitespacesAndNewlines)) }
        return ids.isEmpty ? nil : Set(ids)
    }

    public static func encodeJSON<T: Encodable>(_ value: T) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

// MARK: - Structured Generable Report Output

/// Structured `FoundationModels.Generable` report returned by Gmail MCP tools.
/// Swift MCP SDK 1.0 exports both `structuredContent` and readable text fallback automatically.
@available(macOS 26.0, *)
public struct GmailToolReport: FoundationModels.Generable, Sendable {
    public var headline: String
    public var summaryMarkdown: String
    public var jsonPayload: String

    public init(headline: String, summaryMarkdown: String, jsonPayload: String) {
        self.headline = headline
        self.summaryMarkdown = summaryMarkdown
        self.jsonPayload = jsonPayload
    }

    public static var generationSchema: GenerationSchema {
        GenerationSchema(
            type: Self.self,
            description: "Structured Gmail MCP tool report with headline, clean Markdown tables/details, and JSON payload.",
            properties: [
                GenerationSchema.Property(name: "headline", description: "One-line summary headline", type: String.self),
                GenerationSchema.Property(name: "summaryMarkdown", description: "Formatted Markdown summary", type: String.self),
                GenerationSchema.Property(name: "jsonPayload", description: "Structured JSON data", type: String.self)
            ]
        )
    }

    public init(_ content: GeneratedContent) throws {
        self.headline = try content.value(String.self, forProperty: "headline")
        self.summaryMarkdown = try content.value(String.self, forProperty: "summaryMarkdown")
        self.jsonPayload = try content.value(String.self, forProperty: "jsonPayload")
    }

    public var generatedContent: GeneratedContent {
        GeneratedContent(properties: [
            "headline": headline,
            "summaryMarkdown": summaryMarkdown,
            "jsonPayload": jsonPayload
        ])
    }
}

// MARK: - Helper to safely read optional String/Int/Bool properties from GeneratedContent

@available(macOS 26.0, *)
private func optString(_ content: GeneratedContent, _ key: String) -> String? {
    guard let val = try? content.value(String.self, forProperty: key) else {
        return nil
    }
    let s = val.trimmingCharacters(in: .whitespacesAndNewlines)
    return s.isEmpty ? nil : s
}

@available(macOS 26.0, *)
private func optInt(_ content: GeneratedContent, _ key: String) -> Int? {
    try? content.value(Int.self, forProperty: key)
}

@available(macOS 26.0, *)
private func parseCSVList(_ raw: String?) -> [String] {
    guard let raw else { return [] }
    return raw
        .split(separator: ",")
        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}

private func escapeMD(_ text: String) -> String {
    text
        .replacingOccurrences(of: "|", with: "\\|")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
}

// MARK: - Tool 1: list_gmail_accounts

@available(macOS 26.0, *)
public struct ListGmailAccountsTool: FoundationModels.Tool {
    public let name = "list_gmail_accounts"
    public let description = "List all connected Google Mail accounts (Personal Gmail & Google Workspace) available to this bot, including account label, email address, type, access mode, and inbox unread count."

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var allowedAccountIDs: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for list_gmail_accounts",
                properties: [
                    GenerationSchema.Property(
                        name: "_allowed_account_ids",
                        description: "Internal bot-enforced account scope filter (managed automatically by Emerald).",
                        type: String?.self
                    )
                ]
            )
        }

        public init(allowedAccountIDs: String? = nil) {
            self.allowedAccountIDs = allowedAccountIDs
        }

        public init(_ content: GeneratedContent) throws {
            self.allowedAccountIDs = optString(content, "_allowed_account_ids")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: ["_allowed_account_ids": allowedAccountIDs])
        }
    }

    private let ctx: GmailMCPContext
    public init(ctx: GmailMCPContext) { self.ctx = ctx }

    public func call(arguments: Arguments) async throws -> GmailToolReport {
        let allowed = GmailMCPContext.parseAllowedIDs(arguments.allowedAccountIDs)
        let clients = await ctx.registry.authorizedClients(allowedAccountIDs: allowed)

        struct Row: Encodable {
            let id: String
            let label: String
            let email: String
            let accountType: String
            let hostedDomain: String
            let accessMode: String
            let inboxUnread: Int?
        }

        var rows: [Row] = []
        for client in clients {
            let unread = (try? await client.fetchLabelDetail(id: "INBOX"))?.messagesUnread
            rows.append(Row(
                id: client.config.id.uuidString,
                label: client.config.label,
                email: client.config.emailAddress,
                accountType: client.config.accountType.displayName,
                hostedDomain: client.config.hostedDomain,
                accessMode: client.config.accessMode.shortLabel,
                inboxUnread: unread
            ))
        }

        if rows.isEmpty {
            return GmailToolReport(
                headline: "No Gmail accounts authorized for this bot",
                summaryMarkdown: "No Gmail accounts are currently connected or enabled for this bot. Open **Settings → Email (Gmail)** to add a Personal or Google Workspace account, or enable Gmail access in this bot's settings.",
                jsonPayload: "[]"
            )
        }

        var md = "| Account | Email | Type | Access | Unread |\n|---|---|---|---|---:|\n"
        for r in rows {
            let unreadText = r.inboxUnread.map(String.init) ?? "—"
            md += "| \(escapeMD(r.label)) | \(escapeMD(r.email)) | \(escapeMD(r.accountType)) | \(escapeMD(r.accessMode)) | \(unreadText) |\n"
        }

        return GmailToolReport(
            headline: "\(rows.count) Gmail account\(rows.count == 1 ? "" : "s") connected",
            summaryMarkdown: md,
            jsonPayload: GmailMCPContext.encodeJSON(rows)
        )
    }
}

// MARK: - Tool 2: check_gmail_connection

@available(macOS 26.0, *)
public struct CheckGmailConnectionTool: FoundationModels.Tool {
    public let name = "check_gmail_connection"
    public let description = "Verify live Google OAuth & Gmail API connectivity for a specific account (or all connected accounts) and return mailbox totals."

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var account: String?
        public var allowedAccountIDs: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for check_gmail_connection",
                properties: [
                    GenerationSchema.Property(name: "account", description: "Optional account label, email, 'workspace', 'personal', or 'all'.", type: String?.self),
                    GenerationSchema.Property(name: "_allowed_account_ids", description: "Internal bot scope filter.", type: String?.self)
                ]
            )
        }

        public init(account: String? = nil, allowedAccountIDs: String? = nil) {
            self.account = account
            self.allowedAccountIDs = allowedAccountIDs
        }

        public init(_ content: GeneratedContent) throws {
            self.account = optString(content, "account")
            self.allowedAccountIDs = optString(content, "_allowed_account_ids")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "account": account,
                "_allowed_account_ids": allowedAccountIDs
            ])
        }
    }

    private let ctx: GmailMCPContext
    public init(ctx: GmailMCPContext) { self.ctx = ctx }

    public func call(arguments: Arguments) async throws -> GmailToolReport {
        let allowed = GmailMCPContext.parseAllowedIDs(arguments.allowedAccountIDs)
        let clients = try await ctx.registry.resolveClientsForSearch(
            selector: arguments.account ?? "all",
            allowedAccountIDs: allowed
        )

        struct CheckResult: Encodable {
            let label: String
            let accountType: String
            let emailAddress: String
            let messagesTotal: Int
            let threadsTotal: Int
            let status: String
        }

        var results: [CheckResult] = []
        var lines: [String] = []
        for client in clients {
            do {
                let profile = try await client.fetchProfile()
                results.append(CheckResult(
                    label: client.config.label,
                    accountType: client.config.accountType.badgeText,
                    emailAddress: profile.emailAddress,
                    messagesTotal: profile.messagesTotal,
                    threadsTotal: profile.threadsTotal,
                    status: "Connected"
                ))
                lines.append("- **\(client.config.label)** (\(client.config.accountType.badgeText)) · `\(profile.emailAddress)` — \(profile.messagesTotal) messages across \(profile.threadsTotal) threads")
            } catch {
                results.append(CheckResult(
                    label: client.config.label,
                    accountType: client.config.accountType.badgeText,
                    emailAddress: client.config.emailAddress,
                    messagesTotal: 0,
                    threadsTotal: 0,
                    status: "Error: \(error.localizedDescription)"
                ))
                lines.append("- **\(client.config.label)** — Error: \(error.localizedDescription)")
            }
        }

        let okCount = results.filter { $0.status == "Connected" }.count
        return GmailToolReport(
            headline: "Gmail connection check: \(okCount)/\(results.count) connected",
            summaryMarkdown: lines.joined(separator: "\n"),
            jsonPayload: GmailMCPContext.encodeJSON(results)
        )
    }
}

// MARK: - Tool 3: list_gmail_labels

@available(macOS 26.0, *)
public struct ListGmailLabelsTool: FoundationModels.Tool {
    public let name = "list_gmail_labels"
    public let description = "List Gmail system and user labels (folders) with unread and total message counts for a specified account."

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var account: String?
        public var allowedAccountIDs: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for list_gmail_labels",
                properties: [
                    GenerationSchema.Property(name: "account", description: "Account label, email address, or 'personal'/'workspace'.", type: String?.self),
                    GenerationSchema.Property(name: "_allowed_account_ids", description: "Internal bot scope filter.", type: String?.self)
                ]
            )
        }

        public init(account: String? = nil, allowedAccountIDs: String? = nil) {
            self.account = account
            self.allowedAccountIDs = allowedAccountIDs
        }

        public init(_ content: GeneratedContent) throws {
            self.account = optString(content, "account")
            self.allowedAccountIDs = optString(content, "_allowed_account_ids")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "account": account,
                "_allowed_account_ids": allowedAccountIDs
            ])
        }
    }

    private let ctx: GmailMCPContext
    public init(ctx: GmailMCPContext) { self.ctx = ctx }

    public func call(arguments: Arguments) async throws -> GmailToolReport {
        let allowed = GmailMCPContext.parseAllowedIDs(arguments.allowedAccountIDs)
        let client = try await ctx.registry.resolveClient(selector: arguments.account, allowedAccountIDs: allowed)
        let labels = try await client.listLabels(includeDetailsForSystemLabels: true)

        let sorted = labels.sorted { lhs, rhs in
            if lhs.type != rhs.type { return lhs.type == "system" }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        var md = "### Labels for \(client.config.displayTitle)\n\n"
        md += "| Label | ID | Type | Unread | Total |\n|---|---|---|---:|---:|\n"
        for l in sorted {
            let unread = l.messagesUnread.map(String.init) ?? "—"
            let total = l.messagesTotal.map(String.init) ?? "—"
            md += "| \(escapeMD(l.name)) | `\(escapeMD(l.id))` | \(l.type) | \(unread) | \(total) |\n"
        }

        return GmailToolReport(
            headline: "\(sorted.count) labels in \(client.config.label)",
            summaryMarkdown: md,
            jsonPayload: GmailMCPContext.encodeJSON(sorted)
        )
    }
}

// MARK: - Tool 4: search_gmail_messages

@available(macOS 26.0, *)
public struct SearchGmailMessagesTool: FoundationModels.Tool {
    public let name = "search_gmail_messages"
    public let description = "Search emails using Gmail query syntax (e.g. 'is:unread', 'from:alice@company.com', 'newer_than:7d has:attachment'). Supports searching a specific account, 'personal', 'workspace', or 'all' authorized accounts."

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var account: String?
        public var query: String?
        public var maxResults: Int?
        public var labelIDs: String?
        public var allowedAccountIDs: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for search_gmail_messages",
                properties: [
                    GenerationSchema.Property(name: "account", description: "Account label, email, 'personal', 'workspace', or 'all' (default: 'all').", type: String?.self),
                    GenerationSchema.Property(name: "query", description: "Gmail search query (e.g. 'is:unread in:inbox', 'subject:invoice newer_than:30d').", type: String?.self),
                    GenerationSchema.Property(name: "max_results", description: "Max messages per account (1-30, default 10).", type: Int?.self),
                    GenerationSchema.Property(name: "label_ids", description: "Optional comma-separated Gmail label IDs (e.g. 'INBOX,UNREAD').", type: String?.self),
                    GenerationSchema.Property(name: "_allowed_account_ids", description: "Internal bot scope filter.", type: String?.self)
                ]
            )
        }

        public init(
            account: String? = nil,
            query: String? = nil,
            maxResults: Int? = nil,
            labelIDs: String? = nil,
            allowedAccountIDs: String? = nil
        ) {
            self.account = account
            self.query = query
            self.maxResults = maxResults
            self.labelIDs = labelIDs
            self.allowedAccountIDs = allowedAccountIDs
        }

        public init(_ content: GeneratedContent) throws {
            self.account = optString(content, "account")
            self.query = optString(content, "query")
            self.maxResults = optInt(content, "max_results")
            self.labelIDs = optString(content, "label_ids")
            self.allowedAccountIDs = optString(content, "_allowed_account_ids")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "account": account,
                "query": query,
                "max_results": maxResults,
                "label_ids": labelIDs,
                "_allowed_account_ids": allowedAccountIDs
            ])
        }
    }

    private let ctx: GmailMCPContext
    public init(ctx: GmailMCPContext) { self.ctx = ctx }

    public func call(arguments: Arguments) async throws -> GmailToolReport {
        let allowed = GmailMCPContext.parseAllowedIDs(arguments.allowedAccountIDs)
        let clients = try await ctx.registry.resolveClientsForSearch(
            selector: arguments.account ?? "all",
            allowedAccountIDs: allowed
        )
        let query = arguments.query ?? "in:inbox"
        let limit = min(max(1, arguments.maxResults ?? 10), 30)
        let labels = parseCSVList(arguments.labelIDs)

        var allSummaries: [GmailMessageSummary] = []
        var warnings: [String] = []

        for client in clients {
            do {
                let items = try await client.searchMessages(query: query, maxResults: limit, labelIDs: labels)
                allSummaries.append(contentsOf: items)
            } catch {
                warnings.append("\(client.config.label): \(error.localizedDescription)")
            }
        }

        allSummaries.sort { $0.internalDateMs > $1.internalDateMs }

        var md = ""
        if !warnings.isEmpty {
            md += "> **Warnings:** " + warnings.joined(separator: "; ") + "\n\n"
        }

        if allSummaries.isEmpty {
            md += "No messages matched query `\(query)` across \(clients.map(\.config.label).joined(separator: ", "))."
        } else {
            md += "| Account | Status | From | Subject | Date | Message ID |\n|---|---|---|---|---|---|\n"
            for m in allSummaries {
                let status = m.isUnread ? "Unread" : "Read"
                md += "| \(escapeMD(m.accountLabel)) | \(status) | \(escapeMD(m.from)) | \(escapeMD(m.subject)) | \(escapeMD(m.date)) | `\(m.id)` |\n"
            }
        }

        return GmailToolReport(
            headline: "Found \(allSummaries.count) message\(allSummaries.count == 1 ? "" : "s") for \"\(query)\"",
            summaryMarkdown: md,
            jsonPayload: GmailMCPContext.encodeJSON(allSummaries)
        )
    }
}

// MARK: - Tool 5: get_gmail_message

@available(macOS 26.0, *)
public struct GetGmailMessageTool: FoundationModels.Tool {
    public let name = "get_gmail_message"
    public let description = "Fetch the full decoded headers, plain-text body, and attachment metadata of a specific Gmail message by ID."

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var account: String?
        public var messageID: String
        public var allowedAccountIDs: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for get_gmail_message",
                properties: [
                    GenerationSchema.Property(name: "account", description: "Account label or email address owning the message.", type: String?.self),
                    GenerationSchema.Property(name: "message_id", description: "Gmail message ID returned by search_gmail_messages.", type: String.self),
                    GenerationSchema.Property(name: "_allowed_account_ids", description: "Internal bot scope filter.", type: String?.self)
                ]
            )
        }

        public init(account: String? = nil, messageID: String, allowedAccountIDs: String? = nil) {
            self.account = account
            self.messageID = messageID
            self.allowedAccountIDs = allowedAccountIDs
        }

        public init(_ content: GeneratedContent) throws {
            self.account = optString(content, "account")
            self.messageID = try content.value(String.self, forProperty: "message_id")
            self.allowedAccountIDs = optString(content, "_allowed_account_ids")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "account": account,
                "message_id": messageID,
                "_allowed_account_ids": allowedAccountIDs
            ])
        }
    }

    private let ctx: GmailMCPContext
    public init(ctx: GmailMCPContext) { self.ctx = ctx }

    public func call(arguments: Arguments) async throws -> GmailToolReport {
        let allowed = GmailMCPContext.parseAllowedIDs(arguments.allowedAccountIDs)
        let client = try await ctx.registry.resolveClient(selector: arguments.account, allowedAccountIDs: allowed)
        let msg = try await client.getMessage(id: arguments.messageID)

        var md = """
        ### \(msg.subject)
        - **Account:** \(msg.accountLabel) (`\(msg.accountEmail)`)
        - **From:** \(msg.from)
        - **To:** \(msg.to)
        """
        if !msg.cc.isEmpty {
            md += "\n- **Cc:** \(msg.cc)"
        }
        md += """
        \n- **Date:** \(msg.date)
        - **Thread ID:** `\(msg.threadId)` · **Message ID:** `\(msg.id)`
        """
        if !msg.attachments.isEmpty {
            let names = msg.attachments.map { "\($0.filename) (\($0.sizeBytes) B)" }.joined(separator: ", ")
            md += "\n- **Attachments:** \(names)"
        }
        md += "\n\n---\n\n\(msg.bodyText)"

        return GmailToolReport(
            headline: "\(msg.subject) — from \(msg.from)",
            summaryMarkdown: md,
            jsonPayload: GmailMCPContext.encodeJSON(msg)
        )
    }
}

// MARK: - Tool 6: get_gmail_thread

@available(macOS 26.0, *)
public struct GetGmailThreadTool: FoundationModels.Tool {
    public let name = "get_gmail_thread"
    public let description = "Read an entire Gmail conversation thread in chronological order, including all replies and attachments."

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var account: String?
        public var threadID: String
        public var allowedAccountIDs: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for get_gmail_thread",
                properties: [
                    GenerationSchema.Property(name: "account", description: "Account label or email address owning the thread.", type: String?.self),
                    GenerationSchema.Property(name: "thread_id", description: "Gmail thread ID returned by search_gmail_messages.", type: String.self),
                    GenerationSchema.Property(name: "_allowed_account_ids", description: "Internal bot scope filter.", type: String?.self)
                ]
            )
        }

        public init(account: String? = nil, threadID: String, allowedAccountIDs: String? = nil) {
            self.account = account
            self.threadID = threadID
            self.allowedAccountIDs = allowedAccountIDs
        }

        public init(_ content: GeneratedContent) throws {
            self.account = optString(content, "account")
            self.threadID = try content.value(String.self, forProperty: "thread_id")
            self.allowedAccountIDs = optString(content, "_allowed_account_ids")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "account": account,
                "thread_id": threadID,
                "_allowed_account_ids": allowedAccountIDs
            ])
        }
    }

    private let ctx: GmailMCPContext
    public init(ctx: GmailMCPContext) { self.ctx = ctx }

    public func call(arguments: Arguments) async throws -> GmailToolReport {
        let allowed = GmailMCPContext.parseAllowedIDs(arguments.allowedAccountIDs)
        let client = try await ctx.registry.resolveClient(selector: arguments.account, allowedAccountIDs: allowed)
        let thread = try await client.getThread(id: arguments.threadID)

        var md = "### Thread: \(thread.subject) (\(thread.messages.count) messages · \(thread.accountLabel))\n\n"
        for (idx, m) in thread.messages.enumerated() {
            md += "#### \(idx + 1). \(m.from) — \(m.date)\n"
            md += "_Message ID: `\(m.id)`_\n\n"
            md += "\(m.bodyText)\n\n---\n\n"
        }

        return GmailToolReport(
            headline: "Thread '\(thread.subject)' (\(thread.messages.count) messages)",
            summaryMarkdown: md,
            jsonPayload: GmailMCPContext.encodeJSON(thread)
        )
    }
}

// MARK: - Tool 7: create_gmail_draft

@available(macOS 26.0, *)
public struct CreateGmailDraftTool: FoundationModels.Tool {
    public let name = "create_gmail_draft"
    public let description = "Create a safe, unsent Gmail draft (or threaded reply draft) in a specific account so the user can review and send it in Gmail."

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var account: String?
        public var to: String
        public var subject: String
        public var body: String
        public var cc: String?
        public var replyToMessageID: String?
        public var threadID: String?
        public var allowedAccountIDs: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for create_gmail_draft",
                properties: [
                    GenerationSchema.Property(name: "account", description: "Target account label or email (e.g. 'Work' or 'Personal').", type: String?.self),
                    GenerationSchema.Property(name: "to", description: "Recipient email address(es), comma-separated.", type: String.self),
                    GenerationSchema.Property(name: "subject", description: "Email subject line.", type: String.self),
                    GenerationSchema.Property(name: "body", description: "Plain-text email body.", type: String.self),
                    GenerationSchema.Property(name: "cc", description: "Optional Cc email address(es).", type: String?.self),
                    GenerationSchema.Property(name: "reply_to_message_id", description: "Optional message ID to thread this draft as a reply.", type: String?.self),
                    GenerationSchema.Property(name: "thread_id", description: "Optional Gmail thread ID.", type: String?.self),
                    GenerationSchema.Property(name: "_allowed_account_ids", description: "Internal bot scope filter.", type: String?.self)
                ]
            )
        }

        public init(
            account: String? = nil,
            to: String,
            subject: String,
            body: String,
            cc: String? = nil,
            replyToMessageID: String? = nil,
            threadID: String? = nil,
            allowedAccountIDs: String? = nil
        ) {
            self.account = account
            self.to = to
            self.subject = subject
            self.body = body
            self.cc = cc
            self.replyToMessageID = replyToMessageID
            self.threadID = threadID
            self.allowedAccountIDs = allowedAccountIDs
        }

        public init(_ content: GeneratedContent) throws {
            self.account = optString(content, "account")
            self.to = try content.value(String.self, forProperty: "to")
            self.subject = try content.value(String.self, forProperty: "subject")
            self.body = try content.value(String.self, forProperty: "body")
            self.cc = optString(content, "cc")
            self.replyToMessageID = optString(content, "reply_to_message_id")
            self.threadID = optString(content, "thread_id")
            self.allowedAccountIDs = optString(content, "_allowed_account_ids")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "account": account,
                "to": to,
                "subject": subject,
                "body": body,
                "cc": cc,
                "reply_to_message_id": replyToMessageID,
                "thread_id": threadID,
                "_allowed_account_ids": allowedAccountIDs
            ])
        }
    }

    private let ctx: GmailMCPContext
    public init(ctx: GmailMCPContext) { self.ctx = ctx }

    public func call(arguments: Arguments) async throws -> GmailToolReport {
        let allowed = GmailMCPContext.parseAllowedIDs(arguments.allowedAccountIDs)
        let client = try await ctx.registry.resolveClient(selector: arguments.account, allowedAccountIDs: allowed)
        let res = try await client.createDraft(
            to: arguments.to,
            subject: arguments.subject,
            body: arguments.body,
            cc: arguments.cc,
            replyToMessageID: arguments.replyToMessageID,
            threadID: arguments.threadID
        )

        let md = """
        Saved draft in **\(res.accountLabel)** (`\(res.accountEmail)`):
        - **To:** \(res.to)
        - **Subject:** \(res.subject)
        - **Draft ID:** `\(res.draftID)`
        """
        return GmailToolReport(
            headline: "Draft created in \(res.accountLabel) to \(res.to)",
            summaryMarkdown: md,
            jsonPayload: GmailMCPContext.encodeJSON(res)
        )
    }
}

// MARK: - Tool 8: send_gmail_message

@available(macOS 26.0, *)
public struct SendGmailMessageTool: FoundationModels.Tool {
    public let name = "send_gmail_message"
    public let description = "Send an email from a connected Gmail account configured with Full Access. Always prefer create_gmail_draft unless the user explicitly asked to send immediately."

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var account: String?
        public var to: String
        public var subject: String
        public var body: String
        public var cc: String?
        public var replyToMessageID: String?
        public var threadID: String?
        public var allowedAccountIDs: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for send_gmail_message",
                properties: [
                    GenerationSchema.Property(name: "account", description: "Sender account label or email.", type: String?.self),
                    GenerationSchema.Property(name: "to", description: "Recipient email address(es).", type: String.self),
                    GenerationSchema.Property(name: "subject", description: "Email subject.", type: String.self),
                    GenerationSchema.Property(name: "body", description: "Plain-text email body.", type: String.self),
                    GenerationSchema.Property(name: "cc", description: "Optional Cc email address(es).", type: String?.self),
                    GenerationSchema.Property(name: "reply_to_message_id", description: "Optional message ID for reply threading.", type: String?.self),
                    GenerationSchema.Property(name: "thread_id", description: "Optional thread ID.", type: String?.self),
                    GenerationSchema.Property(name: "_allowed_account_ids", description: "Internal bot scope filter.", type: String?.self)
                ]
            )
        }

        public init(
            account: String? = nil,
            to: String,
            subject: String,
            body: String,
            cc: String? = nil,
            replyToMessageID: String? = nil,
            threadID: String? = nil,
            allowedAccountIDs: String? = nil
        ) {
            self.account = account
            self.to = to
            self.subject = subject
            self.body = body
            self.cc = cc
            self.replyToMessageID = replyToMessageID
            self.threadID = threadID
            self.allowedAccountIDs = allowedAccountIDs
        }

        public init(_ content: GeneratedContent) throws {
            self.account = optString(content, "account")
            self.to = try content.value(String.self, forProperty: "to")
            self.subject = try content.value(String.self, forProperty: "subject")
            self.body = try content.value(String.self, forProperty: "body")
            self.cc = optString(content, "cc")
            self.replyToMessageID = optString(content, "reply_to_message_id")
            self.threadID = optString(content, "thread_id")
            self.allowedAccountIDs = optString(content, "_allowed_account_ids")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "account": account,
                "to": to,
                "subject": subject,
                "body": body,
                "cc": cc,
                "reply_to_message_id": replyToMessageID,
                "thread_id": threadID,
                "_allowed_account_ids": allowedAccountIDs
            ])
        }
    }

    private let ctx: GmailMCPContext
    public init(ctx: GmailMCPContext) { self.ctx = ctx }

    public func call(arguments: Arguments) async throws -> GmailToolReport {
        let allowed = GmailMCPContext.parseAllowedIDs(arguments.allowedAccountIDs)
        let client = try await ctx.registry.resolveClient(selector: arguments.account, allowedAccountIDs: allowed)
        let res = try await client.sendMessage(
            to: arguments.to,
            subject: arguments.subject,
            body: arguments.body,
            cc: arguments.cc,
            replyToMessageID: arguments.replyToMessageID,
            threadID: arguments.threadID
        )

        let md = """
        Email sent from **\(res.accountLabel)** (`\(res.accountEmail)`):
        - **To:** \(res.to)
        - **Subject:** \(res.subject)
        - **Message ID:** `\(res.messageID)`
        """
        return GmailToolReport(
            headline: "Sent email to \(res.to) from \(res.accountLabel)",
            summaryMarkdown: md,
            jsonPayload: GmailMCPContext.encodeJSON(res)
        )
    }
}

// MARK: - Tool 9: modify_gmail_labels

@available(macOS 26.0, *)
public struct ModifyGmailLabelsTool: FoundationModels.Tool {
    public let name = "modify_gmail_labels"
    public let description = "Archive, mark read/unread, star, or apply/remove labels on a Gmail message (requires Full Access on that account)."

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var account: String?
        public var messageID: String
        public var addLabels: String?
        public var removeLabels: String?
        public var allowedAccountIDs: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for modify_gmail_labels",
                properties: [
                    GenerationSchema.Property(name: "account", description: "Account label or email.", type: String?.self),
                    GenerationSchema.Property(name: "message_id", description: "Gmail message ID to update.", type: String.self),
                    GenerationSchema.Property(name: "add_labels", description: "Comma-separated label IDs to add (e.g. 'STARRED', 'Label_1').", type: String?.self),
                    GenerationSchema.Property(name: "remove_labels", description: "Comma-separated label IDs to remove (e.g. 'INBOX,UNREAD' to archive & mark read).", type: String?.self),
                    GenerationSchema.Property(name: "_allowed_account_ids", description: "Internal bot scope filter.", type: String?.self)
                ]
            )
        }

        public init(
            account: String? = nil,
            messageID: String,
            addLabels: String? = nil,
            removeLabels: String? = nil,
            allowedAccountIDs: String? = nil
        ) {
            self.account = account
            self.messageID = messageID
            self.addLabels = addLabels
            self.removeLabels = removeLabels
            self.allowedAccountIDs = allowedAccountIDs
        }

        public init(_ content: GeneratedContent) throws {
            self.account = optString(content, "account")
            self.messageID = try content.value(String.self, forProperty: "message_id")
            self.addLabels = optString(content, "add_labels")
            self.removeLabels = optString(content, "remove_labels")
            self.allowedAccountIDs = optString(content, "_allowed_account_ids")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "account": account,
                "message_id": messageID,
                "add_labels": addLabels,
                "remove_labels": removeLabels,
                "_allowed_account_ids": allowedAccountIDs
            ])
        }
    }

    private let ctx: GmailMCPContext
    public init(ctx: GmailMCPContext) { self.ctx = ctx }

    public func call(arguments: Arguments) async throws -> GmailToolReport {
        let allowed = GmailMCPContext.parseAllowedIDs(arguments.allowedAccountIDs)
        let client = try await ctx.registry.resolveClient(selector: arguments.account, allowedAccountIDs: allowed)
        let addList = parseCSVList(arguments.addLabels)
        let removeList = parseCSVList(arguments.removeLabels)

        let updated = try await client.modifyMessageLabels(
            messageID: arguments.messageID,
            addLabelIDs: addList,
            removeLabelIDs: removeList
        )

        let md = "Updated labels on **\(updated.subject)** (`\(updated.id)`) in **\(updated.accountLabel)**: current labels = `\(updated.labelIds.joined(separator: ", "))`."
        return GmailToolReport(
            headline: "Updated labels on '\(updated.subject)'",
            summaryMarkdown: md,
            jsonPayload: GmailMCPContext.encodeJSON(updated)
        )
    }
}
