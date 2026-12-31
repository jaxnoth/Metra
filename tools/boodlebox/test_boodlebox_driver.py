"""Pure-helper tests for the BoodleBox driver. No browser, no network, temp folders only.

Run on its own:  python -m unittest test_boodlebox_driver   (from tools/boodlebox)
Never as part of the full tests/ suite (2026-12-11: the full suite wiped %LOCALAPPDATA%\\Metra).
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import types
import re
import unittest
from unittest import mock
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
os.environ["METRA_BOODLEBOX_RUNTIME"] = tempfile.mkdtemp(prefix="boodle-test-runtime-")
import boodlebox_driver as bd  # noqa: E402


class Handles(unittest.TestCase):
    def test_normalize(self):
        self.assertEqual(bd.normalize_handle("chatgpt-6.1"), "@chatgpt-6.1")
        self.assertEqual(bd.normalize_handle(" @Perplexity "), "@perplexity")

    def test_rejects_non_handles(self):
        for bad in ("", "@", "@has space", "@x/y", "@-lead", "@" + "a" * 70):
            with self.assertRaises(ValueError, msg=bad):
                bd.normalize_handle(bad)

    def test_reply_handle(self):
        self.assertEqual(bd.reply_handle("Claude 5.5 Haiku\n@claude55-haiku\nJust now"), "@claude55-haiku")
        self.assertEqual(bd.reply_handle("Claude 5.5 Haiku Just now"), "")
        self.assertEqual(bd.reply_handle("mail me at a@b.com"), "")  # an email is not a handle


class BotConfirmation(unittest.TestCase):
    def test_selected_name(self):
        self.assertEqual(bd.selected_bot_name("Open bot selection modal - Claude 5.5 Haiku is currently selected"),
                         "Claude 5.5 Haiku")
        self.assertEqual(bd.selected_bot_name("Close bot selection modal - Perplexity is currently selected"),
                         "Perplexity")
        self.assertEqual(bd.selected_bot_name("something else"), "")

    def test_confirmed_needs_both_labels(self):
        pick = "Open bot selection modal - ChatGPT 6.1 (Sol) is currently selected"
        self.assertTrue(bd.bot_confirmed("ChatGPT 6.1 (Sol)", pick, "Your prompt to ChatGPT 6.1 (Sol)"))
        # Rule: wrong bot shown after selection must not pass.
        self.assertFalse(bd.bot_confirmed("ChatGPT 6.1 (Sol)", pick, "Your prompt to BoodleBot"))
        self.assertFalse(bd.bot_confirmed("ChatGPT 6.1 (Sol)", "Open bot selection modal - BoodleBot is currently "
                                          "selected", "Your prompt to ChatGPT 6.1 (Sol)"))
        self.assertFalse(bd.bot_confirmed("", pick, "Your prompt to ChatGPT 6.1 (Sol)"))


class Modes(unittest.TestCase):
    def test_all_off_is_clean(self):
        self.assertEqual(bd.mode_problems({n: False for n in bd.MODE_NAMES}, []), [])

    def test_coach_stuck_on(self):
        sw = {n: False for n in bd.MODE_NAMES}
        sw["Coach Mode"] = True
        self.assertIn("Coach Mode is on", bd.mode_problems(sw, []))

    def test_missing_switch_and_chip(self):
        sw = {"Coach Mode": False, "Comment Mode": False}  # Memory Mode not found
        probs = bd.mode_problems(sw, ["Coach"])
        self.assertIn("Memory Mode switch not found", probs)
        self.assertTrue(any(p.startswith("active mode chips") for p in probs))


class _FakeLocator:
    def __init__(self, page, kind):
        self._page = page
        self._kind = kind

    @property
    def first(self):
        return self

    def count(self):
        return self._page.counts.get(self._kind, 0)

    def is_visible(self):
        return self._page.visible.get(self._kind, False)

    def click(self, timeout=None):
        if self._kind in getattr(self._page, "fail_clicks", set()):
            raise TimeoutError("click intercepted")
        self._page.clicks.append((self._kind, timeout))
        if self._kind == "opener":
            self._page.visible["attach"] = True

    def dispatch_event(self, event, timeout=None):
        if self._kind in getattr(self._page, "fail_dispatch", set()):
            self._page.visible[self._kind] = False
            raise TimeoutError("dispatch failed")
        self._page.clicks.append((self._kind + "-dispatch", event))


class _FakePage:
    def __init__(self, counts, visible):
        self.counts = counts
        self.visible = visible
        self.clicks = []

    def get_by_role(self, role, name=None):
        return _FakeLocator(self, "attach")

    def locator(self, selector):
        return _FakeLocator(self, "opener")

    def wait_for_timeout(self, ms):
        pass


class OpenAttachMenu(unittest.TestCase):
    def test_hidden_attach_item_opens_menu_first(self):
        # Regression (2026-12-23): the closed popover still exposes a hidden Attach
        # button, so count() > 0 while click() can never succeed. Visibility must gate.
        page = _FakePage(counts={"attach": 1}, visible={"attach": False})
        bd.open_attach_menu(page)
        self.assertEqual(page.clicks, [("opener", 15000), ("attach", 15000)])

    def test_visible_attach_item_dispatches_without_opener(self):
        page = _FakePage(counts={"attach": 1}, visible={"attach": True})
        bd.open_attach_menu(page)
        self.assertEqual(page.clicks, [("attach-dispatch", "click")])

    def test_missing_attach_item_opens_menu_first(self):
        page = _FakePage(counts={"attach": 0}, visible={"attach": False})
        bd.open_attach_menu(page)
        self.assertEqual(page.clicks[0], ("opener", 15000))

    def test_failed_dispatch_falls_through_to_opener_path(self):
        # Live probe 2026-12-23: after set_modes_off the visible Attach item is
        # covered by the launch centered container; pointer click retries let the
        # hover-closed menu vanish. Dispatch first; if the panel closed under us,
        # reopen through the opener instead of clicking a gone item.
        page = _FakePage(counts={"attach": 1}, visible={"attach": True})
        page.fail_dispatch = {"attach"}
        bd.open_attach_menu(page)
        self.assertEqual(page.clicks, [("opener", 15000), ("attach", 15000)])


class Attachments(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix="boodle-test-files-"))

    def _file(self, name, body):
        p = self.dir / name
        p.write_text(body, encoding="utf-8")
        return p

    def test_manifest_unique_names(self):
        a = self._file("pack.md", "alpha")
        b_dir = self.dir / "sub"
        b_dir.mkdir()
        b = b_dir / "pack.md"
        b.write_text("beta", encoding="utf-8")
        m = bd.file_manifest([a, b])
        self.assertEqual(len({x["uploadName"] for x in m}), 2)  # same file name, different content
        self.assertTrue(m[0]["uploadName"].startswith("pack-") and m[0]["uploadName"].endswith(".md"))
        self.assertEqual(m[0]["size"], 5)

    def test_manifest_rejects_duplicate_content_and_missing(self):
        a = self._file("a.txt", "same")
        with self.assertRaises(ValueError):
            bd.file_manifest([a, a])
        with self.assertRaises(ValueError):
            bd.file_manifest([self.dir / "nope.txt"])

    def test_unaccepted_types(self):
        ps = self._file("deploy.ps1", "Write-Host hi")
        m = bd.file_manifest([ps])
        self.assertTrue(m[0]["uploadName"].endswith(".ps1.txt"))
        exe = self.dir / "tool.exe"
        exe.write_bytes(b"MZ")
        with self.assertRaises(ValueError):
            bd.file_manifest([exe])

    def test_chip_states(self):
        chips = [{"name": "a-1.md", "status": "\u201ca-1.md\u201d is finished processing"},
                 {"name": "b-2.md", "status": "Analysis 10% complete for \u201cb-2.md\u201d"},
                 {"name": "c-3.md", "status": "Processing failed for \u201cc-3.md\u201d"},
                 {"name": "", "status": "odd"}]
        shown, pending, errored = bd.chip_states(chips)
        self.assertEqual(shown, {"a-1.md", "b-2.md", "c-3.md"})
        self.assertEqual(pending, {"b-2.md"})
        self.assertEqual(errored, {"c-3.md"})

    def test_composer_comparison(self):
        m = [{"uploadName": "a-11111111.md"}, {"uploadName": "b-22222222.md"}]
        self.assertEqual(bd.attachment_problems(m, ["a-11111111.md", "b-22222222.md"]), ("", []))
        status, probs = bd.attachment_problems(m, ["a-11111111.md"])
        self.assertEqual(status, "ATTACH_MISMATCH")
        self.assertIn("missing: b-22222222.md", probs)
        status, probs = bd.attachment_problems(m, ["a-11111111.md", "b-22222222.md", "old.png"])
        self.assertEqual(status, "ATTACH_MISMATCH")
        status, probs = bd.attachment_problems(m, ["a-11111111.md", "b-22222222.md"], pending=["b-22222222.md"])
        self.assertEqual(status, "ATTACH_INCOMPLETE")
        status, _ = bd.attachment_problems(m, ["a-11111111.md", "b-22222222.md"], errored=["a-11111111.md"])
        self.assertEqual(status, "ATTACH_INCOMPLETE")


class ReplyState(unittest.TestCase):
    def test_generating(self):
        self.assertEqual(bd.reply_state(True, False, 99, True, 0), "generating")

    def test_complete_needs_all_three(self):
        self.assertEqual(bd.reply_state(False, True, 15, True, 0), "complete")
        self.assertEqual(bd.reply_state(False, True, 14, True, 0), "settling")   # not stable long enough
        self.assertEqual(bd.reply_state(False, True, 60, False, 0), "settling")  # terminal check fails

    def test_missing_indicator(self):
        self.assertEqual(bd.reply_state(False, False, 60, True, 5), "settling")
        self.assertEqual(bd.reply_state(False, False, 60, True, 30), "no-indicator")

    def test_refusal(self):
        self.assertTrue(bd.is_refusal("I'm sorry, but I can't help with that."))
        self.assertFalse(bd.is_refusal("ready"))
        self.assertFalse(bd.is_refusal("x" * 700 + " I can't help with that"))


class Evidence(unittest.TestCase):
    def test_redaction_allowlist(self):
        nodes = [
            {"tag": "BUTTON", "role": "button", "name": "Submit prompt", "disabled": True, "inMessage": False},
            {"tag": "A", "role": "", "name": "My wife's computer and a bitlocker key", "href": "/c/abc?x=1",
             "inMessage": True},
            {"tag": "H3", "role": "", "name": "Stephen Swan Just now", "inMessage": True},
            {"tag": "BUTTON", "role": "button", "name": "Copy secret-looking text", "inMessage": True},
        ]
        out = bd.redact_nodes(nodes)
        self.assertEqual(out[0]["name"], "Submit prompt")
        self.assertTrue(out[0]["disabled"])
        self.assertTrue(out[1]["name"].startswith("<len "))
        self.assertEqual(out[1]["href"], "/c/abc")
        self.assertTrue(out[2]["name"].startswith("<len "))
        self.assertTrue(out[3]["name"].startswith("<len "))  # inside a message: redacted even for a button
        self.assertNotIn("bitlocker", json.dumps(out))

    def test_acl(self):
        text = ("C:\\Users\\me\\App Data\\Metra\\boodlebox\\evidence NT AUTHORITY\\SYSTEM:(OI)(CI)(F)\n"
                "                                       BUILTIN\\Administrators:(OI)(CI)(F)\n"
                "                                       CORP\\me:(OI)(CI)(F)\n\n"
                "Successfully processed 1 files; Failed processing 0 files\n")
        folder = "C:\\Users\\me\\App Data\\Metra\\boodlebox\\evidence"
        self.assertEqual(bd.acl_problems(text, "CORP\\me", folder), [])
        leaky = text.replace("CORP\\me:(OI)(CI)(F)", "CORP\\me:(OI)(CI)(F)\n    Everyone:(OI)(CI)(RX)")
        self.assertEqual(bd.acl_problems(leaky, "CORP\\me", folder), ["Everyone"])
        self.assertEqual(bd.acl_problems(text, "CORP\\someoneelse", folder), ["CORP\\me"])
        # Rule: an owner-named extra reader is allowed; anyone else still blocks.
        two = text.replace("CORP\\me:(OI)(CI)(F)", "CORP\\me:(OI)(CI)(F)\n    CORP\\me.other:(OI)(CI)(F)")
        self.assertEqual(bd.acl_problems(two, "CORP\\me", folder), ["CORP\\me.other"])
        self.assertEqual(bd.acl_problems(two, "CORP\\me", folder, ["corp\\ME.other"]), [])


class RuntimeSafety(unittest.TestCase):
    @unittest.skipIf(shutil.which("git") is None, "git not installed")
    def test_inside_git_tree(self):
        root = Path(tempfile.mkdtemp(prefix="boodle-test-git-"))
        subprocess.run(["git", "init", "-q", str(root)], check=True)
        (root / "a" / "b").mkdir(parents=True)
        self.assertTrue(bd.inside_git_tree(root / "a" / "b"))
        self.assertTrue(bd.inside_git_tree(root / "not-yet" / "made"))  # nearest existing parent decides
        (root / ".gitignore").write_text("ignored/\n", encoding="utf-8")
        (root / "ignored").mkdir()
        self.assertFalse(bd.inside_git_tree(root / "ignored"))  # an ignored folder cannot be committed
        self.assertFalse(bd.inside_git_tree(Path(tempfile.mkdtemp(prefix="boodle-test-nogit-"))))

    def test_ledger_prune(self):
        now = datetime(2026, 12, 12, tzinfo=timezone.utc)
        old = (now - timedelta(days=91)).strftime("%Y-%m-%dT%H:%M:%SZ")
        new = (now - timedelta(days=5)).strftime("%Y-%m-%dT%H:%M:%SZ")
        lines = [json.dumps({"atUtc": old, "x": 1}), json.dumps({"atUtc": new, "x": 2}), "not json"]
        kept = bd.prune_ledger_lines(lines, now=now)
        self.assertEqual(len(kept), 1)
        self.assertIn('"x": 2', kept[0])

    def test_attempt_rows_and_ids(self):
        a = bd.new_attempt_id()
        self.assertRegex(a, r"^\d{8}T\d{6}Z-[0-9a-f]{6}$")
        lines = [json.dumps({"attempt": a, "phase": "sent"}), json.dumps({"attempt": "other"})]
        self.assertEqual(len(bd.attempt_rows(lines, a)), 1)
        self.assertNotEqual(bd.reference_token(a), bd.reference_token(bd.new_attempt_id()))

    def test_lane_ready(self):
        self.assertFalse(bd.lane_ready({}, "review"))
        self.assertFalse(bd.lane_ready({"review": {"readyUtc": "2026-12-12T00:00:00Z"}}, "review"))
        self.assertTrue(bd.lane_ready({"review": {"readyUtc": "2026-12-12T00:00:00Z", "attempts": ["x"]}}, "review"))

    def test_urls(self):
        self.assertTrue(bd.is_boodle_url("https://box.boodle.ai/launch/chat"))
        self.assertFalse(bd.is_boodle_url("https://box.boodle.ai.evil.example/c/x"))
        self.assertEqual(bd.chat_id("https://box.boodle.ai/c/c4919c4b-55f6-4c70-9da0-b25d9681b6d8"),
                         "c4919c4b-55f6-4c70-9da0-b25d9681b6d8")
        self.assertEqual(bd.chat_id("https://box.boodle.ai/launch/chat"), "")
        self.assertEqual(bd.normalize_chat_url("https://box.boodle.ai/c/c4919c4b-55f6-4c70-9da0-b25d9681b6d8?x=1"),
                         "https://box.boodle.ai/c/c4919c4b-55f6-4c70-9da0-b25d9681b6d8")
        self.assertEqual(bd.normalize_chat_url("https://example.com/nope"), "https://example.com/nope")


class Args(unittest.TestCase):
    def test_runtime_in_repo_refused(self):
        if shutil.which("git") is None:
            self.skipTest("git not installed")
        root = Path(tempfile.mkdtemp(prefix="boodle-test-repo-"))
        subprocess.run(["git", "init", "-q", str(root)], check=True)
        code = bd.main(["session", "status", "--runtime", str(root / "rt")])
        self.assertEqual(code, 2)

    def test_ask_needs_valid_bot(self):
        with self.assertRaises(SystemExit):
            bd.parse_args(["ask", "--text-file", "x.txt", "--bot", "not a handle"])

    def test_attempt_format(self):
        with self.assertRaises(SystemExit):
            bd.parse_args(["abandon", "--attempt", "../../etc"])

    def test_delete_chat_args(self):
        url = "https://box.boodle.ai/c/c4919c4b-55f6-4c70-9da0-b25d9681b6d8"
        args = bd.parse_args(["delete-chat", "--chat-url", url, "--expect-hash", "a" * 64, "--project", "Demo"])
        self.assertEqual(args.mode, "delete-chat")
        self.assertEqual(args.chat_url, url)
        with self.assertRaises(SystemExit):
            bd.parse_args(["delete-chat", "--chat-url", url])
        with self.assertRaises(SystemExit):
            bd.parse_args(["delete-chat", "--expect-hash", "a" * 64])



HASH = "c" * 64


MARKS = ["K7QX-92MD", "W4TR-HN83"]
PACK = ("===== BEGIN pack-diff.md =====\n" + "### Sources/A.swift [code]\n" + "+let a = 1\n" * 200
        + "### REVIEW-CASES.md [docs]\ndiff --git a/REVIEW-CASES.md b/REVIEW-CASES.md\n@@ -0,0 +1,5 @@\n"
        + "+# Cases\n+1. Clocks change tonight.\n+   1. a nested step\n+2. The list is empty.\n+3. Two stops tie.\n"
        + "### Sources/B.swift [code]\n+7. not a case\n" + "+let b = 2\n" * 200 + "===== END pack-diff.md =====\n")


def case_line(n, outcome="holds"):
    return f"Case {n} | 23:30 on Nov 1, zone Indianapolis | start 23:30, end 01:30 next day | A.swift, window() | {outcome}"


def filled_review(kind="diff", project="Demo", content_hash=HASH, canary="End of Demo diff document cccccccc",
                  verdict="changes-requested", end=None, marks=None, cases=()):
    """A complete review block the way a bot fills in the form."""
    heading = f"{project} External Review" if kind == "diff" else f"{project} Plan Review"
    hash_field = "contentHash" if kind == "diff" else "planHash"
    lines = [f"## {heading}", "reviewer: BoodleBox @chatgpt-6.1", f"reviewType: {kind}", f"project: {project}",
             f"{hash_field}: {content_hash}", f"verdict: {verdict}"]
    if kind == "diff":
        lines += [f"pageMarks: {', '.join(MARKS if marks is None else marks)}", "evidenceInspected: scripts/a.ps1"]
    lines += ["", "### Verified", "- the lock is released on every path"]
    if canary:
        lines.append(f"- {canary}")
    lines += ["", "### Findings", "- Medium | scripts/a.ps1 | missing null check"]
    if cases:
        lines += ["", "### Cases", *cases]
    if kind == "plan":
        lines += ["", "### Questions", "- which lane first?"]
    lines += ["", end or ("NEEDS_SOURCE: NONE" if kind == "diff" else "END_OF_REVIEW")]
    return "\n".join(lines)


def reply_of(block, before="Here is the review:", after=""):
    return {"text": f"{before}\nmarkdown\nCopy\n{block}\n{after}", "pres": [block], "dataId": "m1-response"}


class Citations(unittest.TestCase):
    def test_maps_only_from_link_elements(self):
        text = "Claim A [1] and claim B [2] plus orphan [3].\n\n## Sources\n"
        links = [
            {"text": "[1]", "href": "https://example.com/a"},
            {"text": "2", "href": "https://example.com/b"},
            {"text": "extra", "href": "https://example.com/c"},
        ]
        m = bd.map_citations(text, links)
        self.assertEqual(m["citationsMapped"], {"1": "https://example.com/a", "2": "https://example.com/b"})
        self.assertEqual(m["unmappedCitations"], [3])
        self.assertEqual(m["sources"], ["https://example.com/a", "https://example.com/b", "https://example.com/c"])

    def test_never_infers_missing_urls(self):
        m = bd.map_citations("Only [1] here", [{"text": "see docs", "href": "https://example.com/x"}])
        self.assertEqual(m["citationsMapped"], {})
        self.assertEqual(m["unmappedCitations"], [1])
        self.assertEqual(m["sources"], ["https://example.com/x"])

    def test_sources_terminal_accepts_heading_without_links(self):
        self.assertTrue(bd.has_sources_section({"text": "## Sources\nNone found.", "links": []}))
        self.assertTrue(bd.has_sources_section({"text": "body", "links": [{"text": "[1]", "href": "https://x.test"}]}))
        self.assertFalse(bd.has_sources_section({"text": "no section", "links": []}))
        self.assertTrue(bd.TERMINAL_CHECKS["sources"]({"text": "Sources:\n- none", "links": []}))


class ReviewLane(unittest.TestCase):
    def test_prompt_names_the_bot_as_reviewer(self):
        text = bd.review_prompt("diff", "Demo", HASH, "End of Demo diff document cccccccc", "@chatgpt-6.1")
        self.assertIn("reviewer: BoodleBox @chatgpt-6.1", text)
        self.assertNotIn("Microsoft 365 Copilot", text)
        self.assertIn(f"contentHash: {HASH}", text)
        plan = bd.review_prompt("plan", "Demo", HASH, "End of Demo plan document cccccccc", "@claude55-opus")
        self.assertIn("reviewer: BoodleBox @claude55-opus", plan)
        self.assertIn("END_OF_REVIEW", plan)

    def test_valid_review(self):
        review, problems = bd.check_review(reply_of(filled_review()), "diff", "Demo", HASH,
                                           "End of Demo diff document cccccccc")
        self.assertEqual(problems, [])
        self.assertTrue(review.startswith("## Demo External Review"))
        self.assertTrue(review.rstrip().endswith("NEEDS_SOURCE: NONE"))
        _, plan_problems = bd.check_review(reply_of(filled_review("plan", canary="End of Demo plan document cc")),
                                           "plan", "Demo", HASH, "End of Demo plan document cc")
        self.assertEqual(plan_problems, [])

    def test_malformed_and_partial_reviews(self):
        canary = "End of Demo diff document cccccccc"
        cases = {
            "hash": filled_review(content_hash="d" * 64),
            "verdict": filled_review(verdict="approve | changes-requested | blocked"),
            "canary": filled_review(canary=""),
            "partial": filled_review().split("### Findings")[0],
        }
        for name, block in cases.items():
            _, problems = bd.check_review(reply_of(block), "diff", "Demo", HASH, canary)
            self.assertTrue(problems, name)
        _, problems = bd.check_review({"text": "Sorry, I cannot do that.", "pres": []}, "diff", "Demo", HASH, canary)
        self.assertEqual(problems, ["heading missing"])

    def test_text_outside_the_review_fails(self):
        coach = "Coach tip: " + "think about your audience and goals. " * 500
        _, problems = bd.check_review(reply_of(filled_review(), after=coach), "diff", "Demo", HASH,
                                      "End of Demo diff document cccccccc")
        self.assertTrue(any("outside the review" in p for p in problems))

    def test_plan_reviews_keep_the_short_limit_and_the_last_line(self):
        block = filled_review("plan", canary="End of Demo plan document cc")
        _, problems = bd.check_review(reply_of(block, after="Coach tip: " + "think about your goals. " * 40),
                                      "plan", "Demo", HASH, "End of Demo plan document cc")
        self.assertTrue(any("outside the review" in p for p in problems))
        self.assertEqual(bd.review_prompt("plan", "Demo", HASH, "last line", "@x"),
                         bd.cr.plan_prompt("Demo", HASH, "last line").replace(
                             "reviewer: Microsoft 365 Copilot", "reviewer: BoodleBox @x"))

    def test_end_line_terminal_check(self):
        self.assertTrue(bd.end_line_present(reply_of(filled_review()), "NEEDS_SOURCE:"))
        self.assertFalse(bd.end_line_present(reply_of(filled_review().split("NEEDS_SOURCE")[0]), "NEEDS_SOURCE:"))
        self.assertTrue(bd.end_line_present({"text": "**END_OF_REVIEW**", "pres": []}, "END_OF_REVIEW"))

    def test_round2_sources_stay_inside_the_repo(self):
        root = Path(tempfile.mkdtemp(prefix="boodle-repo-"))
        outside = Path(tempfile.mkdtemp(prefix="boodle-outside-"))
        try:
            (root / "scripts").mkdir()
            (root / "scripts" / "a.ps1").write_text("function A {}", encoding="utf-8")
            (outside / "secret.ps1").write_text("x", encoding="utf-8")
            folder = root.parent / (root.name + "-stage")
            staged, names = bd.stage_round2_sources(
                ["scripts/a.ps1", "../" + outside.name + "/secret.ps1", str(outside / "secret.ps1"), "gone.ps1"],
                str(root), folder)
            self.assertEqual(names, ["scripts/a.ps1"])
            self.assertEqual([s.name for s in staged], ["a.ps1"])
            shutil.rmtree(folder, ignore_errors=True)
        finally:
            shutil.rmtree(root, ignore_errors=True)
            shutil.rmtree(outside, ignore_errors=True)

    def test_review_args(self):
        base = ["review", "--bot", "@chatgpt-6.1", "--project", "Demo", "--pack-file", "x.md"]
        ok = bd.parse_args(base + ["--hash", HASH, "--gate-branch", "bite/x", "--gate-head", "a" * 40])
        self.assertEqual((ok.kind, ok.gate_branch), ("diff", "bite/x"))
        self.assertEqual(bd.run_label(ok, "review"), "Demo.review-diff")
        bad = [
            base + ["--hash", "short", "--gate-branch", "b", "--gate-head", "a" * 40],
            base + ["--hash", HASH],
            base + ["--hash", HASH, "--kind", "plan"],
            ["review", "--bot", "nope!", "--hash", HASH, "--pack-file", "x", "--kind", "plan", "--plan-path", "p"],
        ]
        for argv in bad:
            with self.assertRaises(SystemExit, msg=argv), open(os.devnull, "w") as quiet:
                saved, sys.stderr = sys.stderr, quiet
                try:
                    bd.parse_args(argv)
                finally:
                    sys.stderr = saved
        plan = bd.parse_args(base + ["--hash", HASH, "--kind", "plan", "--plan-path", "plans/x.plan.md"])
        self.assertEqual(bd.run_label(plan, "review"), "Demo.review-plan")


class ReviewQuality(unittest.TestCase):
    """The rules of 2026-12-30: problems first, a read check the bot must earn, every case answered."""

    def checks(self, cases=(1, 2, 3), lines=None, **kw):
        lines = [case_line(n) for n in cases] if lines is None else lines
        review, problems = bd.check_review(reply_of(filled_review(cases=lines, **kw)), "diff", "Demo", HASH)
        self.assertEqual(problems, [])
        return bd.review_checks(review, MARKS, list(cases))

    def test_request_asks_for_problems_first_and_leaks_no_check(self):
        text = bd.review_prompt("diff", "Demo", HASH, "End of Demo diff document cccccccc", "@x", cases=[1, 2, 3])
        self.assertLess(text.index("### Findings"), text.index("### Cases"))
        self.assertLess(text.index("### Cases"), text.index("### Verified"))
        for n in (1, 2, 3):
            self.assertIn(f"Case {n} | ", text)
        self.assertNotIn("reviewDepth", text)
        self.assertNotIn("End of Demo diff", text)
        self.assertNotRegex(text, r"[A-Z0-9]{4}-[A-Z0-9]{4}\b")
        for word in ("must", "do not", "ignore", "never", "required", "exactly"):
            self.assertNotRegex(text.lower(), rf"\b{word}\b")
        self.assertNotIn("Cases", bd.review_prompt("diff", "Demo", HASH, "", "@x"))
        self.assertIn("CHECK CODE:", text)

    def test_no_second_round_is_not_promised(self):
        self.assertIn("send it over", bd.review_prompt("diff", "Demo", HASH, "", "@x"))
        self.assertNotIn("send it over", bd.review_prompt("diff", "Demo", HASH, "", "@x", can_send=False))

    def test_marks_are_random_and_placed_deep_in_the_attachment(self):
        self.assertNotEqual(bd.new_marks(), bd.new_marks())
        out = bd.place_marks(PACK, MARKS)
        first, second = out.index(MARKS[0]) / len(out), out.index(MARKS[1]) / len(out)
        self.assertTrue(0.4 < first < 0.6, first)
        self.assertTrue(0.85 < second < 0.98, second)
        far = "### A.swift [code]\n" + "+x\n" * 7800 + "### Z.swift [code]\n" + "+y\n" * 2200  # Last boundary at 78%.
        self.assertGreater(bd.place_marks(far, MARKS).index(MARKS[1]) / len(far), 0.9)
        self.assertEqual(re.sub(r"\n\nCHECK CODE: \S+\n", "", out), PACK)

    def test_case_numbers_come_from_the_case_file_only(self):
        self.assertEqual(bd.pack_cases(PACK), [1, 2, 3])
        self.assertEqual(bd.pack_case_texts(PACK),
                         {1: "Clocks change tonight.", 2: "The list is empty.", 3: "Two stops tie."})
        self.assertEqual(bd.pack_cases("### Sources/A.swift [code]\n+1. x\n"), [])
        with self.assertRaises(ValueError):
            bd.pack_cases("### REVIEW-CASES.md [docs]\n+- a bullet\n### B.swift [code]\n")
        self.assertEqual(bd.pack_cases("### REVIEW-CASES.md [docs]\ndeleted file mode 100644\n-1. gone\n"), [])

    def test_case_answering_a_different_question_is_not_answered(self):
        case_texts = {
            1: "Tonight, now is 6:50 PM, event starts at 7:30 PM. What are the dinner, event and dessert times?",
            2: "The sheet is opened outside date night. Does anything from date night leak into the normal suggestions?",
        }
        good = [
            "Case 1 | Tonight, now is 6:50 PM, event starts at 7:30 PM | now=6:50 PM | dinner=7:00 PM | A.swift, times() | holds",
            "Case 2 | Sheet opened outside date night, does anything leak into normal suggestions | normal mode | no date night state | A.swift, load() | holds",
        ]
        off_topic = [
            good[0],
            "Case 2 | Date night search with Free spend filter | spend=.freeOnly | dinner still shown | A.swift, isDinner() | holds",
        ]
        c_good = bd.review_checks(filled_review(verdict="approve", cases=good), MARKS, [1, 2], case_texts=case_texts)
        self.assertEqual((c_good["status"], c_good["casesAnswered"]), ("", 2))
        c_bad = bd.review_checks(filled_review(verdict="approve", cases=off_topic), MARKS, [1, 2], case_texts=case_texts)
        self.assertEqual((c_bad["status"], c_bad["casesSkipped"]), ("REVIEW_INCOMPLETE", [2]))

    def test_full_review_counts(self):
        c = self.checks(verdict="approve")
        self.assertEqual((c["status"], c["reviewDepth"], c["countsForGate"], c["casesAnswered"]), ("", "L1", True, 3))

    def test_wrong_or_missing_marks_are_not_proven_read(self):
        for marks in ([], ["K7QX-92MD"], ["K7QX-92MD", "AAAA-BBBB"], ["none", "none"]):
            c = self.checks(verdict="approve", marks=marks or ["-"])
            self.assertEqual(c["status"], "REVIEW_NOT_PROVEN_READ", marks)
            self.assertFalse(c["countsForGate"])
            self.assertEqual(c["reviewDepth"], "")
        self.assertFalse(bd.read_check(filled_review(), []))  # A submission without marks proves nothing.
        self.assertTrue(bd.read_check(filled_review(marks=["`k7qx-92md`", "w4tr-hn83"]), MARKS))
        self.assertFalse(bd.read_check(filled_review(marks=["K7QX92MDW4TRHN83"]), MARKS))  # One concatenated token.
        self.assertFalse(bd.read_check(filled_review(marks=["K7QX-92MD", "K7QX-92MD"]), MARKS))  # A duplicate.
        self.assertFalse(bd.read_check(filled_review(marks=["K7QX-92MD", "W4TR-HN83", "EXTRA1"]), MARKS))  # An extra token.

    def test_skipped_case_is_incomplete(self):
        c = self.checks(verdict="approve", lines=[case_line(1), case_line(3)])
        self.assertEqual((c["status"], c["casesSkipped"]), ("REVIEW_INCOMPLETE", [2]))
        for bare in ("Case 2: holds", "Case 2 | | | | holds", "Case 2 | " + bd.CASE_PLACEHOLDER):
            c = self.checks(lines=[case_line(1), bare, case_line(3)])
            self.assertEqual(c["casesSkipped"], [2], bare)
        self.assertEqual(self.checks(lines=()).get("status"), "REVIEW_INCOMPLETE")

    def test_cant_tell_or_fails_blocks_an_approval_only(self):
        for outcome in ("can't tell", "can\u2019t tell", "cannot tell", "fails"):
            lines = [case_line(1), case_line(2, outcome), case_line(3)]
            self.assertEqual(self.checks(verdict="approve", lines=lines)["status"], "REVIEW_UNSETTLED", outcome)
            self.assertEqual(self.checks(verdict="changes-requested", lines=lines)["status"], "", outcome)

    def test_case_answers_in_other_layouts(self):
        text = ("### Cases\n**Case 1**\nInputs: 23:30. Ends 01:30 next day, see A.swift window().\nOutcome: **fails**\n\n"
                "| Case 2 | an empty list | count is 0, so nil | A.swift, first() | holds |\n"
                "3. Two stops tie at 4.5 km, sorted by name in B.swift sort(): holds\n### Verified\n- x\n")
        self.assertEqual(bd.parse_case_answers(text, [1, 2]), {1: "fails", 2: "holds"})
        numbered = "### Cases\n1. 23:30 gives 01:30 in A.swift window(): holds\n2. empty list gives nil in A.swift: fails\n"
        self.assertEqual(bd.parse_case_answers(numbered, [1, 2]), {1: "holds", 2: "fails"})

    def test_the_form_copied_back_is_rejected(self):
        text = bd.review_prompt("diff", "Demo", HASH, "", "@x", cases=[1, 2, 3])
        form = text.split("```markdown\n")[1].rsplit("\n```", 1)[0]
        _, problems = bd.check_review(reply_of(form), "diff", "Demo", HASH)
        self.assertTrue(any("placeholders" in p for p in problems))
        # A verdict typed over the form changes nothing.
        typed = form.replace("<approve | changes-requested | blocked>", "approve")
        review, problems = bd.check_review(reply_of(typed), "diff", "Demo", HASH)
        self.assertTrue(problems)
        c = bd.review_checks(review, MARKS, [1, 2, 3])
        self.assertEqual((c["status"], c["casesAnswered"]), ("REVIEW_NOT_PROVEN_READ", 0))

    def test_metra_writes_the_check_lines_not_the_reviewer(self):
        review = filled_review(verdict="approve", cases=[case_line(1)]).replace(
            "evidenceInspected:", "reviewDepth: L3\n**readCheck**: passed\ncountsForGate: yes\nevidenceInspected:")
        out = bd.stamp_review(review, bd.review_checks(review, ["ZZZZ-ZZZZ", "YYYY-YYYY"], [1, 2]))
        self.assertNotIn("reviewDepth", out)
        self.assertEqual(out.count("countsForGate"), 1)
        self.assertIn("countsForGate: no", out)
        self.assertIn("readCheck: not proven", out)
        good = bd.stamp_review(review, bd.review_checks(review, MARKS, [1]))
        self.assertIn("reviewDepth: L1", good)
        self.assertNotIn("L3", good)
        self.assertIn("caseCheck: 1 of 1 answered; 0 fail; 0 can't tell", good)

    def test_named_files_resolve_for_the_second_round(self):
        allowed = ["Sources/A.swift", "Sources/Store.swift", "Old/Store.swift"]
        ask = "NEEDS_SOURCE: `A.swift`, Store.swift, sources/store.swift, Gone.swift"
        self.assertEqual(bd.resolve_needs(ask, allowed, 5),
                         (["Sources/A.swift", "Sources/Store.swift"], ["Store.swift", "Gone.swift"]))
        self.assertEqual(bd.resolve_needs(ask, allowed, 0)[0], [])
        self.assertEqual(bd.resolve_needs("NEEDS_SOURCE: NONE", allowed, 5), ([], []))


class ReviewFinish(unittest.TestCase):
    """finish_review with the browser calls stubbed: which status is recorded and what is saved."""

    def run_replies(self, *blocks, allowed=(), max_files=5, marks=MARKS, cases=(1, 2)):
        root = Path(tempfile.mkdtemp(prefix="boodle-finish-"))
        self.addCleanup(shutil.rmtree, root, True)
        (root / "replies").mkdir()
        (root / "repo").mkdir()
        for name in allowed:
            (root / "repo" / name).write_text("let x = 1", encoding="utf-8")
        run = types.SimpleNamespace(runtime=root, attempt="20261230T120000Z-aaaaaa", states=[])
        run.state = lambda status, **kw: run.states.append({"status": status, **kw})
        run.ledger = lambda **kw: None
        replies, self.sent = [reply_of(b) for b in blocks], []
        stubs = {"read_reply": lambda *a, **k: (None, replies.pop(0)), "save_reply": lambda *a: None,
                 "finish": lambda *a: None, "attach_files": lambda *a: (None, []),
                 "type_and_submit": lambda page, text: self.sent.append(text)}
        sub = {"bot": "@x", "kind": "diff", "project": "Demo", "hash": HASH, "hashField": "contentHash", "path": "s",
               "marks": marks, "cases": list(cases), "allowed": list(allowed), "maxFiles": max_files,
               "repoRoot": str(root / "repo")}
        with mock.patch.multiple(bd, **stubs):
            code = bd.finish_review(run, None, None, "chat", sub, types.SimpleNamespace(timeout=1))
        return code, run.states[-1]

    def test_ready_and_refused(self):
        both = [case_line(1), case_line(2)]
        code, state = self.run_replies(filled_review(verdict="approve", cases=both))
        self.assertEqual((code, state["status"], state["acceptance"]["valid"]), (0, "REVIEW_READY", True))
        self.assertIn("countsForGate: yes", Path(state["reviewFile"]).read_text(encoding="utf-8"))
        record = json.loads(Path(state["reviewFile"] + ".checks.json").read_text(encoding="utf-8"))
        self.assertEqual((record["countsForGate"], record["contentHash"]), (True, HASH))
        self.assertEqual(record["sha256"], bd.sha256_bytes(Path(state["reviewFile"]).read_bytes()))
        code, state = self.run_replies(filled_review(verdict="approve", cases=both), marks=[])
        self.assertEqual((code, state["status"], state["acceptance"]["valid"]), (4, "REVIEW_NOT_PROVEN_READ", False))
        self.assertIn("countsForGate: no", Path(state["reviewFile"]).read_text(encoding="utf-8"))
        code, state = self.run_replies(filled_review(verdict="approve", cases=both[:1]))
        self.assertEqual((code, state["status"]), (4, "REVIEW_INCOMPLETE"))

    def test_second_round_settles_a_cant_tell(self):
        first = filled_review(verdict="approve", cases=[case_line(1), case_line(2, "can't tell")],
                              end="NEEDS_SOURCE: Store.swift")
        second = filled_review(verdict="approve", marks=["-"], cases=[case_line(1), case_line(2)])
        code, state = self.run_replies(first, second, allowed=["Store.swift"])
        self.assertEqual((code, state["status"], state["rounds"]), (0, "REVIEW_READY", 2))
        self.assertIn("Store.swift", self.sent[0])
        code, state = self.run_replies(first, allowed=["Store.swift"], max_files=0)
        self.assertEqual((code, state["status"], self.sent), (4, "REVIEW_UNSETTLED", []))
        self.assertTrue(any("Store.swift" in p for p in state["problems"]))

    def test_second_round_that_skips_a_case_is_incomplete(self):
        first = filled_review(verdict="approve", cases=[case_line(1), case_line(2, "can't tell")],
                              end="NEEDS_SOURCE: Store.swift")
        code, state = self.run_replies(first, filled_review(verdict="approve", cases=[case_line(2)]), allowed=["Store.swift"])
        self.assertEqual((code, state["status"]), (4, "REVIEW_INCOMPLETE"))


if __name__ == "__main__":
    unittest.main()
