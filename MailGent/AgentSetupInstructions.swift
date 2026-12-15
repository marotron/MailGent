enum AgentSetupInstructions {
    static func text(agentName: String, loopbackURL: String) -> String {
        """
        Help me connect to MailGent and use it safely.

        1. Make sure MailGent is running. In Control Center, pair \(agentName) if needed. The local MCP URL is \(loopbackURL). Ask me to use Copy MCP config on that agent's card to configure the MCP client securely. Do not ask me to paste the Bearer into chat or print or share it. The config format may need adapting for this client.
        2. Reload or restart the MCP client if needed, then connect and check the available MailGent tools. If connection fails, ask me to check the URL, pairing and app status.
        3. Ask me to grant the mailboxes and fields I want to share in Grant Desk. Access is denied by default; do not bypass a denial.
        4. Use list_accounts, list or search to find mail and get for granted content. If get or get_attachment returns awaiting_user, use await_ask with its askId; after an allow, call the original tool again. Never treat a timeout as approval.
        5. Ask what I want to send before using propose_send. MailGent requires my confirmation; when a proposalId is returned, use await_propose_send for the outcome rather than proposing again. For attachments, ask me to approve one folder in Settings and enable this agent's attachment permission. A dedicated ~/MailGent/Attachments folder is suggested, not automatically approved. Use paths relative to that folder or absolute paths within it, with ~ expanded.
        """
    }
}
