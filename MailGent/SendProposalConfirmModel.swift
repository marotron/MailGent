import Foundation
import MailStore
import SwiftUI

/// In-dialog handoff phases for `propose_send` (Variant A: stay open until Done).
@MainActor
final class SendProposalConfirmModel: ObservableObject {
    enum Phase: Equatable {
        case review
        case sending
        case handedOff
        case failed(String)
    }

    @Published var phase: Phase = .review
    @Published var handoffMode: MailOutgoingMode = .send
    let attachmentReview: SendProposalAttachmentReview

    init(proposal: SendProposal) {
        attachmentReview = SendProposalAttachmentReview(attachments: proposal.attachments)
    }

    func deliveredProposal(_ proposal: SendProposal) -> SendProposal {
        SendProposal(
            id: proposal.id,
            agentName: proposal.agentName,
            to: proposal.to,
            subject: proposal.subject,
            body: proposal.body,
            cc: proposal.cc,
            bcc: proposal.bcc,
            sender: proposal.sender,
            context: proposal.context,
            secretConstantSpans: proposal.secretConstantSpans,
            secretConstantMissing: proposal.secretConstantMissing,
            tokenizedBody: proposal.tokenizedBody,
            attachments: attachmentReview.attachments
        )
    }

    var isReview: Bool {
        if case .review = phase { return true }
        return false
    }

    var windowTitle: String {
        switch phase {
        case .review: "Send proposed mail?"
        case .sending: handoffMode == .send ? "Sending…" : "Opening in Mail…"
        case .handedOff: "Handed to Mail"
        case .failed: "Mail handoff failed"
        }
    }
}

/// Selection and integrity state remain local to the human confirmation.
@MainActor
final class SendProposalAttachmentReview: ObservableObject {
    enum Verification: Equatable {
        case checking, valid, changed
    }

    @Published var attachments: [StagedMailAttachment]
    @Published private(set) var verification: Verification
    @Published private(set) var hadAttachments: Bool

    init(attachments: [StagedMailAttachment]) {
        self.attachments = attachments
        hadAttachments = !attachments.isEmpty
        verification = attachments.isEmpty ? .valid : .checking
    }

    func replace(_ attachments: [StagedMailAttachment]) {
        self.attachments = attachments
        hadAttachments = hadAttachments || !attachments.isEmpty
        verification = attachments.isEmpty ? .valid : .checking
    }

    func remove(at index: Int) {
        guard attachments.indices.contains(index) else { return }
        var remaining = attachments
        remaining.remove(at: index)
        replace(remaining)
    }

    func verify() async {
        let snapshot = attachments
        guard !snapshot.isEmpty else {
            verification = .valid
            return
        }
        let valid = await Task.detached {
            do {
                let proposal = SendProposal(agentName: "", to: [], subject: "", body: "", attachments: snapshot)
                try proposal.verifyAttachments()
                return true
            } catch {
                return false
            }
        }.value
        guard !Task.isCancelled, attachments == snapshot else { return }
        verification = valid ? .valid : .changed
    }
}
