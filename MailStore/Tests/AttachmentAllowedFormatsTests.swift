import Foundation
import MailStore
import Testing

struct AttachmentAllowedFormatsTests {
    @Test func commonDocumentsAndArchivesCanBeStaged() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-formats-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let extensions = ["doc", "docx", "odt", "rtf", "pages", "xls", "xlsx", "ppt", "pptx", "zip"]
        let paths = try extensions.map { ext in
            let file = root.appendingPathComponent("example.\(ext)")
            try Data("Synthetic attachment".utf8).write(to: file)
            return file.path
        }
        let batch = try MailAttachmentStager(allowedRoots: [root.path]).stage(paths: paths)
        defer { try? batch.cleanup() }
        #expect(batch.attachments.count == extensions.count)
    }
}
