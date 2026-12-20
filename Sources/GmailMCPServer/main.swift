import Foundation
import FoundationModels
import GmailEngine
import MCP

@main
struct GmailMCPServerMain {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        var payloads: [GmailRuntimeAccountPayload] = []

        if let rawJSON = env["GMAIL_ACCOUNTS_JSON"],
           !rawJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let data = rawJSON.data(using: .utf8) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode([GmailRuntimeAccountPayload].self, from: data) {
                payloads = decoded
            }
        }

        let registry = GmailAccountRegistry(payloads: payloads)
        let ctx = GmailMCPContext(registry: registry)

        let server = Server(
            name: "emerald-gmail",
            version: "1.0.0"
        )

        do {
            if #available(macOS 26.0, *) {
                let readOnlyGmail: MCP.Tool.Annotations = [.readOnly, .idempotent, .openWorld]
                let draftGmail: MCP.Tool.Annotations = [.readOnly(false), .nonDestructive, .openWorld]
                let mutateGmail: MCP.Tool.Annotations = [.readOnly(false), .destructive, .openWorld]

                try await server.addTool(
                    ListGmailAccountsTool(ctx: ctx),
                    title: "List Connected Gmail Accounts",
                    annotations: readOnlyGmail
                )
                try await server.addTool(
                    CheckGmailConnectionTool(ctx: ctx),
                    title: "Check Gmail Connection",
                    annotations: readOnlyGmail
                )
                try await server.addTool(
                    ListGmailLabelsTool(ctx: ctx),
                    title: "List Gmail Labels",
                    annotations: readOnlyGmail
                )
                try await server.addTool(
                    SearchGmailMessagesTool(ctx: ctx),
                    title: "Search Gmail Messages",
                    annotations: readOnlyGmail
                )
                try await server.addTool(
                    GetGmailMessageTool(ctx: ctx),
                    title: "Read Gmail Message",
                    annotations: readOnlyGmail
                )
                try await server.addTool(
                    GetGmailThreadTool(ctx: ctx),
                    title: "Read Gmail Thread",
                    annotations: readOnlyGmail
                )
                try await server.addTool(
                    CreateGmailDraftTool(ctx: ctx),
                    title: "Create Gmail Draft",
                    annotations: draftGmail
                )
                try await server.addTool(
                    SendGmailMessageTool(ctx: ctx),
                    title: "Send Gmail Message",
                    annotations: mutateGmail
                )
                try await server.addTool(
                    ModifyGmailLabelsTool(ctx: ctx),
                    title: "Modify Gmail Message Labels",
                    annotations: mutateGmail
                )

                // MCP Resources
                await server.addResource(
                    Resource(
                        name: "gmail-accounts",
                        uri: "gmail://accounts",
                        title: "Connected Gmail Accounts",
                        description: "Summary of connected Personal Gmail and Google Workspace accounts with unread counts.",
                        mimeType: "text/markdown"
                    )
                ) { _ in
                    let tool = ListGmailAccountsTool(ctx: ctx)
                    let report = try await tool.call(arguments: try .init(GeneratedContent(properties: [:])))
                    return [.text(report.summaryMarkdown, uri: "gmail://accounts", mimeType: "text/markdown")]
                }

                await server.addResource(
                    Resource(
                        name: "gmail-unread-inbox",
                        uri: "gmail://inbox/unread",
                        title: "Unread Inbox Messages (All Accounts)",
                        description: "Latest unread inbox messages across connected Personal & Workspace Gmail accounts.",
                        mimeType: "text/markdown"
                    )
                ) { _ in
                    let tool = SearchGmailMessagesTool(ctx: ctx)
                    let report = try await tool.call(arguments: .init(account: "all", query: "is:unread in:inbox", maxResults: 15))
                    return [.text(report.summaryMarkdown, uri: "gmail://inbox/unread", mimeType: "text/markdown")]
                }
            }

            // MCP Prompts
            await server.addPrompt(
                MCP.Prompt(
                    name: "morning_inbox_triage",
                    title: "Morning Inbox Triage",
                    description: "Prioritize unread emails across Personal & Google Workspace accounts into Action Needed, Waiting, and FYI."
                )
            ) { _, _ in
                GetPrompt.Result(
                    messages: [
                        .user(.text("Run a morning inbox triage across my connected Gmail accounts. Call list_gmail_accounts and search_gmail_messages with query 'is:unread in:inbox', then group results into Action Needed, Needs Reply, and Low Priority / FYI in clean tables."))
                    ],
                    description: "Cross-account morning inbox triage"
                )
            }

            await server.addPrompt(
                MCP.Prompt(
                    name: "find_invoices_and_bills",
                    title: "Find Recent Invoices & Bills",
                    description: "Search recent receipts, invoices, and payment notices across connected accounts."
                )
            ) { _, _ in
                GetPrompt.Result(
                    messages: [
                        .user(.text("Search my connected Gmail accounts for invoices, bills, payment failures, or direct debit notices from the last 30 days (`(invoice OR bill OR \"direct debit\" OR payment OR statement) newer_than:30d`) and summarize them in a table with sender, account, date, and key amount."))
                    ],
                    description: "Find bills and invoices across Gmail"
                )
            }

            let transport = StdioTransport()
            try await server.start(transport: transport)
            try await server.waitUntilFinished()
        } catch {
            FileHandle.standardError.write(Data("GmailMCPServer error: \(error)\n".utf8))
            exit(1)
        }
    }
}
