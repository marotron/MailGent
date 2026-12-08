import AppKit
import MailStore
import QuickLook
import SwiftUI

/// Confirm dialog for MCP `propose_send`. Ask chrome + Variant B body preview
/// (card fills to footer; Formatted|Raw overlays the body on hover).
/// When experimental context is resolved, shows E-thin × F-full × P4 split.
/// Send keeps the window open through Automation handoff (sending → handed off / failed).
struct SendProposalPromptDialog: View {
    @ObservedObject var model: SendProposalConfirmModel
    @ObservedObject var attachmentReview: SendProposalAttachmentReview
    let proposal: SendProposal
    let resolvedContext: ProposeSendResolvedContext?
    let onSend: () -> Void
    let onOpenInMail: () -> Void
    let onCancel: () -> Void
    let onDone: () -> Void
    var onOpenContextOriginal: (ContextThreadOriginal) -> Void = { _ in }

    @State private var showRaw = false
    @State private var bodyHovered = false
    @State private var pageZoom: CGFloat = Self.defaultZoom
    @State private var contextThin = true
    @State private var selectedEventID: String? = "draft"
    @State private var spotlightDraft = true

    private static let envelopeLabelWidth: CGFloat = 52
    private static let defaultZoom: CGFloat = 0.75
    private static let zoomStep: CGFloat = 0.25
    private static let minZoom: CGFloat = 0.5
    private static let maxZoom: CGFloat = 1.5

    /// Default / min window sizes (CompanionWindow clamps max height ~900).
    static let windowSize = NSSize(width: 560, height: 620)
    static let windowMinSize = NSSize(width: 480, height: 420)
    static let contextWindowSize = NSSize(width: 820, height: 640)
    static let contextWindowMinSize = NSSize(width: 700, height: 480)

    private var showsContext: Bool { resolvedContext != nil }

    private var bodyLooksLikeHTML: Bool {
        MailMIME.bodyLooksLikeHTML(proposal.body)
    }

    private var hasSecretHighlights: Bool {
        !proposal.secretConstantSpans.isEmpty && !bodyLooksLikeHTML
    }

    private var secretHighlightHTML: String? {
        guard hasSecretHighlights else { return nil }
        return SecretConstantHighlight.html(
            resolved: proposal.body,
            spans: proposal.secretConstantSpans
        )
    }

    private var secretConstantsBlocked: Bool {
        !proposal.secretConstantMissing.isEmpty
    }

    /// Unique secrets in body order — for the strip under the preview.
    private var usedSecretSummaries: [ProposeSendUsedSecretSummary] {
        ProposeSendUsedSecrets.summaries(
            body: proposal.body,
            spans: proposal.secretConstantSpans
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ConditionalAskLayout.gap) {
            if model.isReview {
                if attachmentReview.verification == .changed {
                    PhaseBanner(
                        tone: .failure,
                        title: "Attachment changed",
                        subtitle: "The approved copy no longer matches. Ask the agent to propose again."
                    )
                } else {
                    lead
                }
            } else {
                phaseBanner
            }
            if secretConstantsBlocked, model.isReview {
                secretMissingBanner
            }
            Group {
                if let resolved = resolvedContext {
                    splitContent(resolved)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    envelopeCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .opacity(model.isReview ? 1 : 0.72)
            .allowsHitTesting(model.isReview)
            if attachmentReview.hadAttachments {
                SendProposalAttachmentStrip(review: attachmentReview, canRemove: model.isReview)
            }
            if !usedSecretSummaries.isEmpty, model.isReview {
                ProposeSendSecretUsedStrip(summaries: usedSecretSummaries)
            }
            footer
        }
        .padding(ConditionalAskLayout.pad)
        .frame(
            minWidth: (showsContext ? Self.contextWindowMinSize : Self.windowMinSize).width,
            idealWidth: (showsContext ? Self.contextWindowSize : Self.windowSize).width,
            maxWidth: .infinity,
            minHeight: (showsContext ? Self.contextWindowMinSize : Self.windowMinSize).height,
            idealHeight: (showsContext ? Self.contextWindowSize : Self.windowSize).height,
            maxHeight: .infinity,
            alignment: .topLeading
        )
    }

    private var lead: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(proposal.agentName) wants to send this message via Apple Mail")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if showsContext {
                    Text(spotlightDraft ? "Draft ready" : "In focus")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(spotlightDraft ? .orange : .secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var phaseBanner: some View {
        PhaseBanner(tone: phaseTone, title: phaseTitle, subtitle: phaseSubtitle)
    }

    private var phaseTone: PhaseBanner.Tone {
        switch model.phase {
        case .sending, .review: .progress
        case .handedOff: .success
        case .failed: .failure
        }
    }

    private var phaseTitle: String {
        switch model.phase {
        case .sending: model.handoffMode == .send ? "Sending via Apple Mail…" : "Opening in Apple Mail…"
        case .handedOff: "Handed to Apple Mail"
        case let .failed(message): message.hasPrefix("Attachment changed.") ? "Attachment changed" : "Apple Mail handoff failed"
        case .review: ""
        }
    }

    private var phaseSubtitle: String {
        switch model.phase {
        case .sending:
            model.handoffMode == .send
                ? "Handing the message to Mail (Automation). Not waiting for Sent."
                : "Opening a compose window in Apple Mail."
        case .handedOff:
            model.handoffMode == .send
                ? "Mail accepted the send. It may take a moment to appear in Sent."
                : "Mail opened the message for you to review. It has not been sent."
        case let .failed(message):
            message
        case .review:
            ""
        }
    }

    private func splitContent(_ resolved: ProposeSendResolvedContext) -> some View {
        HStack(alignment: .top, spacing: 10) {
            SendProposalContextThreadView(
                resolved: resolved,
                thin: $contextThin,
                selectedID: $selectedEventID,
                spotlightDraft: $spotlightDraft,
                onOpenOriginal: onOpenContextOriginal
            )
            .frame(width: contextThin ? 124 : nil)
            .frame(maxWidth: contextThin ? 124 : .infinity, maxHeight: .infinity)

            envelopeCard
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            spotlightDraft ? Color.primary.opacity(0.45) : Color.clear,
                            lineWidth: 1.5
                        )
                )
                .onTapGesture {
                    selectedEventID = "draft"
                    spotlightDraft = true
                }
        }
    }

    private var envelopeCard: some View {
        ConditionalAskCard {
            VStack(alignment: .leading, spacing: ConditionalAskLayout.gap / 2) {
                if let sender = proposal.sender?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !sender.isEmpty
                {
                    envelopeAddressRow(label: "From", raw: sender)
                }
                envelopeAddressRow(label: "To", raw: proposal.to.joined(separator: ", "))
                if !proposal.cc.isEmpty {
                    envelopeAddressRow(label: "Cc", raw: proposal.cc.joined(separator: ", "))
                }
                if !proposal.bcc.isEmpty {
                    envelopeAddressRow(label: "Bcc", raw: proposal.bcc.joined(separator: ", "))
                }
                envelopeRow(label: "Subject", value: proposal.subject)

                Divider().opacity(0.35)

                if proposal.secretConstantSpans.contains(where: \.updatedSinceDraft) {
                    Text("Some secret constants were updated since this draft was written.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                bodyPreview
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var secretMissingBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Unknown secret constants")
                    .font(.caption.weight(.semibold))
                Text(
                    proposal.secretConstantMissing
                        .map { SecretConstantPlaceholders.token(for: $0) }
                        .joined(separator: ", ")
                )
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var bodyPreview: some View {
        ZStack {
            MessageBodyView(
                readBody: bodyLooksLikeHTML || hasSecretHighlights ? .text("") : .text(proposal.body),
                htmlBody: secretHighlightHTML ?? (bodyLooksLikeHTML ? proposal.body : nil),
                rawBody: proposal.body,
                showRaw: showRaw,
                pageZoom: pageZoom,
                ensureReadableInsets: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()

            // AppKit tracker: WKWebView / NSScrollView eat SwiftUI onHover.
            AskPreviewHoverTracker(isHovering: $bodyHovered)
                .allowsHitTesting(false)

            FormattedRawModeSegments(showRaw: $showRaw)
                .padding(.top, 8)
                .padding(.trailing, 10)
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .opacity(bodyHovered ? 1 : 0)
                .allowsHitTesting(bodyHovered)
                .accessibilityHidden(!bodyHovered)
                .onHover { hovering in
                    if hovering { bodyHovered = true }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))

            AskPreviewZoomControls(
                zoom: pageZoom,
                canZoomOut: pageZoom > Self.minZoom + 0.001,
                canZoomIn: pageZoom < Self.maxZoom - 0.001,
                onZoomOut: {
                    pageZoom = max(Self.minZoom, pageZoom - Self.zoomStep)
                },
                onZoomIn: {
                    pageZoom = min(Self.maxZoom, pageZoom + Self.zoomStep)
                }
            )
            .padding(.trailing, 10)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .opacity(bodyHovered ? 1 : 0)
            .allowsHitTesting(bodyHovered)
            .accessibilityHidden(!bodyHovered)
            .onHover { hovering in
                if hovering { bodyHovered = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Message preview")
        .accessibilityValue("\(Int((pageZoom * 100).rounded())) percent")
    }

    @ViewBuilder
    private var footer: some View {
        switch model.phase {
        case .review:
            HStack(spacing: 8) {
                Button("Cancel") { onCancel() }
                    .buttonStyle(AskPrimaryFooterButtonStyle(prominent: false))
                    .keyboardShortcut(.cancelAction)

                Spacer(minLength: 8)

                Button("Open in Mail") { onOpenInMail() }
                    .buttonStyle(AskPrimaryFooterButtonStyle(prominent: false))
                    .disabled(secretConstantsBlocked || attachmentReview.verification != .valid)

                Button("Send") { onSend() }
                    .buttonStyle(AskPrimaryFooterButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(secretConstantsBlocked || attachmentReview.verification != .valid)
            }
        case .sending:
            HStack(spacing: 8) {
                Text("Working…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
            }
        case .handedOff:
            HStack(spacing: 8) {
                Spacer(minLength: 8)
                Button("Done") { onDone() }
                    .buttonStyle(AskPrimaryFooterButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
        case .failed:
            HStack(spacing: 8) {
                Spacer(minLength: 8)
                Button("Close") { onCancel() }
                    .buttonStyle(AskPrimaryFooterButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func envelopeLabel(_ label: String) -> some View {
        Text(label)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(width: Self.envelopeLabelWidth, alignment: .leading)
            .textSelection(.enabled)
    }

    private func envelopeRow(label: String, value: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            envelopeLabel(label)
            Text(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "—" : value)
                .font(.caption2)
                .textSelection(.enabled)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

}

/// Compact review of private staged copies; paths shown to the human are source paths only.
struct SendProposalAttachmentStrip: View {
    @ObservedObject var review: SendProposalAttachmentReview
    let canRemove: Bool
    var onRemove: ((Int) -> Void)?
    @State private var previewURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Attachments · \(review.attachments.count)")
                Spacer()
                if review.attachments.count > 1 {
                    Text("\(ByteCountFormatter.string(fromByteCount: review.attachments.reduce(0) { $0 + $1.byteCount }, countStyle: .file)) total")
                }
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 0) {
                    if review.attachments.isEmpty {
                        Text("No attachments remain.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    } else {
                        ForEach(Array(review.attachments.enumerated()), id: \.offset) { index, attachment in
                            if index > 0 { Divider().opacity(0.35) }
                            HStack(spacing: 7) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: attachment.stagedPath))
                                    .resizable()
                                    .frame(width: 20, height: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(attachment.displayName)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    Text(attachment.originalPath)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(ByteCountFormatter.string(fromByteCount: attachment.byteCount, countStyle: .file))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Button("Preview") {
                                    Task {
                                        await review.verify()
                                        guard review.verification == .valid,
                                              review.attachments.contains(attachment)
                                        else { return }
                                        previewURL = URL(fileURLWithPath: attachment.stagedPath)
                                    }
                                }
                                .disabled(review.verification != .valid)
                                Button {
                                    if let onRemove { onRemove(index) } else { review.remove(at: index) }
                                } label: {
                                    Image(systemName: "xmark")
                                }
                                .disabled(!canRemove)
                                .help("Remove \(attachment.displayName)")
                                .accessibilityLabel("Remove \(attachment.displayName)")
                            }
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                        }
                    }
                }
            }
            .frame(maxHeight: 126)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            if !review.attachments.isEmpty {
                Text("Apple Mail may use Mail Drop, which uploads attachments to iCloud.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .quickLookPreview($previewURL)
        .task(id: review.attachments) {
            while !Task.isCancelled {
                await review.verify()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
}

extension SendProposalPromptDialog {
    private func envelopeAddressRow(label: String, raw: String) -> some View {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let addresses = MailAddressParts.parseList(trimmed)
        return HStack(alignment: .top, spacing: 8) {
            envelopeLabel(label)
            Group {
                if trimmed.isEmpty {
                    Text("—")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if addresses.isEmpty {
                    Text(trimmed)
                        .font(.caption2)
                        .textSelection(.enabled)
                        .lineLimit(3)
                } else {
                    FlowAddressBadges(addresses: addresses)
                        .font(.caption2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
