# MailGent

**0.30.0 alpha** — Let AI help with your email — without handing over your inbox. MailGent is a gatekeeper between Apple Mail and your AI agents: Cursor and Grok talk to it over local MCP, you choose the slice they can see, secrets are redacted on-device, and every request is logged.

**Early alpha.** Local Apple Mail read, per-agent grants, Ask prompts, leak guard, secret constants, and a full access log work today. Agents can draft, and (when you enable it) propose a send you confirm in MailGent before Apple Mail sends. They cannot delete. Gmail/Yahoo and remote agents are not in this build.

**Interactive demo:** [demo.html](https://marotron.github.io/MailGent/demo.html) — watch one agent request walk through Scope → Fields → Rules → Leak guard.

## Screenshots

Gallery still shows **v0.8.2** captures for core surfaces. Ask, Access requests, Remember Ask, and Settings have moved since then — re-capture with `make screenshots` when you next refresh the set. Extra stills (Settings, About, Companion Read, Access Log Formatted) are linked below.

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/menu-bar.png" alt="Menu-bar status"><br><b>Menu bar</b> <i>(v0.8.2)</i> — access, last ingest, connected agents, last agent call.</td>
    <td width="50%"><img src="docs/screenshots/control-center.png" alt="Control center"><br><b>Control center</b> <i>(v0.8.2)</i> — access health, ingest stats, one card per paired agent.</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/grant-desk-scope.png" alt="Grant Desk Scope"><br><b>Grant Desk · Scope</b> <i>(v0.8.2)</i> — allowed placements per agent, field caps, leak guard.</td>
    <td><img src="docs/screenshots/grant-desk-access.png" alt="Grant Desk Access"><br><b>Grant Desk · Access</b> <i>(v0.8.2)</i> — per-placement fields, presets, preview with leak guard applied.</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/grant-desk-rules.png" alt="Pass and Block rules"><br><b>Shared · Rules</b> <i>(v0.8.2)</i> — Pass / Block overlays by From and Subject.</td>
    <td><img src="docs/screenshots/grant-desk-privacy.png" alt="Leak guard detectors"><br><b>Shared · Privacy</b> <i>(v0.8.2)</i> — built-in detectors, custom filters, hit modes.</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/access-log.png" alt="Access log"><br><b>Access Log</b> <i>(v0.8.2)</i> — every agent call, with leak-guard and rule hit counts.</td>
    <td><img src="docs/screenshots/access-log-formatted.png" alt="Access log Formatted response"><br><b>Access Log · Formatted</b> <i>(v0.8.2)</i> — truth-first card of what the agent received (Preview / Open in Apple Mail).</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/access-log-json-pretty.png" alt="Access log JSON Pretty"><br><b>Access Log · JSON Pretty</b> <i>(v0.8.2)</i> — exact response the agent received.</td>
    <td><img src="docs/screenshots/settings-general.png" alt="Settings General"><br><b>Settings · General</b> <i>(v0.8.2)</i> — loopback port, agent open-in-Mail, conditional Ask (Remember Ask is newer).</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/settings-access.png" alt="Settings Access"><br><b>Settings · Access</b> <i>(v0.8.2)</i> — mail folder / Full Disk Access, purge access log.</td>
    <td><img src="docs/screenshots/about.png" alt="About MailGent"><br><b>About</b> <i>(v0.8.2)</i> — version + bundled changelog.</td>
  </tr>
</table>

More in [`docs/screenshots/`](docs/screenshots/) (including Companion Read and JSON Raw). Personal data in the screenshots (addresses, account IDs, search terms) is replaced with sample values.

## Features

What this alpha can do today. Fold new `CHANGELOG` items into the matching section on each bump.

### Local mail

- Reads Apple Mail on your Mac (`.emlx` under `~/Library/Mail`) — nothing is uploaded by MailGent
- On-device search index (SQLite FTS)
- Incremental ingest shows arrivals vs removals (e.g. `+44 −2277 → −2233`); Trash/Junk copies are not counted as new
- Optional Settings → General → **Mail sync**: **Ask Apple Mail to fetch when mail looks stale** (off by default; Update / MCP `update` only when the newest indexed message is older than 15 minutes or missing); nested **Open Mail if it isn’t running** opens Mail in the background without bringing it forward. Status briefly shows **Asking Apple Mail to fetch…** then **Checking for new messages…**
- Menu bar and Control Center show access health, last ingest, and last agent call

**Debug builds** can use fixture mail. **Release builds use live Mail only.** Live Mail needs a readable `~/Library/Mail` (Full Disk Access, or Choose Mail Folder…).

### Agents (MCP)

- Pair **Cursor** and/or **Grok Bot** as separate machine-local agents (each gets its own Bearer)
- MailGent stores pairing credentials in macOS Keychain and agent metadata in Application Support.
- Loopback only: `http://127.0.0.1:8788/mcp` — change the port in Settings → General (avoid 8787; reserved for Cursor OAuth callbacks)
- Control Center agent cards: Show / Hide MCP config, Copy Bearer / Copy MCP config, revoke with confirmation; paired agents show as glyphs in the menu bar. **Show agent setup instructions** expands a copyable connection and safe-use guide; **Copy instructions** remains visible when collapsed. The guide contains no Bearer; copy credentials separately.
- Agents talk to MailGent over MCP; MailGent has no built-in AI
- Optional Settings → General → **Allow agents to open messages in Apple Mail** (off by default) enables MCP `open_in_mail`
- Optional Settings → General → **Allow agents to propose sending mail** (off by default) enables MCP `propose_send` (immediate ack with `proposalId`) and `await_propose_send` (soft-wait for outcome) — larger confirm dialog with Formatted|Raw body preview (HTML preview only) and hover **−** / **+** zoom on the body; **Send** / **Open in Mail** / **Cancel** before Apple Mail is touched; never auto-sends. On **Send**, the dialog stays open through Automation handoff (**Sending…** → **Handed to Apple Mail** / refuse with **Try again**); **Done** dismisses after success — do not rely on Mail’s send sound. **Human wait limit** (15m–8h, default 1h; shared with Conditional Ask) shows a live titlebar countdown (`Expires in …`) and expires the proposal with no send. Confirm dialogs raise frontmost like Ask (not left under Cursor). **Envelope guards** (normalized to/cc/bcc/sender/subject; body ignored): same envelope reuses one open confirm while awaiting; after **Send**, bare re-propose returns `already_sent` for the hard-timeout window; another agent on the same open envelope gets `conflict`. Agents should poll `await_propose_send` on the same `proposalId` instead of bare re-proposing. Requested `sender` must match a listed or Gmail-dot-equivalent address and a live Mail identity, or deliver fails (no silent default From)
- Optional outbound attachments: Settings → General → **Allow attachments from** lets you choose one allowed folder, and **Attachment access by agent** enables each agent separately (off by default). A dedicated `~/MailGent/Attachments` is suggested but must be created and approved; earlier 0.27.0 candidates discarded saved folder approvals, so re-add them if needed. `propose_send`, `create_draft`, and `update_draft` accept relative paths within that folder or absolute paths under it; the confirmation shows **Attachments · N**, filenames, sizes, original paths, **Preview**, and remove controls. MailGent stages and checks files before handoff; up to 10 files and 25 MiB total. Apple Mail may use Mail Drop.
- Attachment preparation may return `preparing_attachments` or `attachment_preparation_failed`; await the proposal ID. A different agent cannot await that proposal. **Open in Mail** opens a visible compose with the approved attachments; uncertain handoff returns `delivery_unknown` and blocks automatic retries, so check Apple Mail before retrying.
- Optional Settings → Experimental → **Propose-send context thread** (off by default): `propose_send` may pass `context` so the confirm dialog shows a vault + mail timeline beside the draft (choose a Personal vault root; agent structure, MailGent resolves content; schema/UI may change). Mail cards compact to subject + `from → to`; expand for labeled From / To / Cc / Subject / Date / Attachments (optional rows when present), then Open / link chips and a fixed-height scrollable body (plain text; HTML stripped; length capped so scrolling the rail does not freeze the confirm)
- Optional Settings → Experimental → **Propose-send edit / revise** (off by default): every `propose_send` uses the extended confirm (editable To / Cc / Bcc / subject / body, Ask to look / Ask to revise, draft version history; Send and Open in Mail use the browsed version). Passage pins reach the agent only on Ask to look / Ask to revise — terminal **Send** does not attach `references`. A pin's free-text note stays in `note`; per-reference `instructionText` is chip prose only and is omitted when empty (no `Note: …` echo). When a pin has an instruction chip or note, primary chrome prefers **Ask agent to look** (passage-note Enter submits Look; body Enter still inserts a newline). Empty Cc/Bcc stay hidden until you add them with `+` on From; × clears and hides an optional row. From `+` and Cc·Bcc `×` sit on the same vertical center as the row caption. Context rail still needs Context-thread Experimental plus agent `context`. Replaced secret constants show under the body as `{{mg:name}} → value` for the browsed draft (#78); token pills share the body text baseline
- MCP `list_accounts` lists Mail identities (`displayName`, `email`) with grant-filtered mailbox `placements`; by default only accounts with at least one placement are returned
- MCP `list` / `search` accept optional `accountID`, `placement`, `limit`, and `cursor` (newest-first); scope with `accountID` from `list_accounts` when checking a quiet inbox so busy accounts do not crowd it out
- MCP `status` / `update` include grant-filtered `accounts[{accountID, newestMessageDate, indexedCount}]` so agents can judge per-inbox freshness without inferring staleness from the global `newestMessageDate` alone
- Optional Settings → General → **Reveal accounts with no placements** (off by default) includes empty-placement identities in `list_accounts` and allows them as `propose_send` `sender`
- MCP `get` returns `mailURL` (`message://…`) and `internetMessageID` when the message has an RFC Message-ID (fail closed when missing). Granted plain bodies prefer the HTML alternative when present: `<a href>` for `http` / `https` / `mailto` become Markdown `[label](url)` (other schemes keep the label only), so multipart mail with a link-less `text/plain` still exposes booking/action links
- Optional Settings → General → **Enable secret constants** (off by default) unlocks MCP `list_secrets` and `{{mg:name}}` placeholders in draft / `propose_send` bodies (see Secret constants); legacy `[[mg:…]]` is plain text and is not resolved

### Grants — what each agent may see

- Per agent: which mailboxes, From/To/date filters, deny carve-outs
- Per field: Subject, From, To, Cc, Date, Body, attachments — each **Off**, **Ask**, or **On** (cycle chips through all three)
- When **Allow conditional access prompts** is off, Ask fields show and act as Off; saved Ask choices return when you turn it back on
- Attachment Names Off clears Attachment Content; Content On turns Names On
- Attachment content: when On, `get_attachment` can write a local temp file for the agent (25 MiB cap); when Ask, the same tool prompts Allow / Block for that message

### Ask — approve before sharing

- Set a field to **Ask** when you want a human decision each time (not a standing Yes)
- Turn on **Allow conditional access prompts** in Settings (off by default)
- On MCP `get` / `get_attachment` when Ask is needed, MailGent returns immediately with `{ status: awaiting_user, askId, expiresAt, … }` and opens an on-device **Email access request** dialog (**Allow / Block**) — the HTTP call does not block until you decide. Agents call `await_ask` (soft wait, default **25**s) then re-call `get` / `get_attachment` after `allow`
- Soft timeout never Allow / Block; client disconnect does not dismiss the dialog. Hard wait uses Settings → **Human wait limit** (shared with propose-send; 15m–8h, default 1h): live titlebar countdown (`Expires in …`) and expires without access (`await_ask` → `expired`; never writes Remember). The expired window stays open with a grey **Request expired** banner, Allow / Block / Remember removed, and a footer of only **Close**; the titlebar reads **Expired at HH:MM**. The menu bar **Needs your action** row shows `· Expired` with a **Close** button, and the badge counts it until you press Close
- MailGent keeps at most 50 pending human-action rows (live Asks, live propose-send confirms, and lingering expired Asks). A new request first closes the oldest expired Ask rows as needed. When all 50 are live, no 51st window opens; `await_ask` returns `{ outcome: "queue_full", retryAfterSeconds, oldestExpiresAt, message }`. That outcome is not Block or dismissed and never writes Remember — wait `retryAfterSeconds` and retry
- Same agent + message + Ask fields (and attachment filename when applicable) reuses one `askId` / dialog while pending; after Allow, a short lease lets the re-get succeed without a second prompt
- On MCP `get_attachment` with Attachment Content on Ask, MailGent prompts for that field only; optional **Remember Ask decisions** still applies after Allow/Block when the footer Remember checkbox is left on
- A missing attachment filename returns `not_available` without prompting
- Help row names the agent; expand More for field / Allow·Block detail
- HTML-only Body shows an **HTML only** badge on the title row; plain preview is derived from HTML when needed
- Preview canvas has − / + zoom (default 75%); dialog height stays compact (~560pt max); chrome pad stays under “wants access…” with 0 top margin on scroll content
- Concurrent `get`s each open their own **Email access request** window. Allow / Block decide that request; close / ⌘W is `dismissed` (not Block — never writes Remember; a fresh get re-prompts); hard timeout is `expired`
- Red badge on the menu-bar icon (and Dock when visible) shows how many human actions are waiting (Ask **and** open propose-send confirms)
- The status menu lists them under **Needs your action** (kind-aware rows: Ask as `Agent · subject`, send as `Agent · Send · subject`). When the section is collapsed, the header keeps **Needs your action** and the chevron, and the total count is replaced by count chips — dark for expired Asks, red and green for live Asks. When expanded, compact full-width buttons sit under the header: **Close expired** (only if expired Ask rows exist, dark chip), **Block all** and **Allow all** (only if live Asks exist, red and green chips). Each chip has a thin outline in the menu surface colour. **Close expired** and **Block all** run immediately; **Allow all** first asks **Allow all N pending Asks?** with **Cancel** and **Allow all**. Propose-send rows are never bulk-decided. Ask rows keep **Block** / **Allow**; send rows only raise the confirm. Clicking a row raises that window and does not decide it. Opening the menu raises every pending window without taking focus; closing it leaves the selected one in front
- Optional rule from Ask: Subject / From **Add to rule** picks open a right-pane editor (New or Existing). **Allow** / **Block** writes the rule when armed; close / ⌘W dismisses without writing a rule or Remember
- Armed rule commit rematches other open Asks for the same agent: matching windows recheck (full cover → silent complete; partial cover → new Ask for leftovers only) and pending `await_ask` waiters see `superseded`. Pass and Block both rematch
- Ask rule editor **Enable on**: This mailbox (default) or This account · all mailboxes for that agent
- Pass/Block field defaults from Ask keep Attachment content when names were already On on Scope (names ride along as the carrier bit)
- Long From / To / Cc lines stack display name then address badge when they do not fit side-by-side; **Add to rule** stays on the first line and centers with the name/badge
- Optional **Remember Ask decisions** (Settings; shown when conditional prompts are on): reuse Allow / Block per field for the same message for **15 minutes**, **1 hour**, **24 hours**, **30 days**, **1 year**, **forever**, or **until MailGent quits**. Timed and forever answers persist locally in `ask-decisions.json` across relaunches; until quit stays in memory only. Default share is this agent only; optional All agents. Not a standing grant — new Ask fields still prompt; Pass/Block rules still win first. Forgetting an agent clears that agent’s entries from memory and disk. When Remember is on, the Ask footer shows **Remember for … (this agent)** (checked by default); uncheck to Allow/Block once without writing cache. Intentional Block without Remember does not suppress a fresh Ask on the next get

### Rules (Pass / Block)

- Shared Pass / Block overlays on mail that is already in scope (match From / Subject; optional When date window)
- Enable a rule per agent on a placement in Grant Desk
- From an Ask prompt, create or update a rule via envelope picks; enablement is the prompting agent plus that account and either the Ask mailbox or the whole account (Enable on). Saving that rule also rematches other pending Asks for that agent when the rule can change them
- Matcher chips in the rule editor: copy the value to the pasteboard, or append that matcher onto another Pass/Block rule (same From or Subject field); works in view and edit
- Duplicate matchers in a rule (same mode + value) are flagged with orange chip chrome and a warning mark

### Leak guard

- Optional on-device scan of subject/body before the agent receives mail (opt in per placement)
- Built-in detectors plus your own filters; hits can redact or withhold
- Phone detector skips date-like runs, decimal ranges, bare long IDs (e.g. `26-10-2026 14`, `12.71 - 12.71`, meeting IDs), VAT / company-registry digit runs after labels such as `VAT No.`, `Registered in England No.`, or `Company No.`, URL path segment IDs (digit run after `/`), and orphan-`)` spans with no `(` (e.g. listing titles glued after a markdown-style link close)
- Credit-card detector requires a Luhn check; password patterns redact only the secret value (`password: …`), while `token=…` still redacts the whole assignment
- A match after an emoji (or any other multi-unit character) is redacted in place; that scan no longer quits the app
- When **Secret constants** are enabled, each stored constant value is also scanned as a leak-guard pattern (`secret_constant`); allowlisted agents see `[redacted:name]`, others see `[redacted]`
- Access Log records per-hit originals (and body line numbers on new entries) so you can inspect what was redacted or replaced

### Secret constants

- Settings → General → **Enable secret constants** (off by default); manage names and values in Control Center → **Secret constants…**
- You define named constants (snake_case names, optional label / hint, single- or multiline value); values stay on your Mac (sealed Application Support catalog + Keychain wrapping key)
- Per-constant **Allowed agents** toggles over the paired-agent roster — permission only; values are never duplicated per agent
- MCP `list_secrets` returns allowlisted `{ name, label?, hint? }` only (never values); always present in the tool catalog, errors while the master toggle is off
- Allowlisted agents may put `{{mg:name}}` in `create_draft` / `update_draft` / `propose_send` bodies; agent-facing results stay tokenized; legacy `[[mg:…]]` is not resolved
- Propose-send confirm resolves placeholders for you (orange highlights / baseline-aligned value pills; fail closed on unknown tokens); the extended confirm also lists replaced constants under the body (`{{mg:name}} → value`). Send / Open in Mail deliver the real values to Apple Mail only

### Access log

- Every agent tool call is logged with exactly what the agent received (sanitized / withheld overlays), including `list_secrets`, `await_propose_send`, and `await_ask`
- **All**, **Zen**, and **Monk** views: expand linked calls and repeated searches/lists in a second lane; Zen and Monk keep the same order and Monk dims unrelated rows. **Select for Agent** copies individual calls or a whole group (diagnostic summary or recorded requests/responses). **Call order** puts the time between spread-out group members in the lane column, turned 90 degrees along the lane line. In **Zen**/**Monk** the focused row shows a pale blue tint with a coloured left bar (group members share the tint); **All** tints the focused row only
- Left list shows bare Ask states (`awaiting_user`, `allow`, `block`, `expired`) without the full Ask UUID and account rows from **INBOX** without the Account UUID (hover chips still show the full IDs; the right-panel JSON and search by full ID are unchanged); timestamps at the end of each row print in full instead of truncating to `...Dec`
- Local Ask diagnostics keep a bounded history of field-level decisions with pseudonymous identifiers. Attachment Content uses the same **Remember Ask decisions** settings as other fields.
- MCP tester History lets you select calls and copy their requests and responses for an agent to investigate
- Formatted `list_secrets` shows a compact Secret constants list (one line each; expand one at a time for label/hint; sidebar `N secrets`) — values are never logged
- Soft `await_propose_send` / `await_ask` `awaiting_user` polls are omitted by default; Settings → Access log → **Log soft-wait polls** (when propose-send is on) logs them too. Terminal await outcomes and errors always appear (as type `await_propose_send` / `await_ask`)
- Propose-send rows show a short `proposalId` chip, clearer `status · outcome` compact responses, and call duration labels
- Human propose-send decisions (cancel / send / open in Mail / expired) are logged on the confirm as type `propose_send` as soon as you act — even if the agent never calls `await_propose_send` (await still adds a separate receipt row)
- An uncertain Apple Mail handoff reports `delivery_unknown` and retains the duplicate guard; it does not automatically retry or claim a successful send
- Request / Response modes: **Formatted** (default), **JSON Pretty**, or **JSON Raw**
- List chips for Ask allow/block and Pass/Block hits; Preview and Open in Apple Mail from the log (Companion Read and Access Log use the same Open in Apple Mail handoff when Message-ID is present)
- Remember Ask reuse uses a clock-arrow mark (`clock.arrow.circlepath`) instead of the live Ask `questionmark.circle.fill` — list chips, field badges (optically padded), and Formatted “user allowed (cached)”; same green allow / red block colors
- Leak badge on Formatted get / expanded search cards toggles a detections panel (message-level = all hits; Subject / Body compact badges filter to that field). Rows: numbered original → replacement with field (`Body:N` when known), rule, and mode badges; redacted hits use a solid purple `[REDACTED]` chip
- Attachment **Preview** still opens for you when the agent was denied or the file is too large; the note under the card is about agent delivery, not your preview
- On Access Log `get` Formatted, Attachment Content FileCards also show nested **Preview** (file from Mail); chip-row Preview still opens Companion Read; one shared note under the list when bytes were not part of that get call
- Agents cannot edit the log; you can delete all entries, or entries older than 24 hours, in Settings

### Companion

- About MailGent (app menu / menu item) with bundled changelog; menu-bar version label opens the changelog
- About / menu bar / MCP `serverInfo.version` share one SemVer label (`MailGentVersion`); while dogfooding a line they may show `X.Y.Z-rc.N` before ship (Apple marketing string stays plain `X.Y.Z`)
- Companion Read: Open in Apple Mail for the selected message when it has an RFC Message-ID

### Drafts

- Agents can create/update drafts in a MailGent-owned ledger (in memory)
- Drafts stay in MailGent and show in the Access Log. Draft attachments use the same approved folder and per-agent permission as send proposals.
- With **Allow agents to propose sending mail** on, `propose_send` acknowledges the request and opens a confirm dialog (Formatted|Raw preview with hover zoom and optional approved attachments); the confirm counts toward the menu-bar **Needs your action** badge. The agent calls `await_propose_send` for `{ outcome }` (or still-waiting / expired / `queue_full` when 50 human-action rows are already live). Same envelope (to/cc/bcc/sender/subject) reuses one open confirm; after **Send**, bare re-propose returns `already_sent` for the hard-timeout window. **Send** reports Automation handoff in-dialog; **Open in Mail** opens a visible compose. Neither path is SMTP from MailGent. From is resolved against Mail’s live accounts and fails closed if it would not stick. For an uncertain handoff, check Apple Mail instead of automatically retrying.
- With **Propose-send edit / revise** Experimental on, that confirm is always the extended editable shell (pins, Ask to look / revise, draft history; empty Cc/Bcc hidden behind From `+`, × to remove) whether or not a context rail is present. Pins ride only on look/revise; `outcome: send` is terminal and does not carry passage `references`
- With **Secret constants** on, draft and propose-send bodies may include `{{mg:name}}` placeholders; confirm UI resolves them for you (agent results stay tokenized); extended confirm shows the replaced strip for the browsed draft
- With **Propose-send context thread** on, optional `context` adds an expandable left rail of mail and Personal-vault notes/logs (Markdown rendered for vault detail; private bands; max 40 events). Mail rows use compact `from → to` until selected, then a labeled envelope (Cc and Attachments only when present) above a fixed-height plain-text body pane (HTML stripped / soft-capped so expand + scroll stays responsive)

### Install (DMG)

- Pretty Finder install window: drag to Applications, optional Keychain guidance for Secret constants, and Gatekeeper instructions. The path bar is hidden when Finder permits it; the layout still has room if Finder keeps it visible, and the window always reserves path-bar height with extra bottom padding so the Keychain **Always Allow** line is never cropped
- **Open MailGent** Finder alias in the DMG launches the app from Applications after drag-install (CI builds set the Finder alias bit so the icon and double-click work; Open slot aligns with the drag-row icons)
- Background is Retina-scaled so the guide fills the DMG window on HiDPI displays

## Not working yet

Do not advertise these as shipped:

- Gmail/Yahoo OAuth
- Unattended send, move, or trash (propose_send is confirm-only for new plain messages)
- Approval queue list
- Persisted drafts

## Requirements

- macOS 14+
- Xcode 16 / Swift 6
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)
- Apple Mail with mail already downloaded
- Access to `~/Library/Mail` (sandbox is off; [`MailGent.entitlements`](MailGent/MailGent.entitlements) is empty). Full Disk Access is one way; Choose Mail Folder… is enough for messages. Enable FDA if account names stay as UUIDs (`~/Library/Accounts`).

## Install / run

```bash
brew install xcodegen
make test
make run
make xcode
```

Menu bar only (`LSUIElement`). Settings → Access → Recheck, Open Full Disk Access, or Choose Mail Folder…

### Running tests

`make test` runs two steps you can also run separately:

```bash
make build-for-testing      # regenerate project + compile app and test bundles
make test-without-building  # run tests from the last build (fast re-run)
```

Run these from a normal terminal. Inside a sandboxed shell, the test run can fail with `Failed to prevent system sleep during UI testing. Error code: -536870199`. Details: [`docs/agents/ci-cd.md`](docs/agents/ci-cd.md#what-make-test-is).

## Release (DMG)

**Versioning (0.x alpha):** while the app is `0.x`, a breaking change bumps **MINOR** (e.g. `0.23.4` → `0.24.0`) and is listed under `### Breaking` in `CHANGELOG.md`.

Build a Release `.dmg` locally (output: `dist/MailGent-<version>.dmg`, version from `project.yml`):

```bash
make dmg             # package only
make release         # run tests, then package
make screenshots     # DEBUG: fixture + demo grants/rules (capture locally)
make screenshots-ci  # DEBUG: same, auto-write PNGs under dist/screenshots/
```

**CI:** pull requests and pushes to `main` run `make test` on GitHub Actions ([workflow](.github/workflows/ci.yml)). Full where/when map (tests + Release): [`docs/agents/ci-cd.md`](docs/agents/ci-cd.md).

Capture README / `docs/screenshots/` images **locally** with fixture fake data (`make screenshots`). Release tags strip screenshot-only scaffolding before the DMG. Full screenshot workflow: [`docs/agents/screenshots.md`](docs/agents/screenshots.md).

For Gatekeeper-safe distribution, set before `make dmg`:

```bash
export MAILGENT_SIGN_IDENTITY='Developer ID Application: …'
export MAILGENT_NOTARY_PROFILE='mailgent-notary'   # `xcrun notarytool store-credentials`
```

**GitHub Release:** push tag `vX.Y.Z` matching `MARKETING_VERSION` (e.g. `v0.1.8` for `0.1.8`). The [Release workflow](.github/workflows/release.yml) strips screenshot helpers, runs `make test`, builds the DMG, publishes a **pre-release** titled **`X.Y.Z alpha`**, and attaches the disk image. Notes start with that version’s section from `CHANGELOG.md`, then the install text in [`.github/RELEASE_BODY.md`](.github/RELEASE_BODY.md). Screenshots (e.g. DMG install guide) appear only when that CHANGELOG window changed them. Optional repo secrets: `MAILGENT_SIGN_IDENTITY`, `MAILGENT_NOTARY_PROFILE`.


```bash
git tag -s v0.1.8 -m "0.1.8 alpha"   # signed annotated tag → GitHub Verified
git verify-tag v0.1.8
git push origin v0.1.8
```

**Gatekeeper** (unsigned / ad-hoc DMGs on other Macs):

1. Drag **MailGent** → **Applications**, then double-click **Open MailGent** (or open from Applications)
2. If *Not Opened* (optional): click **Done** → **System Settings** → **Privacy & Security** → **Open Anyway** → confirm → Touch ID / password

The DMG window shows the same steps. GitHub Release notes repeat them ([`.github/RELEASE_BODY.md`](.github/RELEASE_BODY.md)). Agent notes: [`docs/agents/pretty-dmg.md`](docs/agents/pretty-dmg.md).

`make prototype-accounts` is a **dev CLI**, not part of the `.app`.

## Pair agents

In the companion, **Pair Cursor** and/or **Pair Grok Bot**. Same loopback URL (Settings → General for the port); each agent gets its own Bearer. Control Center cards expose Show MCP config, Copy Bearer / Copy MCP config, and revoke. Grok Bot shows a copyable MCP snippet for the host to wire itself. Grants are independent per agent in Grant Desk.

On first launch with no saved pairing, MailGent pairs **Cursor** automatically. If `~/.cursor/mcp.json` exists, MailGent writes (and on revoke removes) a `mailgent` entry with the loopback URL and Cursor's Bearer. A new agent has no grants, so it sees no mail until you allow mailboxes in Grant Desk.

Tools: `search`, `list`, `list_new`, `list_accounts`, `get`, `get_attachment`, `await_ask`, `open_in_mail`, `propose_send`, `await_propose_send`, `create_draft`, `update_draft`, `list_secrets`, `status`, `update`, `set_source`. `list_accounts` returns Mail identities (`displayName`, `email`) with grant-filtered `placements` — by default only accounts with placements; empty-placement identities appear only when Settings → **Reveal accounts with no placements** is on (then usable as `propose_send` `sender`). `list` / `search` accept optional `accountID` / `placement` / `limit` / `cursor` and return newest-first. `status` / `update` include grant-filtered `accounts[].newestMessageDate` for per-inbox freshness (and `update` may ask Apple Mail to fetch first when Settings → **Mail sync** is on and the index looks stale). `get` may include `mailURL` / `internetMessageID` when Message-ID is present; granted bodies prefer HTML when available and rewrite safe anchors as Markdown `[label](url)`. When Conditional Ask is needed, `get` / `get_attachment` return `{ status: awaiting_user, askId, expiresAt, … }` immediately — call `await_ask` (soft wait; hard limit from Settings), then re-call `get` / `get_attachment` after allow. If 50 human-action rows are already live, `await_ask` / `await_propose_send` return `queue_full` with `retryAfterSeconds` instead of opening another window. `open_in_mail`, `propose_send` / `await_propose_send`, and `set_source` stay off unless Settings allows them. `propose_send` returns a `proposalId` and a status such as `awaiting_user` or `preparing_attachments` (or `already_sent` / `conflict` for envelope guards); call `await_propose_send` for the human outcome or attachment preparation failure — do not bare re-propose the same envelope. `outcome: send` is terminal and does not include passage rewrite `references` (those appear on `revise_requested` / `attention_requested` only). `list_secrets` lists allowlisted secret-constant names (never values) when Settings → **Enable secret constants** is on; `create_draft` / `update_draft` / `propose_send` may then use `{{mg:name}}` in the body (not `[[mg:…]]`). When Settings → Experimental → **Propose-send context thread** is on, `propose_send` accepts optional `context` `{ casePath, caseLabel?, events[], links? }` (ignored when the toggle is off).

## License

SPDX `Apache-2.0`. See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).

The names “MailGent” and the MailGent logos are trademarks of the copyright holder. Apache-2.0 does not grant trademark rights. Forks must rename.

Official alpha binaries are distributed through GitHub Releases. Builds without personal Developer ID signing and notarization credentials are ad-hoc signed and not notarized. A Homebrew cask is **planned later** from a notarized release — not this alpha. No placeholder sha256.

## Warranty

Software is provided **AS IS**, without warranty of any kind, including fitness for a particular purpose. Mail may be lost or shown incompletely (partial `.emlx` files). This alpha does not mutate Apple Mail’s on-disk store. Time Machine or your provider’s Trash is your backstop, not a restore promise. Paired agents have their own practices — see [`PRIVACY.md`](PRIVACY.md). This license does not override consumer law where that law applies.

## Privacy

Device-first. See [`PRIVACY.md`](PRIVACY.md). Runtime data lives under `~/Library/Application Support/MailGent/`. Revoke pairing anytime.

## Roadmap

From the locked v1 spec and first-ship maps, not new invention:

- **Next train:** Gmail + Yahoo OAuth (keep local-read as a source). Yahoo commercial OAuth is still pending.
- Mutation approval queue (send, move, label, archive, flags)
- Soft delete → Trash (agent-proposeable + human). Hard/permanent delete per spec (stronger confirm; agent exposure as locked in ticket 08)
- Persistent draft ledger + companion draft UI; still no Apple Mail store writes on local-read
- Pairing polish, grant expiry, smart-folder selectors, Touch ID audit purge
- Menu bar icon polish (current SF Symbol status item; final mark and pulse animation TBD)
- Personal Apple Developer Program → Developer ID + notarized GitHub Release (Gatekeeper-friendly binary outside the App Store; ticket 16 still open). Mac App Store is hostile to `~/Library/Mail`
- In-app updates via Sparkle (check GitHub Releases, notify, user chooses to install)
- Homebrew cask of the same notarized Release artifact (custom tap first; `homebrew/cask` later)
- Later: remote/expiring sessions, `lan-inference`, iPhone/iPad, Microsoft/Proton

**Out of scope for v1:** built-in assistant, unattended remote inbox, replacing Apple Mail
