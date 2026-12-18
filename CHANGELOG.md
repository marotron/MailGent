# Changelog

All notable changes to MailGent are documented here.

Format: [Keep a Changelog](https://keepachangelog.com/). While a line is a **release candidate**, keep bullets under `## [Unreleased]`. On ship, promote that block to a dated `## [X.Y.Z]` (same commit as clearing `releaseCandidate`, README, PRIVACY). See `.cursor/rules/versioning.mdc`.

Release section headings use semver only (`## [0.4.0]`). **alpha** stays in README / About / GitHub titles. **`-rc.N`** is display/MCP only — never in `MARKETING_VERSION` or ship tags.

## [Unreleased]

## [0.30.0] - 2026-12-18

### Added

- Menu bar **Needs your action**: when the section is collapsed, the header line keeps **Needs your action** and the chevron, and the total count is replaced by the same count chips — dark for expired Asks, red and green for live Asks. When the section is expanded, a row of compact full-width buttons sits under the header. **Close expired** appears only when expired Ask rows exist, with a dark count chip; **Block all** and **Allow all** appear only when live Asks exist, with red and green count chips. Hovering a bulk button reverses that button and the matching row buttons (**Close**, **Block**, or **Allow**); the count chips stay solid. **Close expired** and **Block all** run immediately. **Allow all** first shows **Allow all N pending Asks?** with **Each agent gets its requested access. Remember follows Settings, same as a single-row Allow.** plus **Cancel** and **Allow all**. Propose-send rows are never bulk-decided.
- MailGent keeps at most 50 pending human-action rows (live Asks, live propose-send confirms, and lingering expired Asks). A new request first closes the oldest expired Ask rows as needed. When all 50 are live, no 51st window opens; `await_ask` / `await_propose_send` return `{ outcome: "queue_full", retryAfterSeconds, oldestExpiresAt, message }` telling the agent to wait and retry. `queue_full` is not Block, Cancel, or dismissed, and it never writes Remember.

### Fixed

- Menu bar **Needs your action** count chips: each red, green, and dark chip keeps a thin outline, and that outline uses the menu surface colour behind **Close expired**, **Block all**, **Allow all**, and the collapsed **Needs your action** header.

## [0.29.0] - 2026-12-15

### Added

- Access Log adds **All**, **Zen**, and **Monk** views. Expand linked calls and repeated searches or lists in a second lane. Zen and Monk keep the same order, and Monk dims unrelated rows.
- **Select for Agent** lets you copy individual calls or a whole group. Preview either a diagnostic summary or the recorded requests and responses before copying.

- MCP tester History lets you select calls and copy their requests and responses for an agent to investigate.

- Local Ask diagnostics record field-level Allows, Blocks, and remembered decisions using pseudonymous identifiers and a bounded history.

### Changed

- Access Log list selection in **Zen** and **Monk**: the focused row in the left list no longer fills solid blue → it shows a pale blue tint, a coloured bar on the left edge, and a bolder title, so the round lane icons and count badges stay visible on the row. Selecting a group root or any member of the open group gives every visible member of that group the lighter pale tint; **Monk** still dims unrelated rows. **All** shows the pale tint and left bar on the focused row only. **Select for Agent** ticks stay in the circles and do not change the row fill. Clicking anywhere in a row selects it, arrow keys move through rows now that the list owns no system selection, and selecting a row no longer rebuilds the whole log, so clicks and arrow-key movement stay quick on large logs.
- Access Log **Call order** in **Zen** and **Monk**: with **Call order** on, the time between spread-out members of the open group now sits in the same lane column as the order numbers, turned 90 degrees so it runs along the lane line on its row → the separate horizontal duration column to the right of the order numbers is removed, and the row titles start further left.

### Fixed

- Access Log left list Ask and account rows: **awaiting_user · <Ask UUID>** now shows only **awaiting_user** (same shortening for **allow**, **block**, **expired**, and the other Ask states), the clock identicon chip stays in the row and hovering it still shows **Ask ID <uuid>**; account rows now start at **INBOX** instead of the Account UUID (for example **INBOX/<message ID>**), with the account chip hover still showing the full Account ID. The right panel Request/Response JSON still shows the full `askId` / `accountID`, and searching a full ID still finds the row.
- Access Log left list timestamps: the date/time at the right end of each row now prints in full → **15 Dec, 08:48:03 – 09:03:33** instead of **...Dec, 08:48:03 – 09:03:33**; the request/response text truncates first when a row is squeezed, so the timestamp and its duration keep their whole label.
- DMG install guide: Finder window always reserves path-bar height and the background has more bottom padding, so the Keychain **Always Allow** line is no longer cropped at the foot of the window.

- Attachment access uses the same Remember setting and expiry as other Ask fields. Access Log identifies remembered attachment decisions.
- Concurrent MCP responses stay attached to their own Access Log rows, and audit snapshots are saved in order.
- The local MCP listener rejects browser-origin requests. MailGent restricts access to local pairing and audit files and keeps dynamic values private in app diagnostics.

## [0.28.0] - 2026-12-10

### Added

- Access Log: the filter bar has **Select for Agent**; selecting replaces it with a count, **Copy for Agent**, **Clear**, and **Cancel**. Call rows gain checkboxes, and the detail pane shows a copy preview with recorded requests and responses. **Clear** removes the selection; **Cancel** returns to the normal list and removes the selection controls.

### Fixed

- Restoring Keychain-backed agent pairings preserves existing agent identities and their permissions; unavailable credentials no longer trigger replacement pairings.
- Attachment preparation no longer causes a proposal Access Log entry to be duplicated or overwrite a separate preparation event.

### Breaking

- Settings → General → **Allow attachments from** now permits one folder: **Add folder…** becomes **Change folder…** after selection, and selecting a new folder replaces the previous approval. If multiple folders were already approved, their rows and **Remove** buttons remain visible with **Choose one folder. Attachment access is disabled until then.** Choose a folder or remove the extras to resume. Files are not moved or deleted.
- Attachment paths for `propose_send`, `create_draft`, and `update_draft` may be relative to the selected folder; absolute paths must remain inside it. Per-agent permission and file safety checks still apply.

## [0.27.0] - 2026-12-09

### Added

- Control Center → Agents: each paired agent card adds **Show agent setup instructions** beneath the existing MCP controls, styled like **Show MCP config** with a trailing chevron. Click the label or chevron to expand the connection and safe-use guide; the label becomes **Hide agent setup instructions** and the chevron points down. **Copy instructions** remains visible below the control when collapsed and below the guide when expanded; **Instructions copied** confirms the action. The guide contains the local MCP URL but no Bearer; **Copy Bearer** and **Copy MCP config** remain separate.

### Changed

- Settings → General restores **Allow attachments from**, **Add folder…**, folder rows and **Remove** in a separate row; **Attachment folder** and **Open folder** are removed. The help text suggests `~/MailGent/Attachments`, but folders must be explicitly approved. **Allow attachments** remains per agent. Folder paths wrap, and **Human wait limit** has its own row. Earlier 0.27.0 candidates discarded saved folder approvals; re-add them if needed. Files are not moved or deleted.

## [0.26.0] - 2026-12-08

### Added

- Attachment review: the send confirmation shows **Attachments · N** beneath the message, with each file’s name, size, original path, **Preview**, and a remove button; **Send** and **Open in Mail** wait for verification, and the strip warns that Apple Mail may use Mail Drop. Settings → General adds **Allow attachments from**, **Add folder…**, and per-agent **Allow attachments** switches, all off until configured.

### Fixed

- **Open in Mail** now opens a compose window with the approved attachments and recipients. The send confirmation shows **Handed to Apple Mail**, dims the message and offers **Done** instead of **Send** and **Open in Mail**. If Mail does not show the compose window, the confirmation instead shows **Apple Mail handoff failed**, asks you to check Drafts and offers **Close**; the agent receives `delivery_unknown` rather than a successful handoff.
- MCP `await_propose_send` rejects another agent’s proposal ID without consuming its pending response. A conflicting proposal no longer instructs that agent to await it.
- If an Apple Mail handoff fails with an uncertain result, `await_propose_send` reports `delivery_unknown` and blocks automatic retries while the duplicate guard is retained.

## [0.25.3] - 2026-12-02

### Added

- Settings → General → **Mail sync**: off-by-default **Ask Apple Mail to fetch when mail looks stale** (Update / MCP `update` only; newest indexed message older than 15 minutes or missing); nested **Open Mail if it isn’t running** stays disabled until the master toggle is on, and opens Mail in the background without bringing it forward. Status briefly shows **Asking Apple Mail to fetch…** then **Checking for new messages…**. Automation failures still continue the index update.

- MCP `list` and `search` accept optional `accountID`, `placement`, `limit`, and `cursor` (list previously had an empty schema). Tool descriptions warn that a global `list` can crowd out quiet accounts — scope with `accountID` from `list_accounts` when checking one inbox.

- MCP `status` / `update` include `accounts[{accountID, newestMessageDate, indexedCount}]` for granted accounts so agents can judge per-inbox freshness without treating a quiet account as stale when the global `newestMessageDate` advances elsewhere.

### Fixed

- MCP `list` returns newest-first by message date (same as `search` / `list_new`). It previously ordered by account, mailbox name, then message id, so an old Archive message could appear above today’s INBOX.

## [0.25.2] - 2026-11-14

### Changed

- Ask window expiry: the window stays open with a grey **Request expired** banner (same top slot and chrome as propose-send send banners), Allow / Block / Remember are removed, the body dims, and the footer shows **Close**; the titlebar countdown reads **Expired at HH:MM**. The agent still gets the expired result immediately. The expired request stays in the menu bar **Needs your action** list as **Expired** with only a **Close** button (no Allow / Block), and it still counts toward the menu-bar and Dock badge until you press Close

- Expired Ask titlebar countdown (**Expired at HH:MM**) stays on one line

- Propose-send pin references no longer echo the free-text note as `instructionText` (`Note: …`); note stays in `note`, and per-reference `instructionText` is chip prose only (omitted when empty)

## [0.25.1] - 2026-11-11

### Changed

- Propose-send **Send** no longer attaches passage `references` (pins reach the agent only via Ask agent to look / Ask to revise); `outcome: send` stays terminal
- When a passage has an instruction chip or note, primary chrome prefers **Ask agent to look** over Send (passage-note Enter submits Look; body Enter still inserts a newline)

## [0.25.0] - 2026-11-11

### Breaking

- Secret placeholders are `{{mg:name}}` (was `[[mg:name]]`); legacy `[[mg:…]]` is plain text and is not resolved

### Added

- HTML anchors in agent plain bodies become Markdown `[label](url)` for `http` / `https` / `mailto` (other schemes keep the label only)

### Fixed

- MCP `initialize` `serverInfo.version` follows `MailGentVersion.label` (was stuck at hardcoded `0.24.0`)
- Agent `get` body prefers the HTML alternative (Markdown links) over a link-less `text/plain` part

## [0.24.4] - 2026-11-11

### Changed

- Conditional Ask close (traffic light / ⌘W) is `await_ask` outcome `dismissed` — not Block; never writes Remember; a fresh `get` / `get_attachment` re-prompts
- Hard Ask timeout stays `expired` (one-shot deny for that ask) and never writes Remember; a fresh get re-prompts
- Fresh get after intentional Block without Remember re-prompts (only the short Allow lease, or Remember / Pass·Block rules, suppress a new Ask)

### Added

- Ask footer Remember checkbox when **Remember Ask decisions** is on (`Remember for … (this agent)`), checked by default; uncheck to Allow/Block once without writing cache (Settings unchanged). Hidden when Remember is off
- Email access request (Conditional Ask) shows the same live titlebar countdown (`Expires in …`) as propose-send, driven by Settings → **Human wait limit**

### Fixed

- Propose-send From `+` / Cc·Bcc `×` sit on the same vertical center as the row’s caption text (Menu chrome no longer rides high)
- Ask envelope **From** **Add to rule** centers on the first line with the name/badge (no longer sits low); still stays on line 1 when name and address stack
- Ask keeps chrome pad under “wants access…”; scroll content has 0 top margin (removed zero-height scroll anchor that still took VStack gap and scrolled away)

## [0.24.3] - 2026-11-11

### Added

- Editable propose-send confirm hides empty Cc/Bcc; `+` on From adds a missing field; × removes an optional row (or clear the line)

## [0.24.2] - 2026-11-11

### Added

- Experimental propose-send edit / revise confirm (Settings → Experimental): editable draft, Ask to look / Ask to revise, draft version history; Send and Open in Mail use the browsed draft version
- When edit / revise Experimental is on, every `propose_send` uses that extended confirm shell (context rail remains optional when Context-thread Experimental + agent `context` resolve)
- Extended confirm shows the secret-constants replaced strip under the body (`[[mg:name]] → value`), driven by the browsed draft version (#78)

### Fixed

- Secret-constant pills in the editable propose-send body align on the same baseline as surrounding text (no longer sit high in the line)

## [0.24.1] - 2026-11-10

### Added

- Propose-send **envelope guards**: same to/cc/bcc/sender/subject reuses one open proposal (body changes do not mint a second confirm); after send, bare re-propose returns `already_sent` for the hard-timeout window; another agent on the same open envelope gets `conflict`
- Access Log shows short `proposalId` chips, clearer `status · outcome` compact responses, and call duration labels
- Local dogfood: `Scripts/tests/propose-send-envelope/` harness (`--self-check`) + mcp-tester **Propose send** / **Await propose** shortcuts
- Versioning candidates: About / menu bar / MCP show `X.Y.Z-rc.N` while dogfooding (`MailGentReleaseCandidate`); Apple marketing string stays plain `X.Y.Z`

### Changed

- `propose_send` / `await_propose_send` tool copy steers agents to keep polling the same `proposalId` instead of bare re-proposing

## [0.24.0] - 2026-11-09

### Added

- MCP `await_ask` — soft-wait for a pending Conditional Ask from `get` / `get_attachment` (`askId`, optional `timeout` default **25**s clamped 1…120, never longer than remaining hard wait). Returns `{ outcome: allow | block | expired | superseded }` or `{ status: awaiting_user, … }` so agents can poll under short client socket budgets without holding one HTTP call open for the whole human wait
- After **Allow**, a short-lived idempotent lease lets the agent re-call `get` / `get_attachment` for the same fingerprint without a second dialog (`await_ask` returns outcome only — never body)
- Fingerprint dedupe while pending: same agent + message + Ask fields (and attachment filename when applicable) reuses one `askId` / dialog
- Access log rows for terminal `await_ask` outcomes (and soft polls when **Log soft-wait polls** is on)
- Local dogfood helpers: `Scripts/tests/await-ask/` harness + `Scripts/mcp-tester/` Tauri GUI (not shipped in the DMG)

### Changed

- Settings → **Human wait limit** copy covers Conditional Ask as well as propose-send (shared hard deadline; default 1 hour)
- Settings → Access log → **Log soft-wait polls** applies to both `await_propose_send` and `await_ask`
- Armed-rule rematch of an open Ask resolves the pending await as `superseded` (agent must re-call `get` / `get_attachment`)

### Breaking

- When Conditional Ask is needed, `get` / `get_attachment` no longer block the MCP HTTP call until Allow / Block. They return immediately with `{ status: awaiting_user, askId, expiresAt, pendingFields, … }` (normal result, not `isError`). Agents must call `await_ask`, then re-call `get` / `get_attachment` after `allow`. Soft timeout never auto-allows or auto-blocks; client disconnect does not dismiss the Ask

## [0.23.5] - 2026-11-05

### Added

- DMG install guide now includes optional Keychain instructions for Secret constants.

### Fixed

- DMG Finder window hides its path bar when possible and reserves room for it when Finder keeps it visible, preventing the install guide from being cropped.

## [0.23.4] - 2026-11-03

### Fixed

- Propose-send context rail no longer hangs the confirm when scrolling an expanded mail/vault body: nested body pane uses a fixed height (Ask pattern), selection scroll is not animated, mail detail strips HTML and soft-caps length before layout

## [0.23.3] - 2026-10-31

### Changed

- Propose-send confirm stays open on **Send**: shows **Sending via Apple Mail…**, then **Handed to Apple Mail** or **Mail refused…** (Try again / Close) so success is not inferred from Mail’s send sound; **Done** dismisses after a successful handoff. MCP `outcome: send` still means Automation accepted the send (not Sent-folder presence)

## [0.23.2] - 2026-10-31

### Fixed

- Failed Apple Mail deliver after `await_propose_send` no longer sticks the delivery claim — a later await retries or errors instead of returning a bare `outcome: send` without delivering

### Added

- Access log records the human propose-send decision (cancel / send / open in Mail / expired) as soon as the confirm resolves, even if the agent never awaits
- Menu-bar red count, Dock badge, and status menu **Needs your action** include open propose-send confirms alongside Ask (kind-aware rows; Allow/Block only on Ask)

## [0.23.1] - 2026-10-31

### Added

- Access log rows for MCP `list_secrets` and `await_propose_send` (terminal outcomes, errors, and claim-delivery follow-ups)
- Settings → Access log → **Log soft-wait polls** (off by default; only when propose-send is enabled) — when on, soft `awaiting_user` polls are logged too

### Changed

- Terminal `await_propose_send` outcomes use Access log type `await_propose_send` (initial `propose_send` ack stays `propose_send`)
- Access log Formatted `list_secrets` shows a compact one-line list (expand one row at a time for label/hint); sidebar summary is `N secrets` (values never appear)

## [0.23.0] - 2026-10-31

### Added

- MCP `await_propose_send` — soft-wait for a pending `propose_send` (`proposalId`, optional `timeout` default 60s clamped 1…120). Returns `{ outcome: send | opened_in_mail | cancelled | expired }` or `{ status: awaiting_user, … }` so the agent can poll without holding one HTTP call open for the whole human wait
- Settings → General → **Confirm wait limit** (when propose-send is on): 15m / 30m / 1h / 2h / 4h / 8h (default 1 hour). Hard timeout expires the proposal with **no send** and dismisses the confirm dialog
- Fingerprint dedupe while awaiting: same agent + normalized to/cc/bcc/sender/subject/body reuses the same `proposalId` (no second dialog). Context is not part of the fingerprint

### Changed

- Propose-send confirm shows a live hard-timeout countdown in the titlebar (`Expires in H:MM:SS` / `M:SS`) from Settings → Confirm wait limit

### Fixed

- Propose-send confirm could open behind other windows when triggered from MCP while another app was frontmost — now uses the same frontmost raise path as Ask / Companion (`orderFrontRegardless` + delayed re-pokes)

### Breaking

- `propose_send` no longer blocks until Send / Open in Mail / Cancel. It returns immediately with `{ status: awaiting_user, proposalId, expiresAt, message }`. Agents must call `await_propose_send` for the outcome. Re-proposing the same mail while awaiting is a no-op (same id)

## [0.22.0] - 2026-10-31

### Added

- **Secret constants** (Settings → General → **Enable secret constants**, off by default): named values you store locally so agents can insert `[[mg:name]]` placeholders in draft / `propose_send` bodies without ever seeing the value. Control Center → **Secret constants…** catalog (list + detail): CRUD, label / hint (`phone` \| `address` \| `id` \| `other`), optional multiline values, Show/Hide, token preview + Copy, and per-constant **Allowed agents** toggles over the paired-agent roster
- MCP `list_secrets` — returns allowlisted `{ name, label?, hint? }` for the calling agent (never values). Always listed in `tools/list`; errors as disabled while the Settings toggle is off. Empty list when none are allowlisted
- `create_draft` / `update_draft` / `propose_send` accept `[[mg:name]]` in the body when enabled and allowlisted; tool results and agent-facing audit stay tokenized. Propose-send confirm resolves values for you only (orange `<mark>` highlights; subtle “updated” when the value changed since draft); Send / Open in Mail fail closed on unknown or disallowed tokens
- Sealed Application Support catalog plus one Keychain wrapping key (`secret-constants.wrapping-key`). Stored constant values are extra leak-guard patterns when leak guard is on (`secret_constant` reason); allowlisted agents see named markers such as `[redacted:name]`, others see generic `[redacted]`

## [0.21.2] - 2026-10-30

### Changed

- Propose-send context thread mail cards: compact rail keeps subject + `from → to` address pills; expanded (clicked) shows labeled From / To / Cc (when present) / Subject / Date / Attachments (when present), then Open-in-Mail and link chips, then body. Resolver and fetch now pass `to`, `cc`, and attachment filenames for the envelope

## [0.21.1] - 2026-10-29

### Fixed

- Leak guard phone heuristic: skip URL path segment IDs (match preceded by `/`) and orphan-`)` spans with no `(` (e.g. OpenRent-style `…/3090520 )1 Bed…`); keep real phones such as `+44 (0)…`, `+1 (737)…`, and `(44) 01252…`

## [0.21.0] - 2026-10-28

### Added

- Experimental **Propose-send context thread** (Settings → Experimental, off by default): optional MCP `propose_send` `context` `{ casePath, caseLabel?, events[], links? }` (max 40 events). Agent supplies structure; MailGent resolves mail via the store and vault files under a chosen **Personal vault root** (security-scoped bookmark). Confirm dialog grows a left context rail (expandable timeline, private/shared bands, sharp origin corners on cards); vault notes render Markdown with explicit block breaks and bullets
- Propose-send body preview: hover **−** / **+** zoom (50%–150%, same control as Ask), bottom-trailing; Formatted | Raw stays top-trailing

## [0.20.4] - 2026-10-28

### Added

- When an Ask commits an armed Pass/Block rule, other open Asks for the same agent are checked; matching ones re-run grant→rules→Ask (full cover completes silently; partial cover re-prompts only leftover Ask fields)

### Fixed

- Ask confirm/block badges for Attachment content alone (names already On on Scope) no longer drop the content bit when building the confirmed field mask

## [0.20.3] - 2026-10-28

### Fixed

- Leak guard phone heuristic: ignore VAT / company-registry digit runs when a left-context label matches (`VAT No.`, `Registered in England No.`, `Company No.`, `Reg. No.`, trailing `GB`); keep real phones including leading-paren country codes such as `(44) 01252…`
- Access Log `get` Formatted: Attachment Content FileCards show nested **Preview** (opens the file from Mail); chip-row Preview still opens Companion Read. One shared note under the list when content was not delivered as part of that get call

## [0.20.2] - 2026-10-28

### Fixed

- `propose_send` From: resolve the requested `sender` against Mail’s live account emails, set From as Mail expects (`Name <email>` when available), and fail closed if Mail would keep the default account — no silent send from another identity
- `propose_send` From: Gmail / Googlemail local-part dots are equivalent on the MCP allow-list and when matching Mail’s live identities (e.g. `mar.kuj.cv@gmail.com` ↔ `markujcv@gmail.com`); delivery still sets Mail’s exact configured address

## [0.20.1] - 2026-10-27

### Added

- Settings → General → **Reveal accounts with no placements** (off by default). When on, `list_accounts` includes identities with empty `placements`, and those emails may be used as `propose_send` `sender`.

### Breaking

- By default, `list_accounts` omits accounts with no grant-filtered placements (no identity leak via empty placements). `propose_send` `sender` validation uses the same filtered catalog.

## [0.20.0] - 2026-10-27

### Added

- MCP `propose_send` — agent proposes a plain new message (`to`, `subject`, `body`, optional `cc` / `bcc` / `sender`); Settings → General → **Allow agents to propose sending mail** (off by default). Confirm dialog (~560×620, resizable): envelope card fills to the footer; hover the body for Access Log–style **Formatted** | **Raw** (HTML-looking bodies render in Formatted; Raw is the exact string Mail will get). **Send** | **Open in Mail** | **Cancel** (window close = Cancel). Send / Open in Mail uses Apple Events into Mail.app (Automation permission) with plain `content:` (preview-only HTML). Returns `{ outcome: send | opened_in_mail | cancelled }`. No attachments or reply threading. `sender` must match a `list_accounts` email (case-insensitive), including accounts with empty placements.
- MCP `list_accounts` — nested catalog of Mail identities (`accountID`, `displayName`, `email`) with grant-filtered `placements` per account; empty `placements` means no read grant for that agent (identity still disclosed so agents can pick a From address)

### Breaking

- MCP `list_placements` removed (no shim); use `list_accounts`. Response shape is `{ accounts: [{ accountID, displayName, email, placements }] }` instead of a flat placement list. Audit kind is `listAccounts`.

## [0.19.0] - 2026-10-27

### Added

- Access Log leak detail: click the purple leak badge (message meta, or Subject / Body after Ask chips) to open a detections panel between the meta row and the message card; field badges filter to that field. Rows show numbered original → replacement with field (`Body:N` when known), rule, and mode badges (`eye.slash.fill` / `arrow.left.arrow.right` / `shield.slash.fill`); redacted hits use a solid purple `[REDACTED]` chip. Body hit line numbers are stored on new audit detections.

### Fixed

- Leak guard phone heuristic: ignore date-like runs (`26-10-2026 14`), decimal ranges (`12.71 - 12.71`), and bare long IDs (`+286623088411329`) that the loose digit pattern over-matched
- Leak guard credit-card heuristic: require a passing Luhn check so meeting/account IDs are not treated as cards
- Leak guard password patterns: redact only the secret value after `password`/`passwd`/`secret`; whole `token=…` assignments still redact as before

## [0.18.0] - 2026-10-26

### Added

- Remember Ask: **30 days**, **1 year**, and **forever** windows; timed and forever decisions persist in local `ask-decisions.json` across relaunches (Until MailGent quits stays memory-only). Forgetting an agent or clearing the cache rewrites the file

## [0.17.0] - 2026-10-26

### Added

- Grant Desk matcher chips: copy value to the pasteboard, or append the matcher onto another Pass/Block rule (same From or Subject field); available in view and edit
- Grant Desk flags duplicate matchers in a rule (same mode + value) with orange chip chrome and a warning mark

## [0.16.4] - 2026-10-25

### Changed

- Access Log field badges: live Ask uses `questionmark.circle.fill` (not plain `?`); remembered clock mark sized/padded to match

## [0.16.3] - 2026-10-25

### Added

- Access Log marks Remember Ask reuse with `clock.arrow.circlepath` (green allow / red block): list-row chip, field badges, and Formatted “user allowed (cached)” / “user blocked (cached)”; live Ask stays `?` / `questionmark.circle.fill`

## [0.16.2] - 2026-10-25

### Fixed

- DMG install row: align **Open MailGent** icon slot with the drag-row icons (matched padding/border; Finder overlay Y)

## [0.16.1] - 2026-10-25

### Fixed

- DMG **Open MailGent** alias: set Finder alias bit (`SetFile -a A`) when staging so CI builds are double-clickable (0.16.0 showed a blank icon and “used by macOS”)

## [0.16.0] - 2026-10-25

### Added

- Land Ask line on `main`: concurrent Ask windows, status-menu Access requests, rules-from-Ask (variant G), Remember Ask decisions, Ask address stack / Enable on / Attachment-content rule defaults (shipped earlier as 0.11.6–0.13.2 on `feat/rules-from-ask`)

### Fixed

- DMG **Open MailGent** alias survives CI: do not delete the staged bookmark before remaking when `/Applications/MailGent.app` is missing (empty step 2 on 0.15.0)

### Changed

- Latest binary includes Ask product work together with pretty DMG + Open MailGent (0.14.0–0.15.0)

## [0.15.0] - 2026-10-25

### Added

- DMG **Open MailGent** Finder alias (launches the app from Applications after drag-install)

### Changed

- DMG install row: drag → Applications (2/3) beside Open MailGent (1/3)

## [0.14.0] - 2026-10-25

### Added

- Pretty DMG install window: drag **MailGent** → **Applications**, plus short Gatekeeper text (no helper shortcuts / screenshot frags)
- Install / Gatekeeper docs in README and release notes match the DMG steps (`docs/agents/pretty-dmg.md`)

### Changed

- Retagged this ship as **0.14.0** (retracted a colliding `v0.12.0` on `main`; `0.12.1`–`0.13.2` already existed on `feat/rules-from-ask`)

## [0.13.2] - 2026-10-22

### Fixed

- Ask → Pass/Block field defaults keep **Attachment content** when Attachment names were already On on Scope (and therefore not in the Ask label list). Names are set On on the rule mask as the required carrier bit so a later matching `get` does not prompt again for content.

### Added

- Ask **Edit rule** pane: **Enable on** — This mailbox (default) or This account · all mailboxes — so the written rule attaches where you expect for that agent.

## [0.13.1] - 2026-10-21

### Changed

- Ask envelope **From** / **To** / **Cc**: when the display name and address badge do not fit on one line, stack them (name on the first line, address on the second). The **Add to rule** control stays aligned with the first line.

## [0.13.0] - 2026-10-20

### Added

- **Remember Ask decisions** in Settings (off by default; shown when conditional prompts are on). Reuses Allow / Block per field for the same message within a validity window (15 minutes / 1 hour / 24 hours / until quit). Default share is this agent only; optional All agents. New Ask fields still prompt. Pass/Block overlays still win first. Forgetting an agent clears its cache entries.

## [0.12.1] - 2026-10-20

### Added

- Ask dialog can optionally **create or update a Pass/Block rule** from Subject / From **Add to rule** picks. The right pane swaps to the rule editor; **Allow** or **Block** writes the shared rule when armed and enables it for the prompting agent on that account and placement only. Closing the window still blocks this read without writing a rule.

## [0.11.7] - 2026-10-19

### Fixed

- Leak guard no longer quits the app when a redaction match follows an emoji or other character that uses more than one UTF-16 unit. The match is still redacted in place.

## [0.11.6] - 2026-10-19

### Added

- Status menu **Access requests** while prompts are waiting: the count, one agent / subject row per request, and **Block** / **Allow** on each row. A circular **?** is the only selection mark. Clicking the rest of the row raises that window and does not decide it.

### Changed

- Concurrent Ask prompts each open their own **Email access request** window. Allow, Block, or closing one window decides only that request.
- Opening the menu-bar icon raises every pending access-request window without taking focus. Closing the menu leaves the selected window in front.
- The menu-bar icon accessibility label counts “access request” / “access requests”.


## [0.11.5] - 2026-10-15

### Fixed

- Ask **Allow / Block** no longer go dead after a backlog of queued prompts. Finishing one Ask no longer leaves a window that delayed “keep visible” work could resurrect with buttons that do nothing; queued prompts keep the same window and swap content instead of flashing out and back.

## [0.11.4] - 2026-10-15

### Fixed

- MCP `get_attachment` honors Attachment Content **Ask**: Allow writes a temp path; Block returns `not_granted` with a clear note. A later `get_attachment` on the same message reuses that decision (no second prompt).
- Unknown attachment filenames return `not_available` immediately (no Ask prompt), even when Attachment Content is blocked on Ask for the message.
- Access Log / Companion **Preview** still opens the file for you when the agent is denied or the attachment is too large; the note under the card explains the agent-side restriction.

## [0.11.3] - 2026-10-14

### Fixed

- Grant Desk field chips cycle Off → Ask → On → Off again. Turning Attachment Names Off while Content was Ask/On no longer resurrects Names to On (Content clears instead).

## [0.11.2] - 2026-10-12

### Fixed

- Ask Body preview for HTML-only mail (common marketing messages) now derives plain text from HTML instead of showing empty.
- Ask dialog stays a compact popup (height capped ~560pt); the left column scrolls instead of growing toward full-screen.

### Changed

- Ask window title is **Email access request** (was Field Access Request).
- Ask help row: larger centered `?` + callout “{agent} wants access to the email below” with More / Less.
- HTML-only Body status is an orange outline **HTML only** badge on the Body title row (not prepended into the preview text).

### Added

- Ask message preview canvas: floating − / + zoom (default 75%, 50%–150%).

## [0.11.1] - 2026-10-10

### Added

- Menu bar and Dock show a red badge with the count of pending Ask prompts (open dialog plus queued).

### Fixed

- Ask prompts no longer auto-Block a prior open dialog when the agent fires concurrent `get`s — later prompts wait their turn so Allow / Block matches what you clicked.

## [0.11.0] - 2026-10-08

### Added

- Grant Desk **Ask** field mode — cycle Off → Ask → On; when Ask is on and conditional prompts are allowed, MCP `get` shows an on-device Allow / Block dialog with message preview before disclosing those fields.
- Settings → General → **Allow conditional access prompts** (off by default). When off, Ask fields show and act as Off; saved Ask choices return when you turn it back on.
- Access Log list-row chips for Ask allow / block (`questionmark.circle.fill`) and Pass / Block rule hits (`checkmark.circle.fill` / `xmark.circle.fill`); field chips in the preview use the same filled-circle size.

## [0.10.3] - 2026-10-06

### Changed

- Rules are shared definitions (no per-rule agent list). Scope/Access chips enable a rule per agent on a placement; overlays apply only for that agent’s enablement. Legacy shared enablements expand to each paired agent on load.

## [0.10.2] - 2026-10-06

### Changed

- Control Center agent cards: MCP mark in the header; divider above Show MCP config; Show/Hide Bearer on the config row; labels say Show/Hide MCP config.

## [0.10.1] - 2026-10-06

### Changed

- Control Center agent cards: Bearer stays redacted; Show config disclosure; Copy Bearer / Copy MCP config; revoke asks for confirmation; grant count sits on the listen line.
- Access health / menu bar: paired agents show as glyphs instead of a single label.
- Access Log Formatted Response for scalar tools (`status`, ingest, `open_in_mail`) uses the same smaller caption type as Formatted Request.

## [0.10.0] - 2026-10-06

Follows **0.8.2** (**0.9.0** was skipped). Notes below are the full user-facing delta for that jump.

### Added

- MCP `get` returns `mailURL` (`message://…`) and `internetMessageID` when the message has an RFC Message-ID, so agents can hand the human an Apple Mail deep link (fail closed when the header is missing).
- MCP `open_in_mail` — open a granted message in Apple Mail from the MailGent process (`NSWorkspace`), same path as Companion Open in Apple Mail. Args match `get`; fails closed when Message-ID is missing or the opener is unavailable. Off by default; enable in Settings → General → **Allow agents to open messages in Apple Mail**.

### Fixed

- MCP `status` works while the index is still binding (no gateway yet), matching the tool’s documented indexing progress response.

## [0.8.2] - 2026-10-04

### Changed

- Pass Desk rule tags: tighter vertical alignment for the mode chip and value, slightly roomier corner radius on each rule row.

## [0.8.1] - 2026-10-04

### Fixed

- Release builds no longer plant or default to fixture mail — live Mail only. Fixture source remains available in Debug builds for local development.

## [0.8.0] - 2026-10-04

### Added

- Access Log Formatted Response preview — `get` shows a flat `MessageAccessCard` with Preview + Open in Apple Mail; `search` / `list` / `listNew` use `SearchResultCard` hits; `get_attachment` uses an attach-for row + `FileCard` with fail-closed Preview for denied / missing / too-large.
- Access Log Request/Response mode chrome: Formatted (default) plus JSON Pretty / Raw (picking Pretty or Raw selects JSON).

### Changed

- Access Log Formatted Response stays truth-first (only fields/bytes the agent received); Preview and Open in Apple Mail are Access Log affordances on top. Companion Read MIME Pretty/Raw and attachment rows are unchanged.
- Access Log message/search cards no longer open Companion Read on body tap — only the Preview button does (`get` / search / list open Companion Read; `get_attachment` Preview re-exports the file).
- Access Log secondary actions (Preview, Open in Apple Mail) are icon-only and expand to icon + label on hover.
- Access Log Request/Response mode chrome only raises the active choice (Formatted, or JSON Pretty/Raw).
- Open in Apple Mail uses the SF Symbol `arrow.up.right.square` (hierarchical), matching Preview’s `eye`.

## [0.7.0] - 2026-10-03

### Added

- Open in Apple Mail — Companion Read and Access Log message preview open the selected message via `message://` using its RFC Message-ID (fail closed when the header is missing).
- Shared secondary-action chrome (icon + label) for handoffs; Access Log `attach` rows label the handoff **Open message in Apple Mail** so it is clear the parent email opens, not the file.

## [0.6.0] - 2026-10-03

### Added

- MCP `get_attachment` — when Scope allows the message and grant fields include Attachment Content, writes attachment bytes to a unique local temp file and returns its `path` (25 MiB hard cap; partial/undownloaded → `not_available`). Access Log shows an `attach` row with metadata only (no file bytes).

### Fixed

- Access Log `attach` rows show `attachmentContentAccess` in the list and the delivered filename (or not granted / not available / too large) in Attachment Content, instead of always “none in this response”. Locked legend only appears when a field is actually locked.

## [0.5.1] - 2026-09-30

### Added

- Access Log list chips for effectful Pass/Block applications (green ✓ / red ✗; count only when that polarity hit more than once).
- Access Log message preview tints field chips green/red for Pass-revealed / Block-withheld fields, and marks those sections with the Grant Desk–style rule nick (✓/✗ + letter).
- Grant Desk Access asset list uses compact Pass/Block count badges (circular ✓/✗ + number) and a wider left pane.

### Fixed

- From rule matchers (`ENDS` / `EXACT` / …) now compare against the mailbox address inside `Name <addr@host>`, so domain Passes like `ENDS @ovoenergy.com` fire on real Apple Mail From lines.
- Detached windows no longer flash-close when opened from the menu bar (MenuBarExtra teardown was treated as a traffic-light close while the open click was still the current event).

### Changed

- Rule field application is explicitly a Pass/Block overwrite on the Scope base (`applyOverlays`); UI copy clarifies mailbox allow vs field grant.

## [0.5.0] - 2026-09-30

### Added

- **Rules** — Pass and Block polarity with optional When date windows on already-allowed messages (From/Subject match, AND/OR join, per-agent enablement on Scope placements). Persisted in `rules.json`; Grant Desk Rules tab + Access preview shows via-rule field changes.

### Changed

- Replaces Passes (`passes.json` / Pass types) with Rules (`rules.json` / `GrantRule`). No in-app migration from `passes.json`.


## [0.4.0] - 2026-09-29

### Added

- **Passes** — conditional field green lights on already-allowed messages (From/Subject match rules, AND/OR join, per-agent enablement on Scope placements). Persisted in `passes.json`; Grant Desk Passes tab + Access preview shows via-pass reveals.

## [0.3.1] - 2026-09-28

### Fixed

- Grant saves no longer replace a non-empty `grants.json` with an empty list when pairing an agent or saving an incidental edit. Explicit Clear and agent revoke still remove grants. Rows for an agent id that is not currently paired stay on disk.
- Before a save that shrinks the grant file, the previous file is copied to `grants.json.bak`.

### Added

- Grant load and save logging (`[MailGent][grants]`) with file size, decode errors, per-agent counts, placement keys, and the reason for each write. No message bodies or pairing credentials.

## [0.3.0] - 2026-09-04

### Added

- **Multi-agent pairing** — Pair Cursor and Pair Grok Bot as independent machine-local agents on the same loopback MCP URL (distinct Bearers).
- Companion **half-width agent cards** (2-column grid) with per-agent snippet, revoke, grant count, and selection for Grant Desk.
- Grant Desk **agent picker**; allows/denies stay per `agentID`. Leak guard policy remains global.
- `GrokMark` asset + `AgentGlyph` support for Grok Bot; Cursor keeps auto-sync into `~/.cursor/mcp.json` (Grok Bot is copyable snippet only).
- `pairing.json` **v2** (agents array + selectedAgentID) with automatic v1→v2 migration; `grants.json` persists the union of all agents’ grants.

### Changed

- Startup restores all persisted agents; auto-pairs **Cursor only** when none exist. Revoke no longer re-pairs another agent.
- Menu bar / status shows selected name, or `N agents` when more than one is paired.
- Grok pairing label is **Grok Bot** (existing `Grok` entries migrate on restore). `GrokMark` uses macOS-style rounded corners.
- Access log success icon for a zero-result search, list, new, or placements call is secondary grey; hits with results stay green.

## [0.2.0] - 2026-08-31

### Added

- **Outbound leak guard** — on-device scan of subject and body before paired agents receive mail; opt in per placement in Grant Desk → Scope.
- Grant Desk **Privacy** tab: built-in detectors (API keys, JWT, password patterns, and more), custom literal/wildcard/regex filters, subject/body hit modes (redact spans or block whole field), with expandable info panels matching Scope/Access.
- MCP `get` and list/search summaries expose `subjectAccess` / `bodyAccess` (`granted`, `not_granted`, `sanitized`, `withheld_confidential`), `subjectAccessReason` / `bodyAccessReason` (`grant`, `leak_guard`), and `sanitizedRules` when disclosed.
- Access log shows sanitized spans and withheld fields; hover reveals originals; audit refs record per-hit leak detections for badges and detail.
- Leak guard policy persisted in `~/Library/Application Support/MailGent/sensitive-filter.json`.

### Changed

- Access log leak-guard chrome uses purple (not warning orange); sanitized fields use a purple tint instead of a dashed underline.
- Access log leak-hit badges and detection rows show original → replacement; stealth audits keep human-visible sanitized markers.

## [0.1.9] - 2026-08-28

### Fixed

- Mail timestamps display in local time consistently (access log message cards, Companion Read, status JSON).
- Release DMG launches on install — ad-hoc builds re-sign MailStore and disable hardened runtime so dyld no longer aborts at startup.

## [0.1.8] - 2026-08-28

### Added

- About MailGent window (app menu and menu item between Settings and Quit) with bundled changelog viewer; menu-bar version label opens the changelog directly.

### Fixed

- Settings loopback MCP port field no longer inserts thousands separators (e.g. 8788).
- Changelog viewer renders version sections and bullet lists instead of a single collapsed paragraph.

## [0.1.7] - 2026-08-28

### Added

- `make dmg` / `make release` build `dist/MailGent-<version>.dmg` for GitHub Releases.
- Release workflow on `v*` tags attaches the DMG; release notes warn about Gatekeeper when unsigned.

## [0.1.6] - 2026-08-28

### Added

- Loopback MCP binds on launch; during full reindex, data tools return HTTP 503 with indexing progress (`state`, `indexedSoFar`, `totalHint`, `currentTask`). `status` stays reachable for polling.

## [0.1.5] - 2026-08-28

### Added

- Settings → General → **Loopback MCP port** (default 8788); listener rebinds and Cursor `mcp.json` URL updates when changed.

## [0.1.4] - 2026-08-28

### Fixed

- MCP `get` returns plain text for HTML-only messages (tags stripped) when no plain part exists.
- Default loopback MCP port moved from 8787 to 8788 to avoid clashing with Cursor OAuth callbacks.

### Changed

- MCP tool descriptions clarify that `search`, `list`, and `list_new` return headers only; use `get` to read body.

## [0.1.3] - 2026-08-28

### Changed

- Menu **Changes** chip shows the ingest window as a start–end range with compact duration (e.g. `12:15–12:31 (16m)`).

## [0.1.2] - 2026-08-28

### Changed

- Menu status times use clock + elapsed chips; dates from yesterday or earlier show the calendar date instead of looking like today.

## [0.1.1] - 2026-08-28

### Fixed

- Incremental ingest reports arrivals vs removals (`+44 −2277 → −2233`); Trash/Junk copies are no longer counted as new mail.

### Added

- MCP `list_new` tool — list messages from the last ingest pass only (same header shape as `list` / `search`).

### Changed

- README and PRIVACY describe Mail access as readable `~/Library/Mail` (Full Disk Access or chosen folder), not FDA-only wording.

## [0.1.0] - 2026-08-24

First tagged alpha (`v0.1.0-alpha.1`).

### Added

- Apple Mail `.emlx` local-read from `~/Library/Mail` with on-device SQLite FTS.
- Loopback MCP on `127.0.0.1:8787` for one paired `machine-local` agent.
- Grant desk: account/mailbox scope, From/To/date filters, deny carve-outs, field caps (Cc, body, attachments).
- Append-only access log with grant-aware detail and exact MCP JSON captured per call.
- In-memory MailGent-owned draft ledger (not written into Mail.app).
- MCP tools: `search`, `list`, `list_placements`, `get`, `status`, `update`, `create_draft`, `update_draft`, `set_source`.
- `bodyAccess` on `get` when the grant denies body.
- Inline MIME attachment metadata on `get`.
- Apache-2.0 license, NOTICE, and honest README/PRIVACY for the alpha slice.
