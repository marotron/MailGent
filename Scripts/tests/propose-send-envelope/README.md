# propose_send envelope guards — scripted transport

Synthetic fixtures only. No personal mail.

Companion to `PendingProposalRegistry` / `LoopbackMCPServer` unit tests for
envelope dedupe, `already_sent`, and cross-agent `conflict`.

## Self-check

```bash
python3 Scripts/tests/propose-send-envelope/fake_mailgent.py --self-check
```

| Case | Expect |
|---|---|
| Same envelope, different body | Same `proposalId`; open draft body unchanged |
| Other bearer, same envelope | `{ status: conflict, agentName, proposalId }` |
| After `send` | `{ status: already_sent }` |
| Ambiguous handoff | `delivery_unknown`; duplicate is blocked |
| After `cancel` | New `propose_send` allowed |
| Soft `await_propose_send` | Returns `awaiting_user` under client budget |
| Legacy proposal without attachments | Existing `send` result remains unchanged |
| Synthetic string and `{path, filename}` attachments | `preparing_attachments`, then Unicode filename-only fake metadata; no source paths |
| Other bearer awaits an attachment proposal | Same error as an unknown ID; owner can still await |
| Same envelope with different attachments | Separate proposals; original metadata retained |
| Empty and malformed attachment inputs | Empty array preserved; malformed array/items and relative paths rejected |

Report: `/tmp/propose-send-envelope-fake-mailgent.json`.

The fake accepts syntactically absolute paths without opening them. Its `attachments: [{filename}]`
await metadata is illustrative, not a claim about the live app's exact response shape.
It uses synthetic path-derived identities, not real content hashes. It does not check existence, allowed roots, symlinks, permissions, bytes, staging, or delivery.
Its `send` outcome is simulated and never sends mail.

## Optional live fake

```bash
python3 Scripts/tests/propose-send-envelope/fake_mailgent.py --port 8799
```

MCP URL `http://127.0.0.1:8799/mcp`. Bearer `test` → Cursor; `other` → Admin.
Scripted Send fires after `--send-delay` (default 2s) when awaiting.

## Manual dogfood (GUI)

```bash
cd Scripts/mcp-tester && npm install && npm run tauri dev
```

Point URL at live MailGent (`8788`) or this fake (`8799`). Use shortcuts
**Propose send** / **Await propose (last proposalId)** for envelope dogfood.
**Propose with attachments…** selects `propose_send` and fills **Arguments (JSON)**.
Replace the empty attachment path with absolute paths or `{path, filename}` objects;
review the recipient and call the prepared proposal manually.

See [`Scripts/mcp-tester/README.md`](../../mcp-tester/README.md).

## Do not

- Treat self-check green as proof a live Grok Bot will keep one `proposalId`.
- Point the self-check / fake fixtures at real Apple Mail / personal messages.
