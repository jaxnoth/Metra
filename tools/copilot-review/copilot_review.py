"""Metra Copilot review driver: sends an inspect pack or plan pack to Microsoft 365 Copilot and saves the reply.

Called by `.\\metra.ps1 inspect copilot`. Not meant to be run by hand, but it can be:

  python copilot_review.py login --profile DIR
  python copilot_review.py diff  --project P --hash H --pack-file F [--pack-file F ...] --runtime DIR --profile DIR
                                 [--repo-root R --allowed-json FILE --max-files 5] [--copilot-project NAME] [--hold]
  python copilot_review.py plan  --project P --hash H --pack-file F --runtime DIR --profile DIR [--hold]

  python copilot_review.py session start|stop|status --runtime DIR --profile DIR
  python copilot_review.py snapshot --runtime DIR
  python copilot_review.py step goto --url URL
  python copilot_review.py step open-project --copilot-project NAME
  python copilot_review.py step click-code
  python copilot_review.py step send --text-file F [--file F ...]
  python copilot_review.py step read-reply --project P --hash H [--review-mode plan] [--no-last-line]

Attach mode: `session start` opens Copilot once in a browser that stays open (debugging port on 127.0.0.1
only, recorded in <runtime>/session.json). diff and plan always run in a session: they attach to the running
one, or start one (closed again after a clean finish; left open on anything that needs attention), so a
failure stays on screen. `--one-shot` keeps the old launch-and-close run. `snapshot` (read-only) and the single `step` actions then work against that same tab:
look, fix one thing, continue in the same chat. `session stop` closes the browser. Every send is one explicit
command; nothing here retries. One driver run at a time per runtime folder (<runtime>/driver.lock); a second
run exits with BUSY and names the run that holds the lock.

Flow (diff): open a normal Copilot chat (home / new chat; --use-project keeps the legacy Copilot-project
path), send a short opener that carries the first 12 characters of the contentHash, find the new chat by that
hash needle (URL alone is not proof), attach the pack as one file with an EOF canary, and ask for a
`## <Project> External Review` block. Round 1 ends with a NEEDS_SOURCE line. When Copilot names changed source
files it could not judge, round 2 attaches only those raw files (repo files in the pack's file list, capped)
in the same chat. The final reply is saved to <runtime>/<project>-diff-review.md. A round 2 that does not
land, does not finish, says it could not read the files, or still asks for files it was sent stops the run as
ROUND2_NEEDS_ATTENTION with the chat left open; round 1 is saved beside it as
<project>-diff-round1-review.md and is never promoted to the final review automatically.

Flow (plan): same chat setup, one round, `## <Project> Plan Review` bound to planHash.

After the caller imports a hash-bound review, delete-chat removes the disposable conversation (confirmed gone).
cleanup reduces the ledger by conversation identity and retries eligible leftovers.

The driver never imports, never affirms a gate, and never edits the attachments. The caller imports.

State is written to <runtime>/<project>.<mode>.state.json; the last stdout line is `RESULT <json>`.
Statuses: CHAT_OPENED (plan, interim), AUTH_NEEDED, PROJECT_MISSING, NO_VERIFIED_CHAT, CHAT_GONE, SEND_BLOCKED, COPILOT_REFUSED,
REPLY_TIMEOUT, REPLY_INCOMPLETE, REVIEW_READY, DRIVER_ERROR, LOGIN_DONE, BUSY (exit 8), NO_SESSION,
SESSION_*, STEP_*, SNAPSHOT, DELETED, DELETE_FAILED, CLEANUP_*.
Failure statuses carry an `evidence` entry: a screenshot and the page HTML under <runtime>/evidence.
"""
import argparse
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

COPILOT_ORIGIN = "https://copilot.cloud.microsoft"
HOME_URL = COPILOT_ORIGIN + "/home"
SECTION_NAMES = ("Verified", "Not verified", "Findings", "Questions", "Missing visibility", "Recommendation", "Observed")


def utc_now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def log(msg):
    print(msg, flush=True)


# ---------------------------------------------------------------------------
# Pure helpers (no browser). Covered by tests/copilot_review_selftest.py.
# ---------------------------------------------------------------------------

def build_single_file(project, pack_files, content_hash, out_dir, label):
    """Concatenate the pack files into one plain document that ends with a recognizable last line.

    The reviewer quotes that last line to show the whole attachment was read. Wording stays neutral
    (no "canary", no instructions to the reader) so the attachment itself does not look like a prompt.
    """
    what = "code change and its review notes" if label == "diff" else "plan"
    parts = [f"# {project} {what} (reference {content_hash[:12]})\n\n"
             "Files in this document, in order: " + ", ".join(Path(p).name for p in pack_files) + ".\n"]
    for path in pack_files:
        text = Path(path).read_text(encoding="utf-8").rstrip()
        name = Path(path).name
        parts.append(f"\n\n===== BEGIN {name} =====\n\n{text}\n\n===== END {name} =====\n")
    canary = f"End of {project} {label} document {content_hash[:8]}"
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{project}-{label}-{content_hash[:8]}.md"
    out.write_text("".join(parts) + f"\n{canary}\n", encoding="utf-8")
    return out, canary


def clean_reply(text):
    """Drop the 'Copilot said:' label the chat page puts before a reply."""
    return re.sub(r"^\s*Copilot said:\s*", "", (text or "").strip())


def extract_review(text, heading):
    """Return the review starting at its heading line, with rendered section labels restored as ### headings.

    Rendered chat text loses Markdown markers, so a `### Verified` heading reads back as a bare `Verified`
    line. The importer needs the heading form, so standalone section labels get `### ` back. The heading line
    itself becomes `## <heading>`. Returns '' when the heading is missing.
    """
    text = clean_reply(text).replace("\r\n", "\n")
    m = re.search(rf"(?m)^\s*(?:#+\s*)?\**{re.escape(heading)}\**\s*$", text)
    if not m:
        return ""
    body = text[m.end():]
    lines = []
    for line in body.split("\n"):
        bare = line.strip().strip("*").rstrip(":").strip()
        if bare in SECTION_NAMES and not line.lstrip().startswith("#"):
            lines.append(f"### {bare}")
        else:
            lines.append(line.rstrip())
    return f"## {heading}\n" + "\n".join(lines).strip("\n") + "\n"


def parse_needs(reply, allowed, max_files):
    """Repository paths from the NEEDS_SOURCE line that are in the allowed set, in order, capped."""
    m = re.search(r"NEEDS_SOURCE:\s*(.*)", reply or "")
    if not m:
        return []
    allowed_map = {a.lower(): a for a in allowed}
    picked = []
    for token in m.group(1).split(","):
        path = token.strip().strip("`*. ").replace("\\", "/")
        key = path.lower()
        if key in allowed_map and allowed_map[key] not in picked:
            picked.append(allowed_map[key])
    return picked[:max_files]


UNREADABLE_RE = re.compile(
    r"(could\s*not|couldn.t|can\s*not|can.t|unable\s+to|was\s+not\s+able\s+to|were\s+not\s+able\s+to)\s+(be\s+)?"
    r"(retriev|access|open|read|load|view)\w*"
    r"|\b(not|aren.t|isn.t|weren.t|wasn.t)\s+(accessible|retrievable|readable|available|attached|included)\b",
    re.I,
)


def round2_source_problems(review, sources):
    """Signs that a round 2 review never read the files it was sent (2026-12-10 Colleague run).

    A sentence about the attachments/files/source saying they could not be retrieved, opened, or read, or a
    NEEDS_SOURCE line that still asks for files that were just attached. Empty list when round 2 looks usable.
    """
    problems = []
    for sentence in re.split(r"(?<=[.!?])\s+|\n", review or ""):
        if UNREADABLE_RE.search(sentence) and re.search(r"attach|file|source", sentence, re.I):
            problems.append("round 2 says the attached files could not be read: " + sentence.strip()[:160])
            break
    m = re.search(r"NEEDS_SOURCE:\s*(.*)", review or "")
    if m:
        asked = {p.strip().strip("`").replace("\\", "/").lower() for p in m.group(1).split(",")}
        again = [s for s in sources if s.lower() in asked]
        if again:
            problems.append("round 2 still asks for files it was sent: " + ", ".join(again))
    return problems


def field(text, name):
    m = re.search(rf"(?im)^\s*\**{re.escape(name)}\**\s*:\s*\**\s*(.+?)\s*$", text or "")
    return m.group(1).strip().strip("*`").strip() if m else ""


VERDICTS = ("approve", "changes-requested", "blocked", "pass", "conditional", "block")  # importer's accepted set
PLAN_END = "END_OF_REVIEW"
# Placeholder text from the fill-in form; any of these left in a reply means the form was not filled in.
FORM_PLACEHOLDERS = (
    "<approve | changes-requested | blocked>",
    "<files you looked at",
    "<what you checked and found correct>",
    "<the last line of the attached file>",
    "<severity> | <file> | <issue>",
    "<decisions I should make first>",
    "<changed files you would need in full",
)


def trim_at_end(review, end_prefix):
    """Cut anything after the last end-marker line (rendered chat text can trail UI labels or citations)."""
    lines = review.split("\n")
    for i in range(len(lines) - 1, -1, -1):
        if lines[i].strip().strip("`*").strip().upper().startswith(end_prefix.upper()):
            return "\n".join(lines[: i + 1]).rstrip() + "\n"
    return review


def review_problems(review, hash_field, hash_value, sections, end_prefix, canary=None):
    """Reasons an extracted review is not a finished, well-formed review; [] means it may be saved.

    A partial reply can carry the heading early, so stable text alone is not proof of completion. The
    review must also echo the hash, give an accepted verdict, contain every required section, include
    the canary when one was sent, and end with the final line the prompt asked for.
    """
    if not review:
        return ["heading missing"]
    problems = []
    if field(review, hash_field).strip("` ") != hash_value:
        problems.append(f"{hash_field} not echoed exactly")
    # Exactly one verdict word: a copied form line ("approve | changes-requested | blocked") must not pass.
    found = {t for t in re.findall(r"[a-z-]+", field(review, "verdict").lower()) if t in VERDICTS}
    if len(found) != 1 or "<" in field(review, "verdict"):
        problems.append(f"verdict not exactly one of {', '.join(VERDICTS[:3])}")
    left = [ph for ph in FORM_PLACEHOLDERS if ph in review]
    if left:
        problems.append("form placeholders left unfilled: " + "; ".join(left))
    for name in sections:
        if not re.search(rf"(?m)^### {re.escape(name)}\s*$", review):
            problems.append(f"### {name} section missing")
    if canary and canary not in review:
        problems.append("last line of the attachment not quoted")
    lines = [ln.strip().strip("`*").strip() for ln in review.strip().split("\n") if ln.strip().strip("`")]
    if not lines or not lines[-1].upper().startswith(end_prefix.upper()):
        problems.append(f"final line is not {end_prefix}")
    return problems


def _review_form(heading, kind, project, hash_field, hash_value, last_line_hint, extra_sections, end_line):
    """The fill-in form shared by every prompt. Field names are what inspect review import parses."""
    lines = [
        "```markdown",
        f"## {heading}",
        "reviewer: Microsoft 365 Copilot",
        f"reviewType: {kind}",
        f"project: {project}",
        f"{hash_field}: {hash_value}",
        "verdict: <approve | changes-requested | blocked>",
    ]
    if kind == "diff":
        lines += ["reviewDepth: L1", "evidenceInspected: <files you looked at, comma-separated>"]
    lines += ["", "### Verified", "- <what you checked and found correct>"]
    if last_line_hint:
        lines.append("- <the last line of the attached file>")
    lines += ["", "### Findings", "- <severity> | <file> | <issue>"]
    for name, hint in extra_sections:
        lines += ["", f"### {name}", f"- {hint}"]
    lines += ["", end_line, "```"]
    return "\n".join(lines)


def diff_prompt(project, content_hash, canary, round_no, sources=None):
    """Plain request plus fill-in form. Kept short and conversational: imperative rules aimed at the model
    ("only", "do not", "echo exactly") read like prompt injection to content filters (2026-12-09)."""
    form = _review_form(f"{project} External Review", "diff", project, "contentHash", content_hash,
                        round_no == 1, (),
                        "NEEDS_SOURCE: <changed files you would need in full to judge a finding, or NONE>")
    if round_no == 1:
        intro = (f"Hi! Could you review the attached {project} code change (reference {content_hash[:12]})? "
                 "The attachment has the diff plus its review notes.")
    else:
        intro = (f"Thanks! Here are the full current versions of {', '.join(sources)}. "
                 f"Could you update your review of the {project} change with them?")
    return (
        f"{intro}\n\nPlease reply here in the chat, filling in this form in a markdown code block. "
        "If a finding only comes from a file being cut short in the attachment, list that file on the "
        "NEEDS_SOURCE line instead of as a finding.\n\n" + form
    )


def opener_text(project, mode, content_hash, token):
    """The first message of a review chat and the exact substring used to find that chat again.

    Returned together so a wording change cannot break chat lookup (2026-12-09 NO_VERIFIED_CHAT).
    """
    kind = "code change" if mode == "diff" else "plan"
    needle = f"{content_hash[:12]}, {token}"
    return (f"Hi! I'd like your review of a {project} {kind} (reference {needle}). "
            "I'll attach it in my next message."), needle


def conversation_id(url):
    """Stable conversation identity from a Copilot conversation URL, or '' when absent."""
    if not url:
        return ""
    match = re.search(r"/conversation/([^/?#]+)", str(url), re.I)
    return match.group(1) if match else ""


def normalize_conversation_url(url):
    """Canonical conversation URL when an id is present; otherwise the trimmed original."""
    cid = conversation_id(url)
    if not cid:
        return (url or "").strip()
    return f"{COPILOT_ORIGIN}/chat/conversation/{cid}"


def parse_ledger_utc(value):
    """Parse ledger atUtc (Z or offset) to aware UTC datetime, or None."""
    text = (value or "").strip()
    if not text:
        return None
    try:
        if text.endswith("Z"):
            text = text[:-1] + "+00:00"
        return datetime.fromisoformat(text).astimezone(timezone.utc)
    except Exception:
        return None


def read_ledger_rows(path):
    """JSON objects from a JSONL ledger; bad lines skipped."""
    path = Path(path)
    if not path.is_file():
        return []
    rows = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            row = json.loads(line)
        except Exception:
            continue
        if isinstance(row, dict):
            rows.append(row)
    return rows


def reduce_conversations(rows):
    """Latest effective lifecycle per conversation identity (append order).

    Tracks import evidence separately from the latest status so a later DELETE_FAILED still
    remembers that IMPORTED happened, and an earlier REVIEW_READY cannot revive a DELETED chat.
    """
    by_id = {}
    for row in rows:
        url = row.get("conversationUrl") or row.get("chat") or ""
        cid = row.get("conversationId") or conversation_id(url)
        if not cid:
            continue
        status = str(row.get("status") or "").upper()
        at = parse_ledger_utc(row.get("atUtc")) or datetime.min.replace(tzinfo=timezone.utc)
        cur = by_id.get(cid)
        if cur is None:
            cur = {
                "conversationId": cid,
                "conversationUrl": normalize_conversation_url(url) if url else "",
                "project": row.get("project") or "",
                "mode": row.get("mode") or "",
                "status": status,
                "imported": False,
                "contentHash": row.get("contentHash") or "",
                "planHash": row.get("planHash") or "",
                "latestAtUtc": row.get("atUtc") or "",
                "eligibleAtUtc": row.get("atUtc") or "",
                "_latest": at,
                "_eligible": at,
            }
            by_id[cid] = cur
        if url:
            cur["conversationUrl"] = normalize_conversation_url(url)
        if row.get("project"):
            cur["project"] = row["project"]
        # A code review done in a plan's own chat must not turn it into a disposable diff chat (2026-12-31).
        if row.get("mode") and str(cur["mode"]).lower() != "plan":
            cur["mode"] = row["mode"]
        if row.get("contentHash"):
            cur["contentHash"] = row["contentHash"]
        if row.get("planHash"):
            cur["planHash"] = row["planHash"]
        if at >= cur["_latest"]:
            cur["status"] = status or cur["status"]
            cur["latestAtUtc"] = row.get("atUtc") or cur["latestAtUtc"]
            cur["_latest"] = at
        if status == "IMPORTED" or row.get("imported") is True:
            cur["imported"] = True
            if at >= cur["_eligible"]:
                cur["eligibleAtUtc"] = row.get("atUtc") or cur["eligibleAtUtc"]
                cur["_eligible"] = at
            if row.get("contentHash"):
                cur["contentHash"] = row["contentHash"]
            if row.get("planHash"):
                cur["planHash"] = row["planHash"]
        if status in ("DELETE_FAILED", "DELETED") and at >= cur["_eligible"]:
            cur["eligibleAtUtc"] = row.get("atUtc") or cur["eligibleAtUtc"]
            cur["_eligible"] = at
    for cur in by_id.values():
        cur.pop("_latest", None)
        cur.pop("_eligible", None)
    return by_id


def cleanup_candidates(rows, project=None, older_than_hours=1.0, now=None):
    """Conversations eligible for cleanup after conversation-level reduce.

    Requires import evidence (IMPORTED). Latest DELETED is skipped. DELETE_FAILED retries.
    REVIEW_READY alone never qualifies. Plan-mode chats are retained (not cleanup candidates).
    Age uses the latest relevant lifecycle event (import or last delete attempt).
    older_than_hours=0 bypasses age only.
    """
    now = now or datetime.now(timezone.utc)
    out = []
    for cur in reduce_conversations(rows).values():
        if project and str(cur.get("project") or "") != str(project):
            continue
        if not cur.get("imported"):
            continue
        # Plan chats stay in Copilot for cumulative build context (2026-12-15).
        if str(cur.get("mode") or "").lower() == "plan":
            continue
        status = str(cur.get("status") or "").upper()
        if status == "DELETED":
            continue
        if older_than_hours and older_than_hours > 0:
            eligible_at = parse_ledger_utc(cur.get("eligibleAtUtc")) or parse_ledger_utc(cur.get("latestAtUtc"))
            if eligible_at is None:
                continue
            age_h = (now - eligible_at).total_seconds() / 3600.0
            if age_h < float(older_than_hours):
                continue
        out.append(cur)
    return out


def delete_eligibility(imported, conversation_url, expect_hash, actual_hash, hold=False,
                       status="", unresolved_round2=False):
    """True when a chat may be deleted after verified import evidence."""
    if hold or unresolved_round2:
        return False
    if not imported:
        return False
    if not conversation_id(conversation_url):
        return False
    status_u = (status or "").upper()
    if status_u in ("ROUND2_NEEDS_ATTENTION", "COPILOT_REFUSED", "REPLY_INCOMPLETE",
                    "REPLY_TIMEOUT", "SEND_BLOCKED", "AUTH_NEEDED", "NO_VERIFIED_CHAT"):
        return False
    expect_hash = (expect_hash or "").strip().lower()
    actual_hash = (actual_hash or "").strip().lower()
    if not expect_hash or not actual_hash or expect_hash != actual_hash:
        return False
    return True


def plan_prompt(project, plan_hash, canary):
    form = _review_form(f"{project} Plan Review", "plan", project, "planHash", plan_hash, True,
                        (("Questions", "<decisions I should make first>"),), PLAN_END)
    return (
        f"Hi! Could you review the attached {project} plan (reference {plan_hash[:12]})? I'd like your view on "
        "whether it is sound, what is missing or risky, and what should be decided first.\n\n"
        "Please reply here in the chat, filling in this form in a markdown code block.\n\n" + form
    )


# ---------------------------------------------------------------------------
# Browser steps. Selectors were proven against copilot.cloud.microsoft (2026-12-07/08).
# ---------------------------------------------------------------------------

def conversation_hrefs(page):
    return page.evaluate("""() => [...document.querySelectorAll('a[href*="/conversation/"]')]
        .map(e => (e.getAttribute('href') || ''))""")


def wait_for_sidebar(page, project, wait_s):
    """True once the project name shows in the Copilot sidebar. The window stays usable for sign-in meanwhile."""
    deadline = time.time() + wait_s
    signed_in_since = None
    while time.time() < deadline:
        try:
            page.get_by_text(re.compile(rf"^{re.escape(project)}$")).first.wait_for(state="visible", timeout=10000)
            return True
        except Exception:
            if "copilot.cloud.microsoft" in page.url and page.get_by_text(re.compile(r"^Projects$", re.I)).count():
                # Signed in. The project list can take ~20s to settle, so give it 40s before calling it missing.
                signed_in_since = signed_in_since or time.time()
                if time.time() - signed_in_since >= 40:
                    return False
    return False


def open_project(page, project, wait_s=60):
    """Reload Copilot home and open the project page. Returns True when the project page is showing."""
    page.goto(HOME_URL, wait_until="domcontentloaded", timeout=90000)
    if not wait_for_sidebar(page, project, wait_s):
        return False
    page.wait_for_timeout(2000)
    page.get_by_text(re.compile(rf"^{re.escape(project)}$")).first.click()
    page.wait_for_timeout(1500)
    view = page.get_by_text("View project", exact=True)
    if view.count() == 0:
        return False
    view.first.click()
    page.wait_for_url(re.compile(r"/projects#/projects/"), timeout=30000)
    page.wait_for_timeout(4000)
    return True


def find_verified_chat(page, context, needle, max_candidates=5, exclude=frozenset()):
    """URL of the newest project chat (not in exclude) whose body carries needle, or ''."""
    seen = set(exclude)
    checked = 0
    for href in conversation_hrefs(page):
        if not href or href in seen:
            continue
        seen.add(href)
        if checked >= max_candidates:
            break
        checked += 1
        url = href if href.startswith("http") else COPILOT_ORIGIN + href
        scratch = context.new_page()
        try:
            scratch.goto(url, wait_until="domcontentloaded", timeout=60000)
            scratch.wait_for_timeout(4000)
            body = scratch.locator("body").inner_text() or ""
            log(f"VERIFY {url} match={needle in body}")
            if needle in body:
                return url
        finally:
            scratch.close()
    return ""


def message_box(page):
    named = page.get_by_role("textbox", name=re.compile(r"Ask about this project|Start a task|Message Copilot|Chat input", re.I))
    return named.last if named.count() else page.get_by_role("textbox").last


def select_chat_mode(page):
    """Switch the project composer from Cowork to Chat when the toggle is shown (2026-12-09 UI).

    Accounts without Cowork access get a disabled Send button in Cowork mode. Returns True when a
    Chat toggle was clicked, False when no toggle is present (older UI or a chat page).
    """
    toggle = page.get_by_role("radio", name=re.compile(r"^Chat$"))
    if not toggle.count():
        toggle = page.get_by_role("tab", name=re.compile(r"^Chat$"))
    if not toggle.count():
        toggle = page.get_by_role("button", name=re.compile(r"^Chat$"))
    if not toggle.count():
        return False
    toggle.first.click()
    page.wait_for_timeout(1000)
    return True


def click_send(page, timeout_ms=30000):
    """Click the visible, enabled Send button. The page keeps a hidden disabled Send button too.

    Live 2026-12-15: after attachments, aria-label=Send can report enabled while Playwright
    visibility on that node fails; fall back to role name / force-click the last candidate.
    """
    page.wait_for_function(
        """() => {
          const nodes = [
            ...document.querySelectorAll('button[aria-label="Send"]'),
            ...document.querySelectorAll('button[aria-label*="Send" i]'),
          ];
          return nodes.some(b => b.getAttribute('aria-disabled') !== 'true'
            && (b.offsetParent !== null || b.getClientRects().length > 0));
        }""",
        timeout=timeout_ms,
    )
    buttons = page.locator('button[aria-label="Send"]:not([aria-disabled="true"])')
    for i in reversed(range(buttons.count())):
        try:
            if buttons.nth(i).is_visible():
                buttons.nth(i).click(timeout=5000)
                return
        except Exception:
            continue
    # Role-based fallback (circular send control on home/conversation composers).
    role = page.get_by_role("button", name=re.compile(r"^Send$", re.I))
    if role.count():
        try:
            role.last.click(timeout=5000, force=True)
            return
        except Exception:
            pass
    # Last resort: JS click the first enabled Send-like control.
    clicked = page.evaluate(
        """() => {
          const nodes = [...document.querySelectorAll('button[aria-label="Send"], button[aria-label*="Send" i]')]
            .filter(b => b.getAttribute('aria-disabled') !== 'true');
          if (!nodes.length) return false;
          nodes[nodes.length - 1].click();
          return true;
        }"""
    )
    if clicked:
        return
    raise RuntimeError("No visible enabled Send button")


REFUSAL_RE = re.compile(r"can.t respond to this|try a different topic|can.t help with that|unable to respond", re.I)


def chat_refused(page):
    """True when Copilot's last reply is a content-filter refusal; such a chat no longer accepts input."""
    articles = page.locator("[role=article]")
    try:
        if not articles.count():
            return False
        return bool(REFUSAL_RE.search(articles.last.inner_text() or ""))
    except Exception:
        return False


def accepted_suffixes(accept):
    """File suffixes in an <input accept> list (MIME types ignored)."""
    return {tok.strip().lower() for tok in (accept or "").split(",") if tok.strip().startswith(".")}


def upload_ready(files, accept):
    """Files the upload control will take: a file whose suffix the page does not accept is sent as a .txt copy.

    Copilot's picker accepts .txt/.md/.py/.cs/... but not .ps1/.psd1, and drops other files without an error
    (2026-12-10: five round 2 .ps1 files never attached). Copies go to a txt/ folder beside the original.
    """
    ok = accepted_suffixes(accept)
    if not ok:
        return [Path(f) for f in files]
    out = []
    for f in files:
        f = Path(f)
        if f.suffix.lower() in ok:
            out.append(f)
            continue
        folder = f.parent / "txt"
        folder.mkdir(parents=True, exist_ok=True)
        copy = folder / (f.name + ".txt")
        shutil.copyfile(f, copy)
        out.append(copy)
    return out


def attached_names(remove_labels):
    """File names from the composer's "Remove <name>" chip buttons (2026-12-10 UI)."""
    return [l[len("Remove "):].strip() for l in remove_labels if (l or "").startswith("Remove ")]


def composer_attached_names(page):
    """Names of the files waiting in the composer's "Attached files, N items" group (not past messages)."""
    labels = page.evaluate("""() => {
      const groups = [...document.querySelectorAll('[role=group][aria-label^="Attached files"]')];
      return groups.flatMap(g => [...g.querySelectorAll('button[aria-label^="Remove "]')]
        .map(b => b.getAttribute('aria-label')));
    }""")
    return attached_names(labels)


SEND_PROBLEM = {"text": ""}  # Why the last send() returned False, for the caller's state.


def open_file_chooser(page, attempts=3):
    """Open the composer's file picker. Copilot can drop the menu click while it is still drawing its last reply
    (seen 2026-12-30 and 2026-12-31), so reopen the menu and click again. Nothing is attached until this returns.
    """
    from playwright.sync_api import TimeoutError  # The exact type the picker wait raises.

    for attempt in range(1, attempts + 1):
        try:
            page.get_by_role("button", name=re.compile(r"Add attachments|Attach|Add content", re.I)).last.click()
            upload = page.get_by_role("menuitem", name=re.compile(r"^Upload images and files$", re.I))
            upload.wait_for(state="visible", timeout=8000)
            with page.expect_file_chooser(timeout=15000) as chooser:
                upload.click()
            return chooser.value
        except TimeoutError:
            if attempt == attempts:
                raise
            log(f"PICKER_RETRY {attempt} the file picker did not open")
            page.keyboard.press("Escape")  # Close a menu left open, so the next click opens it.
            page.wait_for_timeout(2000)


def send(page, text, files):
    """Attach files (if any), type the prompt, wait for Send to enable, send, and wait for the reply article.

    Returns False without sending when the composer does not show every file attached.
    """
    SEND_PROBLEM["text"] = ""
    if chat_refused(page):
        SEND_PROBLEM["text"] = "the chat already ended with a refusal"
        log("REFUSED chat already ended by a refusal; not sending")
        return False
    if files:
        if not files_readable(page):  # Also covers --one-shot runs, which skip the session check.
            SEND_PROBLEM["text"] = ("the browser failed the file-read check, so uploads would likely hang; "
                                    "nothing was sent (restart the session, then rerun)")
            log("FILE_READ_PROBE " + SEND_PROBLEM["text"])
            return False
        picker = page.locator("#upload-file-button")
        files = upload_ready(files, picker.first.get_attribute("accept") if picker.count() else "")
        open_file_chooser(page).set_files([str(f) for f in files])
        want = {Path(f).name for f in files}
        missing = sorted(want)
        for _ in range(20):  # Up to ~30s for the chips to appear.
            page.wait_for_timeout(1500)
            missing = sorted(want - set(composer_attached_names(page)))
            if not missing:
                break
        if missing:
            SEND_PROBLEM["text"] = ("the composer is missing " + ", ".join(missing)
                                    + "; nothing was sent (any chips that did attach are still in the composer)")
            log("ATTACH_MISMATCH " + SEND_PROBLEM["text"])
            return False
        log("ATTACHED " + ", ".join(Path(f).name for f in files))
    before = page.locator("[role=article]").count()
    box = message_box(page)
    box.click()
    page.keyboard.press("ControlOrMeta+A")  # Replace a draft Copilot kept from a send that failed.
    page.keyboard.insert_text(text)
    page.wait_for_timeout(1000)
    try:
        click_send(page, timeout_ms=90000)  # A large attachment can keep Send disabled while it uploads.
    except Exception as exc:
        SEND_PROBLEM["text"] = "the Send button stayed disabled"
        log(f"SEND_DISABLED {type(exc).__name__}")
        return False
    for _ in range(60):
        page.wait_for_timeout(3000)
        if page.locator("[role=article]").count() >= before + 2:
            return True
    return False


def last_reply_text(page, heading=""):
    """Raw text of the review in the last reply, falling back to the reply's rendered text.

    Older UI: the code block is a <pre>. 2026-12-09 UI: a code block renders as a "Markdown" card whose
    preview is an iframe that flattens line breaks (and is not part of the article's text). The card's
    Code toggle swaps in a plain-text view with the raw lines, minus the # markers that extract_review
    restores. Clicking Code only changes the view; nothing is sent.
    """
    article = page.locator("[role=article]").last
    try:
        blocks = article.locator("pre")
        if blocks.count():
            raw = blocks.last.inner_text() or ""
            if raw.strip():
                return raw
        code_toggle = article.get_by_role("button", name="Code", exact=True)
        if article.locator("iframe").count() and code_toggle.count():
            code_toggle.first.click()
            page.wait_for_timeout(1500)
        if heading:
            raw = article.evaluate(
                """(a, h) => {
                  const els = [...a.querySelectorAll('*')].filter(e => {
                    const t = e.innerText || ''; return t.includes(h) && /verdict\\s*:/i.test(t);
                  });
                  els.sort((x, y) => (x.innerText || '').length - (y.innerText || '').length);
                  return els.length ? els[0].innerText : '';
                }""",
                heading,
            )
            if raw and raw.strip():
                return raw
        return article.inner_text() or ""
    except Exception:
        return ""


def read_reply(page, heading, timeout_s, check, end_prefix):
    """Wait for a finished review: unchanged for three polls (15s) and passing check(review) with no problems.

    Returns (review, last_raw_text, problems). review is '' when no complete review appeared in time; the
    caller then saves last_raw_text only as a partial file, never as the review.
    """
    last, stable, problems = "", 0, ["no reply"]
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        page.wait_for_timeout(5000)
        text = last_reply_text(page, heading)
        if text and text == last and heading in text:
            stable += 1
            if stable >= 3:
                review = trim_at_end(extract_review(text, heading), end_prefix)
                problems = check(review)
                if not problems:
                    return review, clean_reply(text), []
        else:
            stable = 0
        last = text
    if last and heading in last:
        problems = check(trim_at_end(extract_review(last, heading), end_prefix))
    return "", clean_reply(last), problems


def hold_until_closed(context, page):
    """Keep the window for the operator; return when they close it."""
    log("HOLDING close the Copilot window when you are done")
    try:
        while not page.is_closed():
            page.wait_for_timeout(3000)
    except Exception:
        pass
    try:
        context.close()
    except Exception:
        pass


# ---------------------------------------------------------------------------
# Modes
# ---------------------------------------------------------------------------

FAILURE_STATUSES = frozenset({"AUTH_NEEDED", "PROJECT_MISSING", "NO_VERIFIED_CHAT", "CHAT_GONE", "SEND_BLOCKED",
                              "COPILOT_REFUSED", "REPLY_TIMEOUT", "REPLY_INCOMPLETE", "ROUND2_NEEDS_ATTENTION",
                              "DELETE_FAILED"})
CURRENT = {"page": None, "chat": ""}  # The page and plan chat in use, so a crash can still report them.
EVIDENCE_KEEP = 40


def save_evidence(runtime, project, mode, page, tag):
    """Screenshot and page HTML at a failure, so the cause is visible after the window closes. {} if not possible."""
    if page is None:
        return {}
    try:
        if page.is_closed():
            return {}
        folder = Path(runtime) / "evidence"
        folder.mkdir(parents=True, exist_ok=True)
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        stem = f"{project}-{mode}-{stamp}-{tag}".replace(" ", "_")
        png, html = folder / (stem + ".png"), folder / (stem + ".html")
        page.screenshot(path=str(png))
        html.write_text(page.content(), encoding="utf-8")
        old = sorted(folder.glob("*.*"), key=lambda f: f.stat().st_mtime, reverse=True)[EVIDENCE_KEEP:]
        for f in old:
            f.unlink(missing_ok=True)
        log(f"EVIDENCE {png}")
        return {"evidence": {"screenshot": str(png), "html": str(html), "url": page.url}}
    except Exception as exc:
        log(f"EVIDENCE_FAILED {type(exc).__name__}: {str(exc).splitlines()[0][:200] if str(exc) else ''}")
        return {}


class Run:
    def __init__(self, args, mode):
        self.args = args
        self.mode = mode
        self.runtime = Path(args.runtime)
        self.runtime.mkdir(parents=True, exist_ok=True)
        self.state_path = self.runtime / f"{args.project}.{mode}.state.json"
        self.result = {"project": args.project, "mode": mode}
        self.page = None
        self.attached = False
        self.auto_session = False
        self._evidence_taken = set()

    def state(self, status, **extra):
        if status in FAILURE_STATUSES and status not in self._evidence_taken and "evidence" not in extra:
            self._evidence_taken.add(status)
            extra.update(save_evidence(self.runtime, self.args.project, self.mode, self.page, status.lower()))
        self.result = {"project": self.args.project, "mode": self.mode, "status": status, "updatedUtc": utc_now(), **extra}
        self.state_path.write_text(json.dumps(self.result, indent=2), encoding="utf-8")
        log("STATE " + status)

    def ledger(self, **row):
        url = row.get("conversationUrl") or row.get("chat") or ""
        if url and "conversationId" not in row:
            row = {**row, "conversationId": conversation_id(url)}
        with (self.runtime / "copilot-chats.jsonl").open("a", encoding="utf-8") as handle:
            handle.write(json.dumps({"project": self.args.project, "mode": self.mode, "atUtc": utc_now(), **row}) + "\n")


def launch(p, profile):
    return p.chromium.launch_persistent_context(
        str(profile), headless=False, viewport={"width": 1400, "height": 900}, locale="en-US"
    )


# ---------------------------------------------------------------------------
# One-run lock and the attach session
# ---------------------------------------------------------------------------

LOCK_NAME = "driver.lock"
SESSION_NAME = "session.json"
COPILOT_HOSTS = ("copilot.cloud.microsoft", "m365.cloud.microsoft")


class Busy(Exception):
    """Another driver run holds the lock."""


def read_json(path):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except Exception:
        return None


def pid_alive(pid):
    """True when a process with this id is running. Never signals it (os.kill ends a process on Windows)."""
    try:
        pid = int(pid)
    except (TypeError, ValueError):
        return False
    if pid <= 0:
        return False
    if sys.platform == "win32":
        import ctypes
        from ctypes import wintypes
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.OpenProcess.restype = wintypes.HANDLE
        kernel32.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
        handle = kernel32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
        if not handle:
            return False
        try:
            code = wintypes.DWORD()
            if not kernel32.GetExitCodeProcess(handle, ctypes.byref(code)):
                return False
            return code.value == 259  # STILL_ACTIVE
        finally:
            kernel32.CloseHandle(handle)
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def acquire_lock(runtime, project, mode):
    """Take <runtime>/driver.lock for this process, or raise Busy naming the live holder. Clears a stale lock."""
    runtime = Path(runtime)
    runtime.mkdir(parents=True, exist_ok=True)
    path = runtime / LOCK_NAME
    body = json.dumps({"pid": os.getpid(), "project": project, "mode": mode, "startedUtc": utc_now()})
    for _ in range(2):
        try:
            fd = os.open(str(path), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        except FileExistsError:
            holder = read_json(path) or {}
            if pid_alive(holder.get("pid")):
                raise Busy(f"{holder.get('project')} {holder.get('mode')} run since {holder.get('startedUtc')} "
                           f"(pid {holder.get('pid')})")
            path.unlink(missing_ok=True)
            continue
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(body)
        return path
    raise Busy("the driver lock could not be taken")


def release_lock(path):
    if path and (read_json(path) or {}).get("pid") == os.getpid():
        Path(path).unlink(missing_ok=True)


def cdp_json(port, what="version", timeout=3):
    """GET http://127.0.0.1:<port>/json/<what>, or None when the browser does not answer."""
    import urllib.request
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{int(port)}/json/{what}", timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None


def session_info(runtime):
    """The attach session record plus 'healthy', or None. Removes the record once its browser has exited."""
    path = Path(runtime) / SESSION_NAME
    info = read_json(path)
    if not info:
        return None
    if not pid_alive(info.get("pid")):
        path.unlink(missing_ok=True)
        return None
    info["healthy"] = cdp_json(info.get("port")) is not None
    return info


def profile_in_use(profile):
    """True when a Chromium already has this profile open (Windows holds <profile>/lockfile exclusively)."""
    profile = Path(profile)
    if sys.platform == "win32":
        lock = profile / "lockfile"
        if not lock.exists():
            return False
        try:
            with open(lock, "a"):
                return False
        except PermissionError:
            return True
        except OSError:
            return False
    return (profile / "SingletonLock").is_symlink() or (profile / "SingletonLock").exists()


def is_copilot_url(url):
    m = re.match(r"^https://([^/?#]+)(/|$)", url or "")
    return bool(m) and m.group(1).lower() in COPILOT_HOSTS


def pick_page(context):
    """The Copilot tab to work in: the newest open Copilot page, else the first page, else a new one."""
    pages = [pg for pg in context.pages if not pg.is_closed()]
    copilot = [pg for pg in pages if is_copilot_url(pg.url)]
    if copilot:
        return copilot[-1]
    return pages[0] if pages else context.new_page()


def attach(p, info):
    browser = p.chromium.connect_over_cdp(f"http://127.0.0.1:{int(info['port'])}")
    context = browser.contexts[0] if browser.contexts else browser.new_context()
    return context, pick_page(context)


def files_readable(page):
    """False when the browser can no longer read file contents. Uploads then hang and Send stays disabled.

    Seen 2026-12-31: a session browser listed a file's name and size, but every read hung until it was restarted.
    This probe distinguished that session (False) from the restarted one (True). It is a sanity check, not proof
    that a particular upload will succeed.
    """
    return bool(page.evaluate("""() => Promise.race([
      new Blob(['x']).arrayBuffer().then(() => true, () => false),
      new Promise(r => setTimeout(() => r(false), 5000)),
    ])"""))


def open_browser(run, p):
    """(context, page) in the attach session: the running one, else one this run starts.

    Reviews run in a session so that a failure leaves the window on the chat for snapshot / step work
    instead of closing it (2026-12-10). --one-shot keeps the old launch-and-close behaviour.
    """
    info = session_info(run.runtime)
    if not getattr(run.args, "one_shot", False) and not info:
        info, status, note = start_session(p, run.runtime, run.args.profile)
        if info is None:
            raise RuntimeError(f"{status}: {note}")
        run.auto_session = True
    if info and info["healthy"]:
        context, page = attach(p, info)
        run.attached = True
        if not files_readable(page):
            raise RuntimeError("The session browser failed the file-read check, so uploads would likely hang. "
                               "Nothing was sent. Run session stop, then rerun.")
        log(f"ATTACHED session on port {info['port']}; the window stays open if anything needs attention")
    elif info:
        raise RuntimeError("An attach session is running but not answering on its debugging port. "
                           "Close its window or run session stop, then rerun.")
    else:
        if profile_in_use(run.args.profile):
            raise RuntimeError("The Copilot profile is open in another browser window (a held review or login). "
                               "Close it, or start an attach session, then rerun.")
        context = launch(p, run.args.profile)
        page = context.pages[0] if context.pages else context.new_page()
    run.page = page
    CURRENT["page"] = page
    return context, page


def wait_for_home_composer(page, wait_s):
    """True once Copilot home shows a usable composer (or New chat)."""
    deadline = time.time() + wait_s
    while time.time() < deadline:
        try:
            if "login" in page.url or "microsoftonline" in page.url:
                page.wait_for_timeout(2000)
                continue
            if page.get_by_role("button", name=re.compile(r"^New chat$", re.I)).count():
                return True
            named = page.get_by_role("textbox", name=re.compile(
                r"Message Copilot|Chat input|Ask Copilot|Send a message", re.I))
            if named.count():
                return True
            if page.get_by_role("textbox").count():
                return True
        except Exception:
            pass
        page.wait_for_timeout(2000)
    return False


def start_new_home_chat(page):
    """Click New chat when present so the composer is a fresh conversation."""
    new_btn = page.get_by_role("button", name=re.compile(r"^New chat$", re.I))
    if new_btn.count():
        new_btn.first.click()
        page.wait_for_timeout(1500)
        return True
    return False


def verify_opener_chat(page, context, needle, existing=frozenset()):
    """Return conversation URL only when the needle is in the body (URL alone is not enough)."""
    for _ in range(8):
        page.wait_for_timeout(8000)
        body = ""
        try:
            body = page.locator("body").inner_text() or ""
        except Exception:
            body = ""
        if "/conversation/" in (page.url or "") and needle in body:
            log(f"VERIFY {page.url} match=True (current tab)")
            return page.url
        url = find_verified_chat(page, context, needle, max_candidates=5, exclude=existing)
        if url:
            return url
    return ""


def open_project_new_chat(run, page, context, copilot_project, content_hash):
    """Legacy path: open a Copilot project, prefer Chat mode, send opener, verify needle."""
    args = run.args
    if not open_project(page, copilot_project, wait_s=args.auth_wait):
        if "login" in page.url or "microsoftonline" in page.url or not page.get_by_text(re.compile(r"^Projects$", re.I)).count():
            page.screenshot(path=str(run.runtime / f"{args.project}-auth.png"))
            run.state("AUTH_NEEDED", url=page.url,
                      note="Copilot did not finish sign-in in the wait window. Run inspect copilot login, then rerun.")
            return None
        run.state("PROJECT_MISSING", copilotProject=copilot_project,
                  note=f"Create a Copilot project named {copilot_project}; waiting up to {args.project_wait}s.")
        deadline = time.time() + args.project_wait
        while time.time() < deadline:
            page.wait_for_timeout(15000)
            if open_project(page, copilot_project, wait_s=30):
                break
        else:
            run.state("PROJECT_MISSING", copilotProject=copilot_project,
                      note=f"No Copilot project named {copilot_project}. Create it, then rerun.")
            return None
    existing = frozenset(conversation_hrefs(page))
    token = secrets.token_hex(3)
    opener, needle = opener_text(args.project, run.mode, content_hash, token)
    if select_chat_mode(page):
        log("CHAT_MODE selected")
    box = message_box(page)
    box.click()
    page.keyboard.insert_text(opener)
    page.wait_for_timeout(1000)
    click_send(page)
    log("OPENER_SENT via=project")
    url = verify_opener_chat(page, context, needle, existing=existing)
    if url:
        return url
    # Re-open project sidebar between probes when the UI stayed on /chat.
    for _ in range(3):
        open_project(page, copilot_project, wait_s=30)
        url = verify_opener_chat(page, context, needle, existing=existing)
        if url:
            return url
    run.state("NO_VERIFIED_CHAT", contentHash=content_hash,
              note="The opener was sent but no new project chat carrying the hash was found; nothing attached.")
    return ""


def open_home_new_chat(run, page, context, content_hash):
    """Default path: normal Copilot home chat (not a project). Needle verification is authoritative."""
    args = run.args
    page.goto(HOME_URL, wait_until="domcontentloaded", timeout=90000)
    if not wait_for_home_composer(page, args.auth_wait):
        page.screenshot(path=str(run.runtime / f"{args.project}-auth.png"))
        run.state("AUTH_NEEDED", url=page.url,
                  note="Copilot home did not show a composer in the wait window. Run inspect copilot login, then rerun.")
        return None
    existing = frozenset(conversation_hrefs(page))
    start_new_home_chat(page)
    # Home UI also shows Chat|Cowork (live 2026-12-15); Cowork leaves Send disabled for review accounts.
    if select_chat_mode(page):
        log("CHAT_MODE selected via=home")
    token = secrets.token_hex(3)
    opener, needle = opener_text(args.project, run.mode, content_hash, token)
    box = message_box(page)
    box.click()
    # Clear any leftover draft from a prior failed send before typing the opener.
    page.keyboard.press("Control+A")
    page.keyboard.press("Backspace")
    page.wait_for_timeout(200)
    page.keyboard.insert_text(opener)
    page.wait_for_timeout(1000)
    click_send(page)
    log("OPENER_SENT via=home")
    url = verify_opener_chat(page, context, needle, existing=existing)
    if url:
        return url
    # Home sidebar may list the new chat after a delay; re-check without assuming /conversation/ navigation.
    page.goto(HOME_URL, wait_until="domcontentloaded", timeout=90000)
    page.wait_for_timeout(3000)
    url = verify_opener_chat(page, context, needle, existing=existing)
    if url:
        return url
    run.state("NO_VERIFIED_CHAT", contentHash=content_hash,
              note="The opener was sent but no new chat carrying the hash needle was found; nothing attached.")
    return ""


def open_new_chat(run, page, context, copilot_project, content_hash):
    """Open a review chat. Default is a normal home chat; --use-project keeps the Copilot-project path."""
    if getattr(run.args, "use_project", False):
        return open_project_new_chat(run, page, context, copilot_project, content_hash)
    return open_home_new_chat(run, page, context, content_hash)


def incomplete(run, context, page, chat_url, problems, timeout_s, raw="", **extra):
    """Record a reply that never became a complete review. Saves no review file, so nothing can be imported."""
    if raw:
        (run.runtime / f"{run.args.project}-{run.mode}-partial.md").write_text(raw, encoding="utf-8")
    status = "REPLY_TIMEOUT" if problems == ["no reply"] or problems == ["heading missing"] else "REPLY_INCOMPLETE"
    run.state(status, chat=chat_url, problems=problems,
              note=f"No complete review within {timeout_s}s; partial text (if any) is in the -partial.md file, not imported.",
              **extra)
    run.ledger(conversationUrl=chat_url, status=status, **extra)
    finish(run, context, page)
    return 4


def open_review_chat(run, page, context, copilot_project, content_hash, attempts=1):
    """open_new_chat plus navigation. Stops on a refusal: rapid fresh chats after a refusal look like abuse (2026-12-09)."""
    for attempt in range(1, attempts + 1):
        chat_url = open_new_chat(run, page, context, copilot_project, content_hash)
        if not chat_url:
            return chat_url
        log("CHAT " + chat_url)
        page.goto(chat_url, wait_until="domcontentloaded", timeout=60000)
        page.wait_for_timeout(4000)
        if not chat_refused(page):
            return chat_url
        log(f"REFUSED opener in {chat_url} (attempt {attempt}/{attempts}); opening a fresh chat")
    run.state("COPILOT_REFUSED", contentHash=content_hash,
              note=f"Copilot refused the opener in {attempts} fresh chats. Upload the pack by hand, or retry later.")
    return ""


def open_sticky_plan_chat(run, page, conversation_url):
    """Reuse an existing plan conversation. Skips opener / New chat. Returns URL, '' (gone), or None (auth)."""
    args = run.args
    url = normalize_conversation_url((conversation_url or "").strip())
    if not conversation_id(url):
        run.state("CHAT_GONE", note="Sticky conversation URL is not a Copilot /conversation/ URL.")
        return ""
    try:
        page.goto(url, wait_until="domcontentloaded", timeout=90000)
    except Exception as exc:
        run.state("CHAT_GONE", chat=url, note=f"Could not open sticky plan chat: {exc}")
        return ""
    page.wait_for_timeout(2000)
    current = page.url or ""
    if "login" in current or "microsoftonline" in current:
        page.screenshot(path=str(run.runtime / f"{args.project}-auth.png"))
        run.state("AUTH_NEEDED", url=current,
                  note="Sticky plan chat needs sign-in. Run inspect copilot login, then rerun.")
        return None
    if not wait_for_home_composer(page, args.auth_wait):
        page.screenshot(path=str(run.runtime / f"{args.project}-sticky.png"))
        if "/conversation/" not in (page.url or ""):
            run.state("CHAT_GONE", chat=url,
                      note="Sticky plan chat URL did not open a conversation with a composer.")
            return ""
        run.state("NO_VERIFIED_CHAT", chat=url,
                  note="Sticky plan chat opened but no usable composer appeared.")
        return ""
    if "/conversation/" not in (page.url or ""):
        run.state("CHAT_GONE", chat=url,
                  note="Sticky plan chat navigated away from /conversation/.")
        return ""
    if chat_refused(page):
        run.state("COPILOT_REFUSED", chat=page.url,
                  note="Sticky plan chat is refused; clear sticky with -NewChat or retry later.")
        return ""
    if select_chat_mode(page):
        log("CHAT_MODE selected via=sticky")
    live = page.url or url
    log("CHAT_REUSE " + live)
    return live


def finish(run, context, page, success=False, p=None):
    """End a run. A session this run started closes only after a clean success; anything else stays open."""
    if run.attached and success and run.auto_session and not run.args.hold and p is not None:
        log("SESSION_CLOSING clean finish; closing the session window this run opened")
        if not stop_session(p, run.runtime):
            log("SESSION_STOP_PENDING the session window did not close; close it by hand")
    elif run.attached:
        log("LEFT_OPEN the session window stays on this page; use snapshot / step, or session stop when done")
    elif run.args.hold and not page.is_closed():
        hold_until_closed(context, page)
    else:
        context.close()


def mode_diff(args, p):
    run = Run(args, "diff")
    pack_files = [Path(f) for f in args.pack_file]
    missing = [str(f) for f in pack_files if not f.exists()]
    if missing:
        run.state("PACK_INCOMPLETE", missing=missing)
        return 2
    allowed = []
    if args.allowed_json and Path(args.allowed_json).exists():
        allowed = json.loads(Path(args.allowed_json).read_text(encoding="utf-8-sig"))
    heading = f"{args.project} External Review"
    single, canary = build_single_file(args.project, pack_files, args.hash, run.runtime / "packs", "diff")
    copilot_project = args.copilot_project or args.project

    context, page = open_browser(run, p)
    chat_url = open_review_chat(run, page, context, copilot_project, args.hash)
    if not chat_url:
        finish(run, context, page)
        return 3 if chat_url is None else 5

    if not send(page, diff_prompt(args.project, args.hash, canary, 1), [single]):
        status = "COPILOT_REFUSED" if chat_refused(page) else "SEND_BLOCKED"
        run.state(status, chat=chat_url, note="Round 1 did not land; review the chat window. "
                                              + (SEND_PROBLEM["text"] or ""))
        finish(run, context, page)
        return 6
    sections = ("Verified", "Findings")
    review1, raw1, problems = read_reply(page, heading, args.timeout, lambda r: review_problems(
        r, "contentHash", args.hash, sections, "NEEDS_SOURCE:", canary), "NEEDS_SOURCE:")
    (run.runtime / f"{args.project}-diff-round1.md").write_text(raw1, encoding="utf-8")
    if not review1:
        return incomplete(run, context, page, chat_url, problems, args.timeout, raw=raw1, rounds=1,
                          contentHash=args.hash)
    final, rounds, sources, round2_problems = review1, 1, [], []
    needs = parse_needs(review1, allowed, args.max_files)
    log("NEEDS " + json.dumps(needs))
    if needs and args.repo_root:
        raw_dir = run.runtime / "raw" / args.project
        if raw_dir.exists():
            shutil.rmtree(raw_dir)
        raw_dir.mkdir(parents=True)
        staged = []
        for rel in needs:
            src = Path(args.repo_root) / rel
            if src.is_file():
                target = raw_dir / Path(rel).name
                if target.exists():
                    target = raw_dir / rel.replace("/", "__")
                shutil.copyfile(src, target)
                staged.append(target)
                sources.append(rel)
        if staged:
            # Round 2 problems stop the run with the window on the chat; no silent fallback to round 1.
            round1_file = run.runtime / f"{args.project}-diff-round1-review.md"
            round1_file.write_text(review1, encoding="utf-8")
            if not send(page, diff_prompt(args.project, args.hash, canary, 2, sources), staged):
                round2_problems = ["round 2 message did not land: " + (SEND_PROBLEM["text"] or "no reply appeared")]
                raw2 = ""
            else:
                review2, raw2, round2_problems = read_reply(page, heading, args.timeout, lambda r: review_problems(
                    r, "contentHash", args.hash, sections, "NEEDS_SOURCE:"), "NEEDS_SOURCE:")
                (run.runtime / f"{args.project}-diff-round2.md").write_text(raw2, encoding="utf-8")
                if review2:
                    round2_problems = round2_source_problems(review2, sources)
                    if not round2_problems:
                        final, rounds = review2, 2
            if round2_problems:
                return round2_attention(run, context, page, chat_url, round2_problems, sources, round1_file,
                                        verdict1=field(review1, "verdict").lower())

    review = final
    out = run.runtime / f"{args.project}-diff-review.md"
    out.write_text(review, encoding="utf-8")
    verdict = field(review, "verdict").lower()
    echoed = args.hash in review
    run.state("REVIEW_READY", chat=chat_url, contentHash=args.hash, contentHashEchoed=echoed, verdict=verdict,
              rounds=rounds, sourceFiles=sources, reviewFile=str(out), round2Problems=round2_problems)
    run.ledger(conversationUrl=chat_url, contentHash=args.hash, verdict=verdict, rounds=rounds, reviewFile=str(out))
    finish(run, context, page, success=True, p=p)
    return 0


def round2_attention(run, context, page, chat_url, problems, sources, round1_file, verdict1):
    """Stop after a round 2 that did not work: keep the chat open, save nothing as the final review."""
    args = run.args
    run.state("ROUND2_NEEDS_ATTENTION", chat=chat_url, contentHash=args.hash, round2Problems=problems,
              sourceFiles=sources, round1ReviewFile=str(round1_file), round1Verdict=verdict1,
              note=("Round 2 did not produce a usable review; the chat is open in the session window. Look with "
                    "inspect copilot snapshot, resend with step send / step read-reply -Round2, or import round 1 "
                    f"on purpose with inspect review import -Path {round1_file}."))
    run.ledger(conversationUrl=chat_url, contentHash=args.hash, status="ROUND2_NEEDS_ATTENTION", problems=problems)
    finish(run, context, page)
    return 10


def mode_plan(args, p):
    run = Run(args, "plan")
    plan_file = Path(args.pack_file[0])
    if not plan_file.exists():
        run.state("PACK_INCOMPLETE", missing=[str(plan_file)])
        return 2
    heading = f"{args.project} Plan Review"
    single, canary = build_single_file(args.project, [plan_file], args.hash, run.runtime / "packs", "plan")
    copilot_project = args.copilot_project or args.project
    reuse_url = (args.conversation_url or "").strip()

    context, page = open_browser(run, p)
    if reuse_url:
        chat_url = open_sticky_plan_chat(run, page, reuse_url)
    else:
        chat_url = open_review_chat(run, page, context, copilot_project, args.hash)
    if not chat_url:
        finish(run, context, page)
        return 3 if chat_url is None else 5
    CURRENT["chat"] = chat_url
    run.state("CHAT_OPENED", chat=chat_url)  # Metra saves this chat for the plan even if the rest fails.
    if not send(page, plan_prompt(args.project, args.hash, canary), [single]):
        status = "COPILOT_REFUSED" if chat_refused(page) else "SEND_BLOCKED"
        run.state(status, chat=chat_url, note="The plan prompt did not land; review the chat window.")
        finish(run, context, page)
        return 6
    review, raw, problems = read_reply(page, heading, args.timeout, lambda r: review_problems(
        r, "planHash", args.hash, ("Verified", "Findings", "Questions"), PLAN_END, canary), PLAN_END)
    if not review:
        return incomplete(run, context, page, chat_url, problems, args.timeout, raw=raw, planHash=args.hash)
    out = run.runtime / f"{args.project}-plan-review.md"
    out.write_text(review, encoding="utf-8")
    verdict = field(review, "verdict").lower()
    # Prefer the live tab URL after send so sticky state tracks the conversation that answered.
    live_chat = page.url if "/conversation/" in (page.url or "") else chat_url
    run.state("REVIEW_READY", chat=live_chat, planHash=args.hash, planHashEchoed=args.hash in review,
              verdict=verdict, reviewFile=str(out), stickyReuse=bool(reuse_url))
    run.ledger(conversationUrl=live_chat, planHash=args.hash, verdict=verdict, reviewFile=str(out))
    finish(run, context, page, success=True, p=p)
    return 0


def mode_login(args, p):
    info = session_info(args.runtime)
    if info and info["healthy"]:
        _, page = attach(p, info)
        page.goto(HOME_URL, wait_until="domcontentloaded", timeout=90000)
        log("WINDOW_OPEN the session window is on Copilot home; sign in there if asked (it stays open)")
        log("STATE LOGIN_DONE")
        return 0
    context = launch(p, args.profile)
    page = context.pages[0] if context.pages else context.new_page()
    page.goto(HOME_URL, wait_until="domcontentloaded", timeout=90000)
    log("WINDOW_OPEN sign in if asked, then close the window")
    hold_until_closed(context, page)
    log("STATE LOGIN_DONE")
    return 0


def mode_session(args, p):
    """session start|stop|status for the attach browser."""
    run = Run(args, "session")
    action = args.action or "status"
    info = session_info(args.runtime)

    if action == "status":
        if not info:
            run.state("NO_SESSION", note="No attach session. Start one with session start.")
            return 0
        tabs = [{"url": t.get("url"), "title": t.get("title")} for t in (cdp_json(info["port"], "list") or [])
                if t.get("type") == "page"]
        run.state("SESSION_LIVE" if info["healthy"] else "SESSION_STUCK", pid=info["pid"], port=info["port"],
                  startedUtc=info.get("startedUtc"), tabs=tabs)
        return 0

    if action == "stop":
        if not info:
            run.state("NO_SESSION", note="No attach session was running.")
            return 0
        if not stop_session(p, args.runtime):
            run.state("SESSION_STOP_PENDING", pid=info["pid"],
                      note="The session browser did not close; close its window by hand.")
            return 7
        run.state("SESSION_STOPPED")
        return 0

    # start
    started, status, note = start_session(p, args.runtime, args.profile)
    if started is None:
        run.state(status, note=note, **({"pid": info["pid"]} if info else {}))
        return 7
    run.state("SESSION_LIVE", pid=started["pid"], port=started["port"], startedUtc=started.get("startedUtc"), note=note)
    return 0


def start_session(p, runtime, profile, url=None, ready_note=None):
    """Open the attach browser, or reuse a healthy one. Returns (info, status, note); info is None on failure.

    Optional url / ready_note let the BoodleBox driver open box.boodle.ai instead of Copilot home
    (2026-12-16: start_session rejected unexpected url= and blocked media live acceptance).
    """
    info = session_info(runtime)
    if info and info["healthy"]:
        return info, "SESSION_LIVE", "Already running; nothing started."
    if info:
        return None, "SESSION_STUCK", "A session browser is running but not answering; close its window, then retry."
    profile = Path(profile)
    if profile_in_use(profile):
        return None, "PROFILE_IN_USE", ("Another browser window has the Copilot profile open (a held review or login "
                                        "window). Close it, then retry.")
    profile.mkdir(parents=True, exist_ok=True)
    port_file = profile / "DevToolsActivePort"
    port_file.unlink(missing_ok=True)
    start_url = url or HOME_URL
    note = ready_note or ("Copilot is open in the session window. Sign in there if asked. "
                          "Stop with session stop.")
    cmd = [p.chromium.executable_path, f"--user-data-dir={profile}", "--remote-debugging-address=127.0.0.1",
           "--remote-debugging-port=0", "--no-first-run", "--no-default-browser-check", "--window-size=1400,900",
           "--lang=en-US", start_url]
    popen = {"stdin": subprocess.DEVNULL, "stdout": subprocess.DEVNULL, "stderr": subprocess.DEVNULL, "close_fds": True}
    if sys.platform == "win32":
        popen["creationflags"] = subprocess.DETACHED_PROCESS | subprocess.CREATE_NEW_PROCESS_GROUP
    else:
        popen["start_new_session"] = True
    proc = subprocess.Popen(cmd, **popen)
    port = 0
    deadline = time.time() + 30
    while time.time() < deadline:
        time.sleep(0.5)
        try:
            port = int(port_file.read_text(encoding="utf-8").splitlines()[0].strip())
        except (OSError, ValueError, IndexError):
            continue
        if cdp_json(port):
            break
    if not port or not cdp_json(port):
        return None, "SESSION_FAILED", "The browser started but its debugging port never answered; close it and retry."
    started = {"pid": proc.pid, "port": port, "profile": str(profile), "startedUtc": utc_now()}
    (Path(runtime) / SESSION_NAME).write_text(json.dumps(started, indent=2), encoding="utf-8")
    started["healthy"] = True
    log(f"SESSION_STARTED port {port}")
    return started, "SESSION_LIVE", note


def stop_session(p, runtime):
    """Close the attach browser through its debugging port. True once it has exited."""
    info = session_info(runtime)
    if not info:
        return True
    if info["healthy"]:
        try:
            browser = p.chromium.connect_over_cdp(f"http://127.0.0.1:{int(info['port'])}")
            browser.new_browser_cdp_session().send("Browser.close")
        except Exception as exc:  # The connection drops as the browser closes.
            log(f"CLOSE_SENT {type(exc).__name__}")
    deadline = time.time() + 20
    while time.time() < deadline and pid_alive(info["pid"]):
        time.sleep(1)
    if pid_alive(info["pid"]):
        return False
    (Path(runtime) / SESSION_NAME).unlink(missing_ok=True)
    return True


def session_page(args, p, run):
    """The session's Copilot tab, or None (state NO_SESSION) when no healthy session is running."""
    info = session_info(args.runtime)
    if not info or not info["healthy"]:
        run.state("NO_SESSION", note="Steps and snapshots need a running attach session (session start).")
        return None
    _, page = attach(p, info)
    run.page = page
    run.attached = True
    CURRENT["page"] = page
    return page


SNAPSHOT_JS = """() => {
  const vis = e => e.offsetParent !== null;
  const label = e => (e.getAttribute('aria-label') || e.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 60);
  const buttons = [...document.querySelectorAll('button,[role=button],[role=radio],[role=tab]')]
    .filter(vis).map(label).filter(Boolean);
  const arts = [...document.querySelectorAll('[role=article]')];
  const last = arts.length ? arts[arts.length - 1] : null;
  const send = [...document.querySelectorAll('button[aria-label="Send"]')]
    .some(b => b.getAttribute('aria-disabled') !== 'true' && vis(b));
  return {title: document.title, buttons: [...new Set(buttons)].slice(0, 60), articles: arts.length,
          lastArticle: last ? (last.innerText || '').slice(0, 4000) : '',
          lastArticleHasCard: last ? !!last.querySelector('iframe') : false, sendEnabled: send};
}"""


def mode_snapshot(args, p):
    """Read-only look at the session tab: URL, screenshot, last reply text, visible buttons. Clicks nothing."""
    run = Run(args, "snapshot")
    page = session_page(args, p, run)
    if page is None:
        return 3
    folder = run.runtime / "snapshots"
    folder.mkdir(parents=True, exist_ok=True)
    png = folder / f"snapshot-{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}.png"
    page.screenshot(path=str(png))
    for old in sorted(folder.glob("*.png"), key=lambda f: f.stat().st_mtime, reverse=True)[20:]:
        old.unlink(missing_ok=True)
    info = page.evaluate(SNAPSHOT_JS)
    tabs = [pg.url for pg in page.context.pages if not pg.is_closed()]
    run.state("SNAPSHOT", url=page.url, tabs=tabs, screenshot=str(png), refused=chat_refused(page), **info)
    log(f"URL {page.url}")
    log(f"SCREENSHOT {png}")
    log(f"ARTICLES {info['articles']} sendEnabled={info['sendEnabled']} card={info['lastArticleHasCard']}")
    return 0


STEP_ACTIONS = ("goto", "open-project", "click-code", "send", "read-reply")


def ensure_sidebar_expanded(page):
    """Expand the Copilot left rail when Recent history is collapsed (live probe 2026-12-15)."""
    expand = page.get_by_role("button", name=re.compile(r"^Expand sidebar$", re.I))
    if not expand.count():
        return False
    try:
        expand.first.click(timeout=5000)
        page.wait_for_timeout(1500)
        return True
    except Exception:
        return False


def recent_link_present(page, cid):
    """True when a Recent/sidebar conversation link for cid is in the DOM."""
    if not cid:
        return False
    try:
        return bool(page.evaluate(
            """(cid) => !! [...document.querySelectorAll('a[href*="conversation"]')]
              .find(a => (a.getAttribute('href') || '').includes(cid))""",
            cid,
        ))
    except Exception:
        return False


def conversation_still_accessible(page, cid):
    """True when the conversation still appears in Recent after sidebar expand.

    Live probe 2026-12-15: after delete, the conversation URL may still open an empty shell, so URL
    alone is not proof the chat remains. Recent-link presence is authoritative.
    """
    if not cid:
        return False
    ensure_sidebar_expanded(page)
    return recent_link_present(page, cid)


def open_recent_row_menu(page, cid):
    """Open the Recent-row More menu for a conversation id. Returns (ok, note)."""
    ensure_sidebar_expanded(page)
    clicked = page.evaluate(
        """(cid) => {
          const a = [...document.querySelectorAll('a[href*="conversation"]')]
            .find(el => (el.getAttribute('href') || '').includes(cid));
          if (!a) return { ok: false, note: 'conversation link not in Recent' };
          a.scrollIntoView({ block: 'center' });
          const row = a.closest('li, [role="listitem"], [role="option"], div') || a.parentElement;
          if (row) {
            row.dispatchEvent(new MouseEvent('pointerenter', { bubbles: true }));
            row.dispatchEvent(new MouseEvent('mouseenter', { bubbles: true }));
            row.dispatchEvent(new MouseEvent('mouseover', { bubbles: true }));
          }
          let more = null;
          let node = row || a;
          for (let depth = 0; depth < 6 && node && !more; depth++) {
            more = [...node.querySelectorAll('button')].find(b =>
              /^more$/i.test((b.getAttribute('aria-label') || b.innerText || '').trim()));
            node = node.parentElement;
          }
          if (!more) return { ok: false, note: 'More button not found on Recent row' };
          more.click();
          return { ok: true, note: '' };
        }""",
        cid,
    )
    page.wait_for_timeout(900)
    if not clicked or not clicked.get("ok"):
        return False, (clicked or {}).get("note") or "could not open Recent-row menu"
    return True, ""


def try_delete_conversation_ui(page, cid=""):
    """Delete via Recent-row More -> Delete -> dialog Delete. Returns (clicked, note).

    Live probe 2026-12-15: reply "More options" is not chat delete; sidebar must be expanded;
    confirm dialog text is "Delete chat?" with Cancel / Delete.
    """
    cid = cid or conversation_id(page.url or "")
    if not cid:
        return False, "no conversation id for Recent-row delete"
    ensure_sidebar_expanded(page)
    if not recent_link_present(page, cid):
        # Already absent from Recent - caller treats as idempotent success when import-bound.
        return True, "already absent from Recent"
    ok, note = open_recent_row_menu(page, cid)
    if not ok:
        return False, note
    delete = page.get_by_role("menuitem", name=re.compile(r"^Delete$", re.I))
    if not delete.count():
        return False, "Delete menuitem not in Recent-row menu"
    try:
        delete.first.click(timeout=5000)
    except Exception as exc:
        return False, f"Delete menuitem click failed: {type(exc).__name__}"
    page.wait_for_timeout(1000)
    dialog = page.locator("[role=dialog], [role=alertdialog]")
    if dialog.count():
        confirm = dialog.get_by_role("button", name=re.compile(r"^Delete$", re.I))
        if not confirm.count():
            return False, "Delete confirm button missing in dialog"
        try:
            confirm.last.click(timeout=5000)
        except Exception as exc:
            return False, f"Delete confirm failed: {type(exc).__name__}"
    else:
        confirm = page.get_by_role("button", name=re.compile(r"^Delete$", re.I))
        if confirm.count():
            try:
                confirm.last.click(timeout=5000)
            except Exception as exc:
                return False, f"Delete confirm failed: {type(exc).__name__}"
        else:
            return False, "Delete confirm dialog not found"
    page.wait_for_timeout(3000)
    return True, ""


def confirm_conversation_gone(page, cid, conversation_url):
    """True when the conversation is no longer in Recent (URL shell alone is not enough)."""
    try:
        page.goto(HOME_URL, wait_until="domcontentloaded", timeout=60000)
        page.wait_for_timeout(2000)
    except Exception:
        pass
    ensure_sidebar_expanded(page)
    if recent_link_present(page, cid):
        return False
    try:
        page.goto(conversation_url, wait_until="domcontentloaded", timeout=60000)
        page.wait_for_timeout(2000)
    except Exception:
        pass
    ensure_sidebar_expanded(page)
    return not recent_link_present(page, cid)


def mode_delete_chat(args, p):
    """Delete one conversation after import eligibility. Confirms gone before recording DELETED."""
    run = Run(args, "delete-chat")
    url = normalize_conversation_url(args.conversation_url or args.url)
    cid = conversation_id(url)
    expect_hash = (args.expect_hash or args.hash or "").strip().lower()
    if not cid or not is_copilot_url(url):
        run.state("DELETE_FAILED", note="delete-chat needs a Copilot /conversation/ URL.",
                  conversationUrl=url or "")
        run.ledger(conversationUrl=url, conversationId=cid, status="DELETE_FAILED",
                   contentHash=expect_hash or None, reason="missing or invalid conversation URL")
        return 2
    if not expect_hash or not re.fullmatch(r"[0-9a-f]{64}", expect_hash):
        run.state("DELETE_FAILED", note="delete-chat needs --expect-hash (64-char hex) bound to the import.",
                  conversationUrl=url, conversationId=cid)
        run.ledger(conversationUrl=url, conversationId=cid, status="DELETE_FAILED",
                   reason="missing expect-hash")
        return 2

    context, page = open_browser(run, p)
    try:
        page.goto(url, wait_until="domcontentloaded", timeout=60000)
        page.wait_for_timeout(3000)
        # Recent can lag right after a long review; refresh home once before idempotent success.
        if not conversation_still_accessible(page, cid):
            page.goto(HOME_URL, wait_until="domcontentloaded", timeout=60000)
            page.wait_for_timeout(2500)
            ensure_sidebar_expanded(page)
            page.wait_for_timeout(1500)
        if not conversation_still_accessible(page, cid):
            # Already gone: idempotent success when import-bound identity was provided.
            run.state("DELETED", conversationUrl=url, conversationId=cid, contentHash=expect_hash,
                      note="Conversation already absent; recorded as deleted (idempotent).")
            run.ledger(conversationUrl=url, conversationId=cid, status="DELETED",
                       contentHash=expect_hash, reason="already absent")
            finish(run, context, page, success=True, p=p)
            return 0
        # Optional body hash needle when still readable (generation binding soft check).
        if expect_hash:
            try:
                body = page.locator("body").inner_text() or ""
            except Exception:
                body = ""
            if body and expect_hash[:12] not in body and expect_hash not in body:
                log("DELETE_HASH_SOFT_MISS body did not show expect-hash prefix; continuing with URL identity")

        clicked, note = try_delete_conversation_ui(page, cid)
        if not clicked:
            run.state("DELETE_FAILED", conversationUrl=url, conversationId=cid, contentHash=expect_hash,
                      note=note or "Delete UI did not run")
            run.ledger(conversationUrl=url, conversationId=cid, status="DELETE_FAILED",
                       contentHash=expect_hash, reason=note or "no Delete control")
            finish(run, context, page)
            return 6

        if note != "already absent from Recent" and not confirm_conversation_gone(page, cid, url):
            run.state("DELETE_FAILED", conversationUrl=url, conversationId=cid, contentHash=expect_hash,
                      note="Delete UI ran but the conversation is still in Recent.")
            run.ledger(conversationUrl=url, conversationId=cid, status="DELETE_FAILED",
                       contentHash=expect_hash, reason="still in Recent after delete")
            finish(run, context, page)
            return 6

        run.state("DELETED", conversationUrl=url, conversationId=cid, contentHash=expect_hash)
        run.ledger(conversationUrl=url, conversationId=cid, status="DELETED", contentHash=expect_hash)
        finish(run, context, page, success=True, p=p)
        return 0
    except Exception:
        raise


def mode_cleanup(args, p):
    """Delete leftover imported review chats using conversation-level ledger reduction.

    Lock contention is handled before this mode (BUSY). PowerShell maps BUSY to skipped.
    """
    run = Run(args, "cleanup")
    rows = read_ledger_rows(run.runtime / "copilot-chats.jsonl")
    filter_project = None if getattr(args, "cleanup_all", False) else (args.project or None)
    candidates = cleanup_candidates(rows, project=filter_project, older_than_hours=args.older_than_hours)
    deleted, failed, skipped = [], [], []

    if not candidates:
        run.state("CLEANUP_DONE", deleted=0, failed=0, skipped=0, candidateCount=0,
                  note="No imported conversations eligible for cleanup.")
        return 0

    context, page = open_browser(run, p)
    try:
        for cur in candidates:
            url = cur.get("conversationUrl") or ""
            cid = cur.get("conversationId") or conversation_id(url)
            expect_hash = (cur.get("contentHash") or cur.get("planHash") or "").strip().lower()
            if not cid or not expect_hash:
                skipped.append({"conversationId": cid, "reason": "missing id or hash"})
                continue
            norm = normalize_conversation_url(url)
            page.goto(norm, wait_until="domcontentloaded", timeout=60000)
            page.wait_for_timeout(2500)
            if not conversation_still_accessible(page, cid):
                run.ledger(project=cur.get("project") or args.project, mode=cur.get("mode") or "cleanup",
                           conversationUrl=norm, conversationId=cid, status="DELETED",
                           contentHash=expect_hash, reason="already absent")
                deleted.append(cid)
                continue
            clicked, note = try_delete_conversation_ui(page, cid)
            gone = note == "already absent from Recent" or (
                clicked and confirm_conversation_gone(page, cid, norm)
            )
            if not clicked or not gone:
                reason = note or "still in Recent after delete"
                run.ledger(project=cur.get("project") or args.project, mode=cur.get("mode") or "cleanup",
                           conversationUrl=norm, conversationId=cid, status="DELETE_FAILED",
                           contentHash=expect_hash, reason=reason)
                failed.append({"conversationId": cid, "reason": reason})
                continue
            run.ledger(project=cur.get("project") or args.project, mode=cur.get("mode") or "cleanup",
                       conversationUrl=norm, conversationId=cid, status="DELETED", contentHash=expect_hash)
            deleted.append(cid)
        run.state("CLEANUP_DONE", deleted=len(deleted), failed=len(failed), skipped=len(skipped),
                  deletedIds=deleted, failedItems=failed, skippedItems=skipped,
                  candidateCount=len(candidates))
        finish(run, context, page, success=True, p=p)
        return 0 if not failed else 6
    except Exception:
        raise


def mode_step(args, p):
    """One action in the session tab. Each send is exactly one message; nothing retries."""
    run = Run(args, "step")
    page = session_page(args, p, run)
    if page is None:
        return 3
    action = args.action

    if action == "goto":
        if not is_copilot_url(args.url):
            run.state("STEP_REFUSED", action=action, note="goto accepts only https Copilot URLs.")
            return 2
        page.goto(args.url, wait_until="domcontentloaded", timeout=60000)
        page.wait_for_timeout(3000)
        run.state("STEP_DONE", action=action, url=page.url)
        return 0

    if action == "open-project":
        name = args.copilot_project or args.project
        if not open_project(page, name, wait_s=60):
            run.state("PROJECT_MISSING", action=action, copilotProject=name, url=page.url)
            return 5
        chat_mode = select_chat_mode(page)
        run.state("STEP_DONE", action=action, copilotProject=name, chatMode=chat_mode, url=page.url)
        return 0

    if action == "click-code":
        articles = page.locator("[role=article]")
        toggle = articles.last.get_by_role("button", name="Code", exact=True) if articles.count() else None
        if toggle is None or not toggle.count():
            run.state("STEP_NOOP", action=action, url=page.url, note="The last reply has no Code toggle.")
            return 0
        toggle.first.click()
        page.wait_for_timeout(1500)
        run.state("STEP_DONE", action=action, url=page.url)
        return 0

    if action == "send":
        text = Path(args.text_file).read_text(encoding="utf-8") if args.text_file else ""
        files = [Path(f) for f in args.file]
        missing = [str(f) for f in files if not f.is_file()]
        if not text.strip() or missing:
            run.state("STEP_REFUSED", action=action, missing=missing,
                      note="send needs --text-file with the message, and every --file must exist.")
            return 2
        ok = send(page, text, files)
        status = "STEP_DONE" if ok else ("COPILOT_REFUSED" if chat_refused(page) else "SEND_BLOCKED")
        run.state(status, action=action, url=page.url, files=[f.name for f in files],
                  **({"problem": SEND_PROBLEM["text"]} if not ok else {}))
        run.ledger(conversationUrl=page.url, status=status, step="send", files=[f.name for f in files])
        return 0 if ok else 6

    # read-reply: wait for the reply to settle (as a full run does), then save it only when it passes every check.
    # 2026-12-10: a one-shot read caught a round 3 reply mid-stream and reported REPLY_INCOMPLETE.
    kind = args.review_mode
    if kind == "plan":
        heading, hash_field = f"{args.project} Plan Review", "planHash"
        sections, end_prefix = ("Verified", "Findings", "Questions"), PLAN_END
    else:
        heading, hash_field = f"{args.project} External Review", "contentHash"
        sections, end_prefix = ("Verified", "Findings"), "NEEDS_SOURCE:"
    canary = None if args.no_last_line else f"End of {args.project} {kind} document {args.hash[:8]}"
    def check(r):
        found = review_problems(r, hash_field, args.hash, sections, end_prefix, canary)
        if not found and args.no_last_line:
            found = round2_source_problems(r, [])  # A round 2 reply that never read its files is no review.
        return found

    review, text, problems = read_reply(page, heading, args.timeout, check, end_prefix)
    if problems:
        if text:
            (run.runtime / f"{args.project}-{kind}-partial.md").write_text(clean_reply(text), encoding="utf-8")
        run.state("REPLY_INCOMPLETE", action=action, reviewMode=kind, problems=problems, chat=page.url)
        return 4
    out = run.runtime / f"{args.project}-{kind}-review.md"
    out.write_text(review, encoding="utf-8")
    verdict = field(review, "verdict").lower()
    review_run = Run(args, kind)
    review_run.state("REVIEW_READY", chat=page.url, verdict=verdict, reviewFile=str(out), viaStep=True,
                     **{hash_field: args.hash, hash_field + "Echoed": True})
    run.ledger(conversationUrl=page.url, status="REVIEW_READY", step="read-reply", verdict=verdict,
               reviewFile=str(out))
    run.state("STEP_DONE", action=action, reviewMode=kind, verdict=verdict, reviewFile=str(out), chat=page.url)
    return 0


def parse_args(argv):
    ap = argparse.ArgumentParser(description="Metra Copilot review driver")
    ap.add_argument("mode", choices=["diff", "plan", "login", "session", "snapshot", "step",
                                     "delete-chat", "cleanup"])
    ap.add_argument("action", nargs="?", default="", help="session: start|stop|status; step: " + "|".join(STEP_ACTIONS))
    ap.add_argument("--project", default="Metra")
    ap.add_argument("--copilot-project", default="")
    ap.add_argument("--use-project", action="store_true",
                    help="open a Copilot project chat instead of a normal home chat")
    ap.add_argument("--hash", default="")
    ap.add_argument("--expect-hash", default="",
                    help="delete-chat: sha256 bound to the imported review (contentHash or planHash)")
    ap.add_argument("--conversation-url", default="",
                    help="plan: reuse sticky Copilot conversation; delete-chat: conversation to delete")
    ap.add_argument("--older-than-hours", type=float, default=1.0,
                    help="cleanup: age floor from latest import/delete event (0 bypasses age only)")
    ap.add_argument("--cleanup-all", action="store_true",
                    help="cleanup: do not filter by --project")
    ap.add_argument("--pack-file", action="append", default=[])
    ap.add_argument("--runtime", default=str(Path.home() / "AppData/Local/Metra/copilot"))
    ap.add_argument("--profile", default=str(Path.home() / "AppData/Local/Metra/copilot/profile"))
    ap.add_argument("--repo-root", default="")
    ap.add_argument("--allowed-json", default="")
    ap.add_argument("--max-files", type=int, default=5)
    ap.add_argument("--timeout", type=int, default=900, help="seconds to wait for each reply")
    ap.add_argument("--auth-wait", type=int, default=180, help="seconds to wait for sign-in to finish")
    ap.add_argument("--project-wait", type=int, default=600, help="seconds to wait for a missing Copilot project")
    ap.add_argument("--hold", action="store_true", help="keep the window open until the operator closes it")
    ap.add_argument("--one-shot", action="store_true",
                    help="launch and close a browser for this run instead of using (or starting) the attach session")
    ap.add_argument("--url", default="", help="step goto / delete-chat: https Copilot URL")
    ap.add_argument("--text-file", default="", help="step send: file holding the message text")
    ap.add_argument("--file", action="append", default=[], help="step send: file to attach (repeatable)")
    ap.add_argument("--review-mode", choices=["diff", "plan"], default="diff", help="step read-reply: review kind")
    ap.add_argument("--no-last-line", action="store_true",
                    help="step read-reply: skip the quoted-last-line check (round 2 replies)")
    args = ap.parse_args(argv)
    hash_ok = bool(re.fullmatch(r"[0-9a-f]{64}", args.hash or ""))
    expect_ok = bool(re.fullmatch(r"[0-9a-f]{64}", (args.expect_hash or args.hash or "")))
    if args.mode in ("diff", "plan"):
        if not hash_ok:
            ap.error("--hash must be a 64-character lowercase hex sha256")
        if not args.pack_file:
            ap.error("--pack-file is required")
    if args.mode == "session" and args.action not in ("", "start", "stop", "status"):
        ap.error("session takes start, stop, or status")
    if args.mode == "step":
        if args.action not in STEP_ACTIONS:
            ap.error("step takes one of: " + ", ".join(STEP_ACTIONS))
        if args.action == "read-reply" and not hash_ok:
            ap.error("step read-reply needs --hash (64-character lowercase hex sha256)")
    if args.mode == "delete-chat":
        if not (args.conversation_url or args.url):
            ap.error("delete-chat needs --conversation-url (or --url)")
        if not expect_ok:
            ap.error("delete-chat needs --expect-hash (64-character lowercase hex sha256)")
    return args


def needs_lock(args):
    """Every run that drives a page or the profile takes the lock; status and snapshot only look."""
    if args.mode == "snapshot":
        return False
    if args.mode == "session":
        return args.action in ("start", "stop")
    return True


MODES = {"diff": mode_diff, "plan": mode_plan, "login": mode_login, "session": mode_session,
         "snapshot": mode_snapshot, "step": mode_step, "delete-chat": mode_delete_chat,
         "cleanup": mode_cleanup}


class LazyPlaywright:
    """Starts Playwright on first use, so status checks and early refusals never spin up its driver."""

    def __init__(self):
        self._p = None

    def __getattr__(self, name):
        if self._p is None:
            from playwright.sync_api import sync_playwright
            self._p = sync_playwright().start()
        return getattr(self._p, name)

    def stop(self):
        if self._p is not None:
            self._p.stop()
            self._p = None


def main(argv=None):
    args = parse_args(sys.argv[1:] if argv is None else argv)
    state_path = Path(args.runtime) / f"{args.project}.{args.mode}.state.json"
    lock = None
    CURRENT["chat"] = ""
    p = LazyPlaywright()
    try:
        if needs_lock(args):
            lock = acquire_lock(args.runtime, args.project, args.mode if not args.action else f"{args.mode} {args.action}")
        try:
            code = MODES[args.mode](args, p)
        except Exception as exc:
            evidence = save_evidence(args.runtime, args.project, args.mode, CURRENT["page"], "driver-error")
            try:
                exc.evidence = evidence
            except AttributeError:
                pass
            raise
        finally:
            p.stop()
    except Busy as exc:
        # The holder's state file is left alone; BUSY is reported on stdout and by exit code 8 only.
        log(f"STATE BUSY {exc}")
        log("RESULT " + json.dumps({"exitCode": 8, "project": args.project, "mode": args.mode, "status": "BUSY",
                                    "note": f"Another Copilot driver run is active: {exc}. Wait for it or stop it."}))
        return 8
    except Exception as exc:  # A page change should leave a readable state, not only a traceback.
        code = 9
        first = str(exc).splitlines()[0][:300] if str(exc) else ""
        if args.mode != "login":
            Path(args.runtime).mkdir(parents=True, exist_ok=True)
            state_path.write_text(json.dumps({
                "project": args.project, "mode": args.mode, "status": "DRIVER_ERROR", "updatedUtc": utc_now(),
                "note": f"{type(exc).__name__}: {first}", **getattr(exc, "evidence", {}),
                **({"chat": CURRENT["chat"]} if CURRENT["chat"] else {}),
            }, indent=2), encoding="utf-8")
        log(f"STATE DRIVER_ERROR {type(exc).__name__}: {first}")
    finally:
        release_lock(lock)
    result = {}
    if args.mode != "login" and state_path.exists():
        result = json.loads(state_path.read_text(encoding="utf-8"))
    log("RESULT " + json.dumps({"exitCode": code, **result}))
    return code


if __name__ == "__main__":
    sys.exit(main())
