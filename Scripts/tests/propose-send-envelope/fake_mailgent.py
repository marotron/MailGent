#!/usr/bin/env python3
"""Fake MailGent for propose_send envelope-guard regression.

Synthetic only — no personal mail.

  python3 Scripts/tests/propose-send-envelope/fake_mailgent.py --self-check
  python3 Scripts/tests/propose-send-envelope/fake_mailgent.py --port 8799

Self-check covers envelope guards, synthetic attachments, and owner isolation.
"""

from __future__ import annotations

import argparse
import json
import sys
import time

from harness import (
    CLIENT_SOCKET_BUDGET,
    ProposeHTTPServer,
    ScriptedProposeMailGent,
    mcp_call,
    tool_text_payload,
)

REPORT = "/tmp/propose-send-envelope-fake-mailgent.json"


def _fail(msg: str, detail: object | None = None) -> int:
    print(f"self-check failed: {msg}", file=sys.stderr)
    if detail is not None:
        print(detail, file=sys.stderr)
    return 1


def _propose(
    url: str, bearer: str, *, to: str, subject: str, body: str, attachments: object = None
) -> dict:
    arguments = {"to": to, "subject": subject, "body": body}
    if attachments is not None:
        arguments["attachments"] = attachments
    return tool_text_payload(
        mcp_call(
            url,
            bearer,
            "tools/call",
            {
                "name": "propose_send",
                "arguments": arguments,
            },
            timeout=CLIENT_SOCKET_BUDGET,
        )
    )


def _await(url: str, bearer: str, proposal_id: str) -> dict:
    return tool_text_payload(
        mcp_call(
            url,
            bearer,
            "tools/call",
            {"name": "await_propose_send", "arguments": {"proposalId": proposal_id, "timeout": 1}},
        )
    )


def self_check() -> int:
    report: dict = {"cases": []}
    script = ScriptedProposeMailGent(hard_timeout=60.0)
    server = ProposeHTTPServer(script)
    url = server.start()
    try:
        listed = mcp_call(url, "test", "tools/list", {})
        tools = listed["result"]["tools"]
        propose = next(tool for tool in tools if tool["name"] == "propose_send")
        schema = propose["inputSchema"]["properties"].get("attachments", {})
        description = schema.get("description", "")
        if (
            schema.get("type") != "array"
            or "~/MailGent/Attachments" not in description
            or "approved folder" not in description
            or "absolute paths" not in description
            or "relative paths" not in description
            or "per agent" not in description
        ):
            return _fail("fake tool schema missing approved attachment folder guidance", propose)
        item_types = schema["items"]["oneOf"]
        object_type = next(item for item in item_types if item["type"] == "object")
        if object_type["required"] != ["path"] or set(object_type["properties"]) != {"path", "filename", "mimeType"}:
            return _fail("fake attachment object schema changed", object_type)
        report["cases"].append({"name": "attachment_schema_discovery", "ok": True})

        # --- same envelope, different body → same proposalId ---
        first = _propose(url, "test", to="a@b.c", subject="Thanks", body="Draft A")
        if first.get("status") != "awaiting_user" or not first.get("proposalId"):
            return _fail("first propose missing awaiting_user", first)
        proposal_id = first["proposalId"]
        second = _propose(url, "test", to="a@b.c", subject="Thanks", body="Fresh copy")
        if second.get("proposalId") != proposal_id:
            return _fail("envelope dedupe minted a new proposalId", second)
        if "already open" not in str(second.get("message", "")).lower():
            return _fail("dedupe message missing already-open guidance", second)
        snap = script.snapshot(proposal_id)
        if not snap or snap["body"] != "Draft A":
            return _fail("dedupe replaced open draft body", snap)
        report["cases"].append({"name": "envelope_dedupe_ignores_body", "ok": True})

        # --- cross-agent conflict ---
        conflict = _propose(url, "other", to="a@b.c", subject="Thanks", body="Other")
        if conflict.get("status") != "conflict":
            return _fail("expected conflict across agents", conflict)
        if conflict.get("proposalId") != proposal_id:
            return _fail("conflict proposalId mismatch", conflict)
        if conflict.get("agentName") != "Cursor":
            return _fail("conflict agentName mismatch", conflict)
        report["cases"].append({"name": "cross_agent_conflict", "ok": True})

        # --- send → already_sent ---
        if not script.resolve(proposal_id, "send"):
            return _fail("resolve send failed", proposal_id)
        if _await(url, "test", proposal_id) != {"outcome": "send"}:
            return _fail("legacy await result changed")
        again = _propose(url, "test", to="a@b.c", subject="Thanks", body="After send")
        if again.get("status") != "already_sent":
            return _fail("expected already_sent after send", again)
        if again.get("proposalId") != proposal_id:
            return _fail("already_sent proposalId mismatch", again)
        report["cases"].append({"name": "already_sent_after_send", "ok": True})

        uncertain = _propose(url, "test", to="uncertain@example.com", subject="Unknown", body="x")
        uncertain_id = uncertain["proposalId"]
        if not script.resolve(uncertain_id, "unknown"):
            return _fail("resolve unknown handoff failed", uncertain_id)
        if _await(url, "test", uncertain_id).get("status") != "delivery_unknown":
            return _fail("ambiguous handoff was not reported")
        duplicate = _propose(url, "test", to="uncertain@example.com", subject="Unknown", body="x")
        if duplicate.get("status") != "delivery_unknown":
            return _fail("ambiguous handoff did not block duplicate", duplicate)
        report["cases"].append({"name": "ambiguous_handoff_blocks_retry", "ok": True})

        # --- cancel path allows a new propose ---
        cancelled = _propose(url, "test", to="c@d.e", subject="Other", body="One")
        cancel_id = cancelled["proposalId"]
        if not script.resolve(cancel_id, "cancel"):
            return _fail("resolve cancel failed", cancel_id)
        retry = _propose(url, "test", to="c@d.e", subject="Other", body="Two")
        if retry.get("status") != "awaiting_user":
            return _fail("expected new propose after cancel", retry)
        if retry.get("proposalId") == cancel_id:
            return _fail("cancel retry reused old proposalId", retry)
        report["cases"].append({"name": "cancel_allows_repropose", "ok": True})

        # --- soft await still awaiting ---
        open_again = _propose(url, "test", to="e@f.g", subject="Await", body="x")
        await_id = open_again["proposalId"]
        t0 = time.monotonic()
        soft = tool_text_payload(
            mcp_call(
                url,
                "test",
                "tools/call",
                {
                    "name": "await_propose_send",
                    "arguments": {"proposalId": await_id, "timeout": 1},
                },
                timeout=CLIENT_SOCKET_BUDGET,
            )
        )
        elapsed = time.monotonic() - t0
        if soft.get("status") != "awaiting_user":
            return _fail("soft await did not return awaiting_user", soft)
        if elapsed >= CLIENT_SOCKET_BUDGET:
            return _fail(f"soft await blew client budget ({elapsed:.1f}s)", soft)
        report["cases"].append(
            {"name": "soft_await_still_waiting", "elapsed": round(elapsed, 3), "ok": True}
        )

        # --- synthetically derive metadata without touching or returning paths ---
        attachments = [
            "résumé ☃.txt",
            {"path": "/synthetic/other.txt", "filename": "名.txt", "mimeType": "text/plain"},
        ]
        attached = _propose(
            url, "test", to="fixture@example.com", subject="Attachments", body="x",
            attachments=attachments,
        )
        attached_id = attached.get("proposalId")
        if attached.get("status") != "preparing_attachments" or not attached_id:
            return _fail("attachment proposal did not begin preparation", attached)
        preparing = _await(url, "test", attached_id)
        if preparing.get("status") != "preparing_attachments":
            return _fail("attachment preparation was not reported", preparing)
        expected = [{"filename": "résumé ☃.txt"}, {"filename": "名.txt"}]
        waiting = _await(url, "test", attached_id)
        if waiting.get("status") != "awaiting_user" or waiting.get("attachments") != expected:
            return _fail("synthetic attachment metadata mismatch", waiting)
        if "/synthetic/" in json.dumps(waiting, ensure_ascii=False):
            return _fail("await exposed an input path", waiting)
        report["cases"].append({"name": "synthetic_attachment_metadata_unicode", "ok": True})

        # A conflicting bearer cannot read the attachment metadata by awaiting.
        stranger = _await(url, "other", attached_id)
        unknown = _await(url, "other", "unknown-proposal")
        if stranger != unknown or "error" not in stranger or "attachments" in stranger:
            return _fail("non-owner await leaked proposal data", stranger)
        if _await(url, "test", attached_id).get("attachments") != expected:
            return _fail("non-owner await altered owner proposal")
        report["cases"].append({"name": "attachment_owner_isolation", "ok": True})

        duplicate = _propose(
            url, "test", to="fixture@example.com", subject="Attachments", body="changed",
            attachments=attachments,
        )
        if duplicate.get("proposalId") != attached_id or _await(url, "test", attached_id).get("attachments") != expected:
            return _fail("same-envelope same-attachment proposal did not deduplicate", duplicate)
        different = _propose(
            url, "test", to="fixture@example.com", subject="Attachments", body="changed",
            attachments=["/synthetic/replacement.txt"],
        )
        if different.get("status") != "preparing_attachments" or different.get("proposalId") == attached_id:
            return _fail("different attachments should not deduplicate", different)
        if not script.resolve(attached_id, "send"):
            return _fail("attachment send resolution failed")
        sent = _await(url, "test", attached_id)
        if sent != {"outcome": "send", "attachments": expected}:
            return _fail("synthetic send metadata mismatch", sent)
        if _await(url, "other", attached_id) != unknown:
            return _fail("non-owner could await terminal attachment result")
        report["cases"].append({"name": "attachment_dedupe_and_terminal", "ok": True})

        empty = _propose(url, "test", to="empty@example.com", subject="Empty", body="x", attachments=[])
        if _await(url, "test", empty["proposalId"]).get("attachments") != []:
            return _fail("explicit empty attachment array not preserved")
        for invalid in (
            "not-an-array", [""], [{"filename": "x"}], [42],
            [{"path": "/synthetic/x", "name": "x"}], [{"path": "/synthetic/x", "mimeType": 42}],
        ):
            rejected = _propose(url, "test", to="invalid@example.com", subject="Invalid", body="x", attachments=invalid)
            if "error" not in rejected:
                return _fail("invalid synthetic attachment accepted", rejected)
        report["cases"].append({"name": "empty_and_invalid_attachments", "ok": True})

        queued = _propose(url, "test", to="queue@example.com", subject="Queue", body="full")
        queued_id = queued.get("proposalId")
        if not queued_id or not script.resolve(queued_id, "queue_full"):
            return _fail("queue_full resolve failed", queued)
        queued_await = _await(url, "test", queued_id)
        if queued_await.get("outcome") != "queue_full":
            return _fail("expected queue_full outcome", queued_await)
        if "retryAfterSeconds" not in queued_await or "Wait and retry" not in str(queued_await.get("message", "")):
            return _fail("queue_full missing retry guidance", queued_await)
        report["cases"].append({"name": "queue_full", "ok": True})

        report["ok"] = True
        print(json.dumps(report, indent=2))
        with open(REPORT, "w", encoding="utf-8") as handle:
            json.dump(report, handle, indent=2)
        print(f"wrote {REPORT}", file=sys.stderr)
        return 0
    finally:
        server.stop()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-check", action="store_true")
    parser.add_argument("--port", type=int, default=8799)
    parser.add_argument("--send-delay", type=float, default=2.0)
    args = parser.parse_args()
    if args.self_check:
        return self_check()

    script = ScriptedProposeMailGent(send_delay=args.send_delay)
    server = ProposeHTTPServer(script, port=args.port)
    url = server.start()
    print(f"propose-send envelope fake listening on {url}", flush=True)
    print("Bearers: test → Cursor, other → Admin", flush=True)
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass
    finally:
        server.stop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
