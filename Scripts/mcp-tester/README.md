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

## Flow

The connection bar shows **Target MailGent**, taken from this checkout's version. After connecting, the status separately shows the server's reported version; the target is not a compatibility check.

1. Connect → `initialize` + `tools/list` (live tool list; no hardcoded allow-list).
2. Pick a tool → edit schema fields and/or Raw JSON → Call.
3. Soft timeout defaults: `await_ask` **25**, `await_propose_send` **60**. HTTP client budget is at least ~35s (soft + 10). `await_ask` terminals: `allow` | `block` | `expired` | `superseded` | `dismissed` (close / ⌘W).
4. `list` / `search` / `list_new` render a hit list: **Get** fires `get` immediately; **Fill** only seeds args; **Open** calls `open_in_mail`. Double-click a row = Get. `list` / `search` schema fields include optional `accountID` / `placement` / `limit` / `cursor` (scope one account before calling a quiet inbox “stale”). `status` / `update` include grant-filtered `accounts[].newestMessageDate` for per-inbox freshness.
5. Identicons on account / message / ask IDs (same seed → same face) so you can match the Ask dialog’s account prefix at a glance.
6. Shortcuts: Status · List · List new · Search… · Update · Await ask (last `askId`) · Propose send · Propose with attachments… · Await propose (last `proposalId`). The attachment shortcut is enabled only when the connected server advertises an `attachments` argument; it fills the form without sending. Use synthetic files in an allowed attachment root and a controlled recipient, and review the arguments before calling.
7. **Session export** (History pane): each call auto-saves to `Scripts/mcp-tester/exports/last-session.json`. **Copy log** copies the same metadata. **Export payloads** asks for confirmation before writing a stamped full capture and copying it to the clipboard. Full captures can contain mail content.
8. **Copy selected for agent**: check individual History calls (or use **Select all**), then confirm to copy only those calls and their full requests and responses. Paste the JSON into the agent conversation. The selected capture can contain mail content; it does not replace the automatic metadata export.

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
