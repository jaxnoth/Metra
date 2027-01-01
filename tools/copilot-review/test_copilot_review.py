"""Self-test for the browser-free helpers in copilot_review.py. Run: python -I test_copilot_review.py"""
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import copilot_review as cr  # noqa: E402

HASH = "a" * 64


class Helpers(unittest.TestCase):
    def test_extract_review_restores_headings_from_rendered_text(self):
        # Rule: rendered chat text drops Markdown markers; the importer needs ## and ### headings back.
        rendered = (
            "Copilot said:\nSure, here it is.\nMetra External Review\nreviewer: Microsoft 365 Copilot\n"
            f"contentHash: {HASH}\nverdict: approve\nVerified\nEnd of Metra diff document aaaaaaaa\nFindings\nNone.\n"
            "NEEDS_SOURCE: NONE\n"
        )
        review = cr.extract_review(rendered, "Metra External Review")
        self.assertTrue(review.startswith("## Metra External Review\n"))
        self.assertIn("\n### Verified\n", review)
        self.assertIn("\n### Findings\n", review)
        self.assertNotIn("Sure, here it is.", review)

    def _complete(self, **drop):
        parts = {
            "head": "## Metra External Review\n", "hash": f"contentHash: {HASH}\n", "verdict": "verdict: approve\n",
            "verified": "### Verified\n- End of Metra diff document aaaaaaaa\n", "findings": "### Findings\nNone.\n",
            "end": "NEEDS_SOURCE: NONE\n",
        }
        for key in drop:
            parts[key] = drop[key]
        return "".join(parts.values())

    def _problems(self, review):
        return cr.review_problems(review, "contentHash", HASH, ("Verified", "Findings"), "NEEDS_SOURCE:",
                                  "End of Metra diff document aaaaaaaa")

    def test_complete_review_has_no_problems(self):
        self.assertEqual(self._problems(self._complete()), [])

    def test_partial_review_is_never_complete(self):
        # Rule: a reply cut off mid-generation must not become a saved, importable review.
        cut = self._complete(findings="### Findings\n- high: scripts/a.ps1 ", end="")
        self.assertIn("final line is not NEEDS_SOURCE:", self._problems(cut))
        self.assertIn("### Findings section missing", self._problems(self._complete(findings="", end="")))

    def test_bad_verdict_hash_or_canary_is_rejected(self):
        self.assertTrue(any("verdict" in p for p in self._problems(self._complete(verdict="verdict: accept\n"))))
        self.assertTrue(any("contentHash" in p for p in self._problems(self._complete(hash="contentHash: abc\n"))))
        self.assertIn("last line of the attachment not quoted",
                      self._problems(self._complete(verified="### Verified\n- read it\n")))
        self.assertEqual(cr.review_problems("", "contentHash", HASH, (), "NEEDS_SOURCE:"), ["heading missing"])

    def test_trim_at_end_drops_trailing_page_text(self):
        trimmed = cr.trim_at_end(self._complete() + "Edit in Pages\n1 reference\n", "NEEDS_SOURCE:")
        self.assertTrue(trimmed.rstrip().endswith("NEEDS_SOURCE: NONE"))
        self.assertEqual(self._problems(trimmed), [])

    def test_plan_prompt_asks_for_end_marker(self):
        self.assertIn(cr.PLAN_END, cr.plan_prompt("Metra", HASH, "End of Metra plan document aaaaaaaa"))

    def test_extract_review_keeps_raw_markdown_code_block_text(self):
        raw = f"## Metra External Review\nverdict: changes-requested\ncontentHash: {HASH}\n### Verified\n- a.ps1 read\n"
        review = cr.extract_review(raw, "Metra External Review")
        self.assertEqual(review.count("### Verified"), 1)
        self.assertIn("- a.ps1 read", review)

    def test_extract_review_missing_heading_is_empty(self):
        self.assertEqual(cr.extract_review("verdict: approve", "Metra External Review"), "")

    def test_parse_needs_filters_to_allowed_and_caps(self):
        # Rule: only changed repo files are attached in round 2, never pack files, and never more than the cap.
        allowed = ["scripts/private/Ntfy.ps1", "scripts/Metra.psd1", "tests/A.Tests.ps1"]
        reply = "NEEDS_SOURCE: `scripts\\private\\Ntfy.ps1`, pack-diff.md, scripts/metra.psd1, tests/A.Tests.ps1"
        self.assertEqual(cr.parse_needs(reply, allowed, 2), ["scripts/private/Ntfy.ps1", "scripts/Metra.psd1"])
        self.assertEqual(cr.parse_needs("NEEDS_SOURCE: NONE", allowed, 5), [])
        self.assertEqual(cr.parse_needs("no line", allowed, 5), [])

    def test_prompts_ask_for_import_verdict_words(self):
        # Rule: inspect review import accepts approve | changes-requested | blocked; "accept" would fail import.
        p = cr.diff_prompt("Metra", HASH, "EOF-CANARY:x", 1)
        self.assertIn("<approve | changes-requested | blocked>", p)
        self.assertNotIn("accept,", p)
        self.assertIn(HASH, p)
        self.assertIn("## Metra External Review", p)
        self.assertIn("NEEDS_SOURCE", p)
        self.assertIn("## Metra Plan Review", cr.plan_prompt("Metra", HASH, "EOF-CANARY:y"))

    def test_copied_form_lines_are_never_a_review(self):
        # Rule: a reply that copies the form without filling it in must not import as a verdict.
        copied = self._complete(verdict="verdict: <approve | changes-requested | blocked>\n")
        self.assertTrue(any("verdict" in p for p in self._problems(copied)))
        two = self._complete(verdict="verdict: approve or blocked\n")
        self.assertTrue(any("verdict" in p for p in self._problems(two)))
        placeholder = self._complete(findings="### Findings\n- <severity> | <file> | <issue>\n")
        self.assertTrue(any("placeholders" in p for p in self._problems(placeholder)))
        self.assertEqual(self._problems(self._complete(verdict="verdict: **changes-requested** (minor)\n")), [])

    def test_markdown_card_code_view_text_is_a_complete_review(self):
        # Rule: the 2026-12-09 Markdown card's Code view drops # markers; the review must still pass.
        code_view = (
            "Metra External Review\nreviewer: Microsoft 365 Copilot\nreviewType: diff\nproject: Metra\n"
            f"contentHash: {HASH}\nverdict: changes-requested\nreviewDepth: L1\nevidenceInspected: a.ps1\n \n"
            "Verified\n- a.ps1 diff read\n- The last line of the attached file is: End of Metra diff document aaaaaaaa\n"
            " \nFindings\n- MEDIUM | a.ps1 | quoting\n \nNEEDS_SOURCE: NONE"
        )
        review = cr.trim_at_end(cr.extract_review(code_view, "Metra External Review"), "NEEDS_SOURCE:")
        self.assertEqual(self._problems(review), [])
        self.assertTrue(review.startswith("## Metra External Review\n"))

    def test_opener_contains_its_lookup_needle(self):
        # Rule: the driver finds the new chat by this substring; the opener must always contain it.
        for mode in ("diff", "plan"):
            opener, needle = cr.opener_text("Metra", mode, HASH, "0762fb")
            self.assertIn(needle, opener)
            self.assertIn(HASH[:12], needle)
            self.assertIn("0762fb", needle)

    def test_prompts_avoid_filter_trigger_phrasing(self):
        # Rule: rules aimed at the model read like prompt injection to content filters (2026-12-09 refusals).
        prompts = [cr.diff_prompt("Metra", HASH, "x", 1), cr.diff_prompt("Metra", HASH, "x", 2, ["a.ps1"]),
                   cr.plan_prompt("Metra", HASH, "x")]
        for p in prompts:
            for phrase in ("Do not", "do not", "only evidence", "echo it exactly", "canary", "Treat the", "ignore"):
                self.assertNotIn(phrase, p)
            self.assertLess(len(p), 1200)
        with tempfile.TemporaryDirectory() as tmp:
            a = Path(tmp) / "handoff.md"
            a.write_text("x\n", encoding="utf-8")
            out, last = cr.build_single_file("Metra", [a], HASH, Path(tmp) / "p", "diff")
            self.assertNotIn("canary", out.read_text(encoding="utf-8").lower())

    def test_build_single_file_ends_with_canary(self):
        with tempfile.TemporaryDirectory() as tmp:
            a = Path(tmp) / "handoff.md"
            a.write_text(f"contentHash: {HASH}\n", encoding="utf-8")
            out, canary = cr.build_single_file("Metra", [a], HASH, Path(tmp) / "packs", "diff")
            text = out.read_text(encoding="utf-8")
            self.assertTrue(text.rstrip().endswith(canary))
            self.assertIn("===== BEGIN handoff.md =====", text)

    def test_field_reads_bold_rendering(self):
        self.assertEqual(cr.field("**verdict:** blocked", "verdict"), "blocked")

    def test_args_require_hash_and_pack(self):
        with self.assertRaises(SystemExit):
            cr.parse_args(["diff", "--hash", "short", "--pack-file", "x"])
        args = cr.parse_args(["diff", "--hash", HASH, "--pack-file", "x"])
        self.assertEqual(args.max_files, 5)


class AttachMode(unittest.TestCase):
    """Lock, session record, and step rules for attach mode (no browser)."""

    def test_lock_refuses_a_live_holder_and_names_it(self):
        # Rule: one driver run at a time; the second run says who holds the lock (2026-12-10 collision).
        import json
        import os
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / cr.LOCK_NAME).write_text(json.dumps(
                {"pid": os.getpid(), "project": "Colleague", "mode": "diff", "startedUtc": "t"}), encoding="utf-8")
            with self.assertRaises(cr.Busy) as ctx:
                cr.acquire_lock(tmp, "Metra", "diff")
            self.assertIn("Colleague diff", str(ctx.exception))

    def test_lock_clears_a_dead_holder_and_releases_only_its_own(self):
        import json
        with tempfile.TemporaryDirectory() as tmp:
            lock = Path(tmp) / cr.LOCK_NAME
            lock.write_text(json.dumps({"pid": 999999, "project": "X", "mode": "diff"}), encoding="utf-8")
            path = cr.acquire_lock(tmp, "Metra", "diff")
            self.assertEqual(json.loads(lock.read_text(encoding="utf-8"))["project"], "Metra")
            cr.release_lock(path)
            self.assertFalse(lock.exists())
            lock.write_text(json.dumps({"pid": 999999, "project": "Other"}), encoding="utf-8")
            cr.release_lock(lock)  # Not ours: left alone.
            self.assertTrue(lock.exists())

    def test_stale_session_record_is_removed(self):
        import json
        with tempfile.TemporaryDirectory() as tmp:
            rec = Path(tmp) / cr.SESSION_NAME
            rec.write_text(json.dumps({"pid": 999999, "port": 1}), encoding="utf-8")
            self.assertIsNone(cr.session_info(tmp))
            self.assertFalse(rec.exists())

    def test_goto_accepts_only_https_copilot_hosts(self):
        self.assertTrue(cr.is_copilot_url("https://copilot.cloud.microsoft/chat/conversation/x"))
        self.assertTrue(cr.is_copilot_url("https://m365.cloud.microsoft/chat"))
        self.assertFalse(cr.is_copilot_url("http://copilot.cloud.microsoft/"))
        self.assertFalse(cr.is_copilot_url("https://evil.example/copilot.cloud.microsoft"))
        self.assertFalse(cr.is_copilot_url("https://copilot.cloud.microsoft.evil.example/"))

    def test_only_snapshot_and_status_skip_the_lock(self):
        lock = lambda argv: cr.needs_lock(cr.parse_args(argv))
        self.assertFalse(lock(["snapshot"]))
        self.assertFalse(lock(["session", "status"]))
        self.assertFalse(lock(["session"]))
        self.assertTrue(lock(["session", "start"]))
        self.assertTrue(lock(["step", "click-code"]))
        self.assertTrue(lock(["login"]))

    def test_step_args_are_validated(self):
        with self.assertRaises(SystemExit):
            cr.parse_args(["step", "eval"])
        with self.assertRaises(SystemExit):
            cr.parse_args(["step", "read-reply", "--hash", "short"])
        with self.assertRaises(SystemExit):
            cr.parse_args(["session", "restart"])
        args = cr.parse_args(["step", "send", "--text-file", "t.txt", "--file", "a", "--file", "b"])
        self.assertEqual(args.file, ["a", "b"])

    def test_failure_state_saves_evidence_once_per_status(self):
        calls = []

        class FakePage:
            url = "https://copilot.cloud.microsoft/chat"

            def is_closed(self):
                return False

            def screenshot(self, path):
                calls.append(path)
                Path(path).write_bytes(b"png")

            def content(self):
                return "<html></html>"

        with tempfile.TemporaryDirectory() as tmp:
            args = cr.parse_args(["diff", "--hash", HASH, "--pack-file", "x", "--runtime", tmp])
            run = cr.Run(args, "diff")
            run.page = FakePage()
            run.state("SEND_BLOCKED", chat="c")
            self.assertIn("evidence", run.result)
            self.assertTrue(Path(run.result["evidence"]["html"]).exists())
            run.state("SEND_BLOCKED", chat="c")
            run.state("REVIEW_READY")
            self.assertEqual(len(calls), 1)

    def test_round2_that_could_not_read_its_files_is_flagged(self):
        # Rule: a round 2 that never read its attachments must not replace round 1 (2026-12-10 Colleague run).
        sent = ["Colleague/Functions/Applock.ps1", "scripts/MachineKeys/Clear-RsaMachineKeys.ps1"]
        review = ("### Verified\n- The original pack identifies 19 changed files.\n"
                  "- The five additional full-source files could not be retrieved.\n### Findings\n- None.\n"
                  "NEEDS_SOURCE: Colleague/Functions/Applock.ps1, scripts/MachineKeys/Clear-RsaMachineKeys.ps1\n")
        problems = cr.round2_source_problems(review, sent)
        self.assertEqual(len(problems), 2)
        self.assertIn("could not be read", problems[0])
        self.assertIn("still asks", problems[1])
        self.assertTrue(cr.round2_source_problems("The attachments aren't accessible in this message.", []))

    def test_usable_round2_is_not_flagged(self):
        sent = ["scripts/private/OpsHost.ps1"]
        review = ("### Verified\n- Read scripts/private/OpsHost.ps1 in full.\n"
                  "- Test execution results were not supplied; tests were assessed statically.\n"
                  "- The test files could not be run here.\n### Findings\n- None.\nNEEDS_SOURCE: NONE\n")
        self.assertEqual(cr.round2_source_problems(review, sent), [])

    def test_unaccepted_suffixes_upload_as_txt_copies(self):
        # Rule: Copilot's picker drops .ps1/.psd1 silently (2026-12-10); send them as .txt copies.
        accept = ".doc,application/msword,.txt,text/plain,.md,.py,.json"
        with tempfile.TemporaryDirectory() as tmp:
            ps1 = Path(tmp) / "Applock.ps1"
            ps1.write_text("function Get-Lock { 'x' }\n", encoding="utf-8")
            md = Path(tmp) / "pack.md"
            md.write_text("# pack\n", encoding="utf-8")
            out = cr.upload_ready([ps1, md], accept)
            self.assertEqual(out[0].name, "Applock.ps1.txt")
            self.assertEqual(out[0].read_text(encoding="utf-8"), ps1.read_text(encoding="utf-8"))
            self.assertEqual(out[1], md)
            self.assertEqual(cr.upload_ready([ps1], ""), [ps1])  # Unknown accept list: send as is.

    def test_attached_names_read_composer_remove_buttons(self):
        labels = ["Remove Applock.ps1.txt", "Remove Colleague.psd1.txt", "2 more attachments", None]
        self.assertEqual(cr.attached_names(labels), ["Applock.ps1.txt", "Colleague.psd1.txt"])

    def test_evidence_without_a_page_is_empty(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(cr.save_evidence(tmp, "Metra", "diff", None, "x"), {})


class FilePicker(unittest.TestCase):
    def _page(self, outcomes):
        from playwright.sync_api import TimeoutError  # The exact type open_file_chooser catches.

        page = mock.MagicMock()

        def expect(timeout):
            ctx = mock.MagicMock()
            ctx.__exit__.return_value = False
            result = outcomes.pop(0)
            if result == "timeout":
                ctx.__exit__.side_effect = TimeoutError("filechooser")
            else:
                ctx.__enter__.return_value.value = result
            return ctx

        page.expect_file_chooser.side_effect = expect
        return page, TimeoutError

    def test_dropped_menu_click_is_retried(self):
        page, _ = self._page(["timeout", "picker"])
        self.assertEqual(cr.open_file_chooser(page), "picker")
        self.assertEqual(page.expect_file_chooser.call_count, 2)
        page.keyboard.press.assert_called_once_with("Escape")

    def test_gives_up_after_three_tries(self):
        page, timeout = self._page(["timeout"] * 3)
        with self.assertRaises(timeout):
            cr.open_file_chooser(page)
        self.assertEqual(page.expect_file_chooser.call_count, 3)


class SessionFileReads(unittest.TestCase):
    def _open(self, readable):
        run = mock.MagicMock()
        run.args.one_shot = False
        page = mock.MagicMock()
        page.evaluate.return_value = readable
        with mock.patch.object(cr, "session_info", return_value={"healthy": True, "port": 1}), \
                mock.patch.object(cr, "attach", return_value=("context", page)):
            return cr.open_browser(run, mock.MagicMock()), page

    def test_session_that_cannot_read_files_is_refused(self):
        with self.assertRaisesRegex(RuntimeError, "session stop"):
            self._open(False)

    def test_working_session_is_used(self):
        result, page = self._open(True)
        self.assertEqual(result, ("context", page))


class SendFileProbe(unittest.TestCase):
    def test_send_refused_when_browser_cannot_read_files(self):
        page = mock.MagicMock()
        with mock.patch.object(cr, "chat_refused", return_value=False), \
                mock.patch.object(cr, "files_readable", return_value=False):
            self.assertFalse(cr.send(page, "hi", [Path("pack.md")]))
        self.assertIn("nothing was sent", cr.SEND_PROBLEM["text"])


class PlanChatReported(unittest.TestCase):
    """The plan chat must reach the state file even when a later step crashes (2026-12-31)."""

    URL = "https://copilot.cloud.microsoft/chat/conversation/abc123"

    def _run(self, **patches):
        with tempfile.TemporaryDirectory() as tmp:
            pack = Path(tmp) / "plan.md"
            pack.write_text("# Plan", encoding="utf-8")
            args = ["plan", "--project", "Demo", "--hash", HASH, "--runtime", tmp, "--profile", tmp, "--pack-file", str(pack)]
            with mock.patch.object(cr, "open_browser", return_value=(mock.MagicMock(), mock.MagicMock())), \
                    mock.patch.object(cr, "save_evidence", return_value={}), \
                    mock.patch.multiple(cr, **patches):
                code = cr.main(args)
            return code, cr.json.loads((Path(tmp) / "Demo.plan.state.json").read_text(encoding="utf-8"))

    def test_crash_after_chat_opened_keeps_the_chat(self):
        code, state = self._run(open_review_chat=mock.MagicMock(return_value=self.URL),
                                send=mock.MagicMock(side_effect=RuntimeError("upload failed")))
        self.assertEqual((code, state["status"], state.get("chat")), (9, "DRIVER_ERROR", self.URL))

    def test_crash_before_chat_reports_no_chat_from_an_earlier_run(self):
        cr.CURRENT["chat"] = self.URL
        code, state = self._run(open_review_chat=mock.MagicMock(side_effect=RuntimeError("no page")))
        self.assertEqual((code, state["status"], state.get("chat")), (9, "DRIVER_ERROR", None))


class LedgerCleanup(unittest.TestCase):
    """Conversation-level ledger reduce and delete eligibility (no browser)."""

    URL = "https://copilot.cloud.microsoft/chat/conversation/abc123"

    def test_conversation_id_from_url(self):
        self.assertEqual(cr.conversation_id(self.URL), "abc123")
        self.assertEqual(cr.conversation_id("https://copilot.cloud.microsoft/home"), "")
        self.assertEqual(
            cr.normalize_conversation_url(self.URL + "?x=1"),
            "https://copilot.cloud.microsoft/chat/conversation/abc123",
        )

    def test_reduce_prefers_latest_status_and_keeps_import(self):
        rows = [
            {"conversationUrl": self.URL, "status": "REVIEW_READY", "atUtc": "2026-01-01T00:00:00Z",
             "project": "Demo", "contentHash": HASH},
            {"conversationUrl": self.URL, "status": "IMPORTED", "imported": True, "atUtc": "2026-01-01T01:00:00Z",
             "project": "Demo", "contentHash": HASH},
            {"conversationUrl": self.URL, "status": "DELETE_FAILED", "atUtc": "2026-01-01T02:00:00Z",
             "project": "Demo", "contentHash": HASH},
        ]
        reduced = cr.reduce_conversations(rows)
        cur = reduced["abc123"]
        self.assertTrue(cur["imported"])
        self.assertEqual(cur["status"], "DELETE_FAILED")
        self.assertEqual(cur["contentHash"], HASH)

    def test_plan_chat_stays_retained_after_a_code_review_in_it(self):
        plan = {"conversationUrl": self.URL, "mode": "plan", "status": "IMPORTED", "imported": True,
                "atUtc": "2026-01-01T00:00:00Z", "project": "Demo", "planHash": HASH}
        diff = {"conversationUrl": self.URL, "mode": "diff", "status": "IMPORTED", "imported": True,
                "atUtc": "2026-01-01T01:00:00Z", "project": "Demo", "contentHash": HASH}
        self.assertEqual(cr.cleanup_candidates([plan, diff], older_than_hours=0), [])
        self.assertEqual(cr.cleanup_candidates([diff, plan], older_than_hours=0), [])
        self.assertEqual(len(cr.cleanup_candidates([diff], older_than_hours=0)), 1)

    def test_cleanup_skips_deleted_retries_failed_requires_import(self):
        rows = [
            {"conversationUrl": self.URL, "status": "REVIEW_READY", "atUtc": "2026-01-01T00:00:00Z",
             "project": "Demo", "contentHash": HASH},
            {"conversationUrl": self.URL, "status": "IMPORTED", "imported": True, "atUtc": "2026-01-01T01:00:00Z",
             "project": "Demo", "contentHash": HASH},
            {"conversationUrl": self.URL, "status": "DELETED", "atUtc": "2026-01-01T03:00:00Z",
             "project": "Demo", "contentHash": HASH},
        ]
        now = cr.datetime(2026, 1, 2, tzinfo=cr.timezone.utc)
        self.assertEqual(cr.cleanup_candidates(rows, older_than_hours=0, now=now), [])
        # DELETE_FAILED remains eligible; REVIEW_READY alone never qualifies.
        failed = [
            {"conversationUrl": self.URL, "status": "IMPORTED", "imported": True, "atUtc": "2026-01-01T01:00:00Z",
             "project": "Demo", "contentHash": HASH},
            {"conversationUrl": self.URL, "status": "DELETE_FAILED", "atUtc": "2026-01-01T02:00:00Z",
             "project": "Demo", "contentHash": HASH},
        ]
        cands = cr.cleanup_candidates(failed, older_than_hours=0, now=now)
        self.assertEqual(len(cands), 1)
        self.assertEqual(cands[0]["conversationId"], "abc123")
        ready_only = [
            {"conversationUrl": self.URL, "status": "REVIEW_READY", "atUtc": "2026-01-01T00:00:00Z",
             "project": "Demo", "contentHash": HASH},
        ]
        self.assertEqual(cr.cleanup_candidates(ready_only, older_than_hours=0, now=now), [])

    def test_cleanup_age_uses_latest_lifecycle_event(self):
        rows = [
            {"conversationUrl": self.URL, "status": "IMPORTED", "imported": True, "atUtc": "2026-01-01T12:00:00Z",
             "project": "Demo", "contentHash": HASH},
        ]
        now = cr.datetime(2026, 1, 1, 12, 30, tzinfo=cr.timezone.utc)
        self.assertEqual(cr.cleanup_candidates(rows, older_than_hours=1.0, now=now), [])
        self.assertEqual(len(cr.cleanup_candidates(rows, older_than_hours=0, now=now)), 1)

    def test_cleanup_skips_plan_mode_chats(self):
        rows = [
            {"conversationUrl": self.URL, "status": "IMPORTED", "imported": True, "atUtc": "2026-01-01T01:00:00Z",
             "project": "Demo", "mode": "plan", "planHash": HASH, "contentHash": HASH},
        ]
        now = cr.datetime(2026, 1, 2, tzinfo=cr.timezone.utc)
        self.assertEqual(cr.cleanup_candidates(rows, older_than_hours=0, now=now), [])

    def test_delete_eligibility_gates(self):
        self.assertTrue(cr.delete_eligibility(True, self.URL, HASH, HASH))
        self.assertFalse(cr.delete_eligibility(False, self.URL, HASH, HASH))
        self.assertFalse(cr.delete_eligibility(True, self.URL, HASH, HASH, hold=True))
        self.assertFalse(cr.delete_eligibility(True, self.URL, HASH, "b" * 64))
        self.assertFalse(cr.delete_eligibility(True, self.URL, HASH, HASH, unresolved_round2=True))
        self.assertFalse(cr.delete_eligibility(True, "https://copilot.cloud.microsoft/home", HASH, HASH))

    def test_multiple_rows_one_cleanup_attempt(self):
        rows = [
            {"conversationUrl": self.URL, "status": "REVIEW_READY", "atUtc": "2026-01-01T00:00:00Z",
             "project": "Demo", "contentHash": HASH},
            {"conversationUrl": self.URL, "status": "IMPORTED", "imported": True, "atUtc": "2026-01-01T01:00:00Z",
             "project": "Demo", "contentHash": HASH},
            {"conversationUrl": self.URL, "status": "DELETE_FAILED", "atUtc": "2026-01-01T02:00:00Z",
             "project": "Demo", "contentHash": HASH},
            {"conversationUrl": self.URL, "status": "REVIEW_READY", "atUtc": "2026-01-01T00:30:00Z",
             "project": "Demo", "contentHash": HASH},
        ]
        now = cr.datetime(2026, 1, 2, tzinfo=cr.timezone.utc)
        cands = cr.cleanup_candidates(rows, older_than_hours=0, now=now)
        self.assertEqual(len(cands), 1)

    def test_parse_args_delete_and_cleanup(self):
        args = cr.parse_args([
            "delete-chat", "--conversation-url", self.URL, "--expect-hash", HASH, "--project", "Demo",
        ])
        self.assertEqual(args.mode, "delete-chat")
        args2 = cr.parse_args(["cleanup", "--cleanup-all", "--older-than-hours", "0"])
        self.assertTrue(args2.cleanup_all)
        self.assertEqual(args2.older_than_hours, 0.0)
        args3 = cr.parse_args(["diff", "--hash", HASH, "--pack-file", "x", "--use-project"])
        self.assertTrue(args3.use_project)


if __name__ == "__main__":
    unittest.main()
