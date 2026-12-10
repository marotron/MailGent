import Testing
@testable import MailGent

struct AgentSetupInstructionsTests {
    @Test func includesAgentAndCurrentURLWithoutCredential() {
        let instructions = AgentSetupInstructions.text(
            agentName: "Grok Bot",
            loopbackURL: "http://127.0.0.1:9999/mcp"
        )

        #expect(instructions.contains("pair Grok Bot"))
        #expect(instructions.contains("http://127.0.0.1:9999/mcp"))
        #expect(instructions.contains("Do not ask me to paste the Bearer into chat"))
        #expect(!instructions.contains("Authorization: Bearer"))
    }

    @Test func describesApprovalAndAttachmentFlows() {
        let instructions = AgentSetupInstructions.text(
            agentName: "Cursor",
            loopbackURL: "http://127.0.0.1:8788/mcp"
        )

        #expect(instructions.contains("Grant Desk"))
        #expect(instructions.contains("await_ask"))
        #expect(instructions.contains("Never treat a timeout as approval"))
        #expect(instructions.contains("await_propose_send"))
        #expect(instructions.contains("rather than proposing again"))
        #expect(instructions.contains("~/MailGent/Attachments"))
        #expect(instructions.contains("not automatically approved"))
        #expect(instructions.contains("approve one folder"))
        #expect(instructions.contains("paths relative to that folder"))
    }
}
