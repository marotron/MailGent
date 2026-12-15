import Foundation
import MailStore
import Testing

struct AttachmentScriptSafetyTests {
    @Test func sendChecksMailReturnValue() {
        let proposal = SendProposal(agentName: "Cursor", to: ["a@example.com"], subject: "Example", body: "Hello")
        let script = MailOutgoingAppleScript.script(for: proposal, mode: .send)
        #expect(script.contains("send newMessage"))
        #expect(script.contains("result is not true"))
    }

    @Test func composeAddsApprovedFilesBeforeRecipients() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-compose-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("example.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: source)
        let batch = try MailAttachmentStager(allowedRoots: [root.path]).stage(paths: [source.path])
        defer { try? batch.cleanup() }
        let proposal = SendProposal(
            agentName: "Cursor",
            to: ["a@example.com"],
            subject: "Example",
            body: "Hello",
            cc: ["c@example.com"],
            bcc: ["b@example.com"],
            attachments: batch.attachments
        )
        let script = MailOutgoingAppleScript.script(for: proposal, mode: .visibleCompose)
        #expect(script.contains("visible:true"))
        let attach = try #require(script.range(of: "make new attachment"))
        let to = try #require(script.range(of: "make new to recipient"))
        let cc = try #require(script.range(of: "make new cc recipient"))
        let bcc = try #require(script.range(of: "make new bcc recipient"))
        let verify = try #require(script.range(of: "if visible of newMessage is not true then error"))
        #expect(attach.upperBound < to.lowerBound)
        #expect(attach.upperBound < cc.lowerBound)
        #expect(attach.upperBound < bcc.lowerBound)
        #expect(bcc.upperBound < verify.lowerBound)
        #expect(!script.contains("send newMessage"))
        #expect(script.contains("Check Apple Mail Drafts"))
    }
}
