# MailGent MCP tester

Local dogfood GUI for MailGent’s loopback MCP (`POST /mcp`). Tauri 2 + Vite + vanilla TypeScript. **Not** shipped in the MailGent DMG.

## Prerequisites

1. **Rust** (`rustc` / `cargo`) — [rustup](https://rustup.rs):

   ```bash
   curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
   source "$HOME/.cargo/env"
   ```

2. **Node** (npm) and Xcode Command Line Tools (same as MailGent builds).

## Run

```bash
cd Scripts/mcp-tester
npm install
npm run tauri dev
```

## Env

| Variable | Default | Use |
|---|---|---|
| `MAILGENT_BEARER` | _(empty)_ | Prefills Bearer; required against real MailGent |
| `MAILGENT_MCP_URL` | `http://127.0.0.1:8788/mcp` | Prefills URL |

Fake servers (no real mail):

```bash
python3 Scripts/tests/await-ask/fake_mailgent.py --port 8798
# Connect to http://127.0.0.1:8798/mcp — any bearer

python3 Scripts/tests/propose-send-envelope/fake_mailgent.py --port 8799
# Connect to http://127.0.0.1:8799/mcp — bearer test (Cursor) or other (Admin)
```

Scripted self-checks (no GUI):

```bash
python3 Scripts/tests/await-ask/fake_mailgent.py --self-check
python3 Scripts/tests/propose-send-envelope/fake_mailgent.py --self-check
```

When changing MCP tools or propose/await behaviour, update this tester **and** the matching `Scripts/tests/*` harness.

## Agent API

While the tester is running it also listens on loopback `http://127.0.0.1:8789` (override with `MAILGENT_TESTER_CONTROL_PORT`). The connection bar shows **Agent API:** with that URL. Bind is local only. The Bearer is never returned.

The GUI stays in sync: API connect/call updates the same tool list, response pane, and History.

```bash
# Health (no Bearer in the response)
curl -s http://127.0.0.1:8789/health

# Connect using MAILGENT_BEARER, a Bearer already entered in the GUI, or the JSON body
curl -s -X POST http://127.0.0.1:8789/connect -H 'Content-Type: application/json' -d '{}'

# Call a tool. If the tester is not connected yet, it connects first.
# await_ask / await_propose_send fill last askId / proposalId and the usual soft timeouts when omitted.
curl -s -X POST http://127.0.0.1:8789/call -H 'Content-Type: application/json' \
  -d '{"name":"status","arguments":{}}'

curl -s http://127.0.0.1:8789/tools
curl -s http://127.0.0.1:8789/session
curl -s -X POST http://127.0.0.1:8789/clear
```

`POST /call` can take longer than 30s (`await_ask` default 25). Use a client timeout of at least 140s. `/session` includes request arguments and response payloads, which can contain mail content.

## Flow

The connection bar shows **Target MailGent**, taken from this checkout's version, even before connecting. After connecting, the status separately shows the server's reported version. The target identifies the checkout the tester accompanies; it is not an enforced compatibility check.

1. Connect → `initialize` + `tools/list` (live tool list; no hardcoded allow-list).
2. Pick a tool → edit schema fields and/or Raw JSON → Call.
3. Soft timeout defaults: `await_ask` **25**, `await_propose_send` **60**. HTTP client budget is at least ~35s (soft + 10). `await_ask` terminals: `allow` | `block` | `expired` | `superseded` | `dismissed` (close / ⌘W) | `queue_full` (50 pending, wait `retryAfterSeconds` and retry — not Block). `await_propose_send` can also return `queue_full` with the same retry fields.
4. `list` / `search` / `list_new` render a hit list: **Get** fires `get` immediately; **Fill** only seeds args; **Open** calls `open_in_mail`. Double-click a row = Get. `list` / `search` schema fields include optional `accountID` / `placement` / `limit` / `cursor` (scope one account before calling a quiet inbox “stale”). `status` / `update` include grant-filtered `accounts[].newestMessageDate` for per-inbox freshness.
5. Identicons on account / message / ask IDs (same seed → same face) so you can match the Ask dialog’s account prefix at a glance.
6. Shortcuts: Status · List · List new · Search… · Update · Await ask (last `askId`) · Propose send · Propose with attachments… · Await propose (last `proposalId`). The attachment shortcut is enabled only when the connected server advertises an `attachments` argument; it fills the form without sending. Use synthetic files in an allowed attachment root and a controlled recipient, and review the arguments before calling.
7. **Session export** (History pane): each call auto-saves to `Scripts/mcp-tester/exports/last-session.json`. **Copy log** copies the same metadata. **Export payloads** asks for confirmation before writing a stamped full capture and copying it to the clipboard. Full captures can contain mail content.
8. **Copy selected**: check individual History calls (or use **Select all**), then confirm to copy only those calls and their full requests and responses. Paste the JSON into the agent conversation. The selected capture can contain mail content; it does not replace the automatic metadata export.

### Live attachment dogfood

Use synthetic files and an account/address you control. This is a manual live test; do not send to the example address. Ensure the candidate supports `attachments` in `propose_send` (check the connected tool schema), enable Settings → General → **Allow agents to propose sending mail**, approve one folder under **Allow attachments from**, enable attachment permission for the paired agent, and connect to `http://127.0.0.1:8788/mcp` with its bearer. Allow Apple Mail Automation when macOS asks. Create and approve the suggested `~/MailGent/Attachments` folder or choose another folder, then place fixtures there. In JSON use a path relative to the selected folder, or an absolute path within it with `~` expanded.

1. **Prepare** → Create small synthetic text files inside the approved folder, including one named `résumé ☃.txt`. Click **Propose with attachments…** to select `propose_send` and fill **Arguments (JSON)**. Replace the empty attachment path with relative paths, for example:

   ```json
   ["résumé ☃.txt", {"path": "second.txt", "filename": "名.txt"}]
   ```

   The shortcut only fills arguments. Edit `to` to a controlled test address, review the rest, and click **Call**. Raw JSON also supports an omitted `attachments` field or `[]`. Full History captures can contain arguments such as paths and addresses.
2. **Wait** → Expect `status: preparing_attachments` and a `proposalId`. Click **Await propose (last proposalId)** → expect `preparing_attachments` while copying, then `awaiting_user` with attachment metadata and a confirmation window. Inspect the filenames and original paths in the window. An `attachment_preparation_failed` result means nothing was handed to Mail. If `deduped` returns a different `proposalId`, await that ID.
3. **Remove** → In the confirmation window remove one attachment, then choose **Open in Mail**. Expect `outcome: opened_in_mail` and a visible compose containing only the remaining attachment with its Unicode filename intact. Mail may briefly show the compose while it is being populated; MailGent adds attachments before recipients. Inspect the compose, then discard it. If the handoff fails, check Mail and Drafts before trying again. Use a fresh subject for each independent proposal.
4. **Send handoff** → Only if you explicitly intend a real test message, propose again to your controlled mailbox and choose **Send**. Expect the confirmation’s **Handed to Apple Mail** and `outcome: send` after a successful Automation handoff. This is not proof of actual delivery: independently check the receiving mailbox and attachment contents. For `delivery_unknown`, check Apple Mail before considering another send; do not retry automatically.
5. **Drafts** → Call `create_draft` with `body` and an approved-folder attachment → expect attachment metadata. Call `update_draft` with its `draftID` and a new body, omitting `attachments` → expect the snapshot preserved; call again with `attachments: []` → expect it cleared.
6. **Negative cases** → Separately try `../outside.txt`, a nonexistent file, unreadable file, absolute path outside the approved folder, and a symlink escaping it. Expect rejection or a visible failure, no successful handoff, and no file contents disclosed. Test an invalid `attachments` type in Raw JSON too. Disable attachment permission for the paired agent and try an attachment → expect rejection; re-enable it afterward. With a second paired bearer, await the first bearer’s proposal ID → expect an error without its attachment metadata; the owner can still await it. **Cancel** or close remaining confirms, then verify no message was sent.

Do not treat the synthetic fake as a check of approved folders, per-agent or filesystem permissions, staging, Apple Mail, or delivery.

MailGent verifies staged bytes before handoff, but another process running as the same macOS user can modify them between that check and Apple Mail reading the file. Handoff copies remain in private temporary storage for 24 hours, then are removed while MailGent is running or swept on a later launch.

### Agent verification

Read `Scripts/mcp-tester/exports/last-session.json` after a dogfood run:

| Field | Meaning |
|---|---|
| `summary.verdict` | `PASS` / `FAIL` / `EMPTY` |
| `summary.ok` | `true` only when ≥1 call and zero failures |
| `summary.passed` / `failed` / `total` | counts |
| `calls[].ok` | per-call MCP success (`!isError` and no transport error) |
| `calls[].tool` / `elapsedMs` | tool and duration |
| `calls[].arguments` / `payload` | request and response in explicit payload exports |

`format` is `mailgent-mcp-tester-session/v2`. Chronological `calls` (oldest first).

Scripted await-ask demos stay on `Scripts/tests/await-ask/fake_agent.py`.

For changes to Remember, use synthetic mail with an Ask field. Check the initial prompt, the retry, reuse with Remember selected, and a fresh prompt after expiry. Use **Remember** unchecked for a second case and verify that it does not persist across restart. Check behaviour independently of the session transport verdict.
