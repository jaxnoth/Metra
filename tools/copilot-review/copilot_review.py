"""Metra Copilot review driver: sends an inspect pack or plan pack to Microsoft 365 Copilot and saves the reply.

Called by `.\\metra.ps1 inspect copilot`. Not meant to be run by hand, but it can be:

  python copilot_review.py login --profile DIR
  python copilot_review.py diff  --project P --hash H --pack-file F [--pack-file F ...] --runtime DIR --profile DIR
                                 [--repo-root R --allowed-json FILE --max-files 5] [--copilot-project NAME] [--hold]
  python copilot_review.py plan  --project P --hash H --pack-file F --runtime DIR --profile DIR [--hold]

Flow (diff): open the Copilot project named after the Metra project, send a short opener that carries the
first 12 characters of the contentHash, find the new chat by that hash, attach the pack as one file with an
EOF canary, and ask for a `## <Project> External Review` block. Round 1 ends with a NEEDS_SOURCE line. When
Copilot names changed source files it could not judge, round 2 attaches only those raw files (repo files in
the pack's file list, capped) in the same chat. The final reply is saved to <runtime>/<project>-diff-review.md.

Flow (plan): same chat setup, one round, `## <Project> Plan Review` bound to planHash.

The driver never imports, never affirms a gate, and never edits the attachments. The caller imports.

State is written to <runtime>/<project>.<mode>.state.json; the last stdout line is `RESULT <json>`.
Statuses: AUTH_NEEDED, PROJECT_MISSING, NO_VERIFIED_CHAT, SEND_BLOCKED, REPLY_TIMEOUT, REVIEW_READY, LOGIN_DONE.
"""
import argparse
import json
import re
import secrets
import shutil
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
    """Click the visible, enabled Send button. The page keeps a hidden disabled Send button too."""
    page.wait_for_function(
        """() => [...document.querySelectorAll('button[aria-label="Send"]')]
              .some(b => b.getAttribute('aria-disabled') !== 'true' && b.offsetParent !== null)""",
        timeout=timeout_ms,
    )
    buttons = page.locator('button[aria-label="Send"]:not([aria-disabled="true"])')
    for i in reversed(range(buttons.count())):
        if buttons.nth(i).is_visible():
            buttons.nth(i).click()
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


def send(page, text, files):
    """Attach files (if any), type the prompt, wait for Send to enable, send, and wait for the reply article."""
    if chat_refused(page):
        log("REFUSED chat already ended by a refusal; not sending")
        return False
    if files:
        page.get_by_role("button", name=re.compile(r"Add attachments|Attach|Add content", re.I)).last.click()
        upload = page.get_by_role("menuitem", name=re.compile(r"^Upload images and files$", re.I))
        upload.wait_for(state="visible", timeout=8000)
        with page.expect_file_chooser(timeout=15000) as chooser:
            upload.click()
        chooser.value.set_files([str(f) for f in files])
        page.wait_for_timeout(6000)
        log("ATTACHED " + ", ".join(Path(f).name for f in files))
    before = page.locator("[role=article]").count()
    box = message_box(page)
    box.click()
    page.keyboard.insert_text(text)
    page.wait_for_timeout(1000)
    try:
        click_send(page, timeout_ms=90000)  # A large attachment can keep Send disabled while it uploads.
    except Exception as exc:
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

class Run:
    def __init__(self, args, mode):
        self.args = args
        self.mode = mode
        self.runtime = Path(args.runtime)
        self.runtime.mkdir(parents=True, exist_ok=True)
        self.state_path = self.runtime / f"{args.project}.{mode}.state.json"
        self.result = {"project": args.project, "mode": mode}

    def state(self, status, **extra):
        self.result = {"project": self.args.project, "mode": self.mode, "status": status, "updatedUtc": utc_now(), **extra}
        self.state_path.write_text(json.dumps(self.result, indent=2), encoding="utf-8")
        log("STATE " + status)

    def ledger(self, **row):
        with (self.runtime / "copilot-chats.jsonl").open("a", encoding="utf-8") as handle:
            handle.write(json.dumps({"project": self.args.project, "mode": self.mode, "atUtc": utc_now(), **row}) + "\n")


def launch(p, profile):
    return p.chromium.launch_persistent_context(
        str(profile), headless=False, viewport={"width": 1400, "height": 900}, locale="en-US"
    )


def open_new_chat(run, page, context, copilot_project, content_hash):
    """Open the project, send an opener carrying the hash, and return the new chat URL ('' on failure)."""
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
    log("OPENER_SENT")
    # The new chat reaches the project list after a delay, and the page may have moved to /chat.
    for _ in range(8):
        page.wait_for_timeout(8000)
        open_project(page, copilot_project, wait_s=30)
        url = find_verified_chat(page, context, needle, max_candidates=5, exclude=existing)
        if url:
            return url
    run.state("NO_VERIFIED_CHAT", contentHash=content_hash,
              note="The opener was sent but no new project chat carrying the hash was found; nothing attached.")
    return ""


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


def finish(run, context, page):
    if run.args.hold and not page.is_closed():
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

    context = launch(p, args.profile)
    page = context.pages[0] if context.pages else context.new_page()
    chat_url = open_review_chat(run, page, context, copilot_project, args.hash)
    if not chat_url:
        context.close()
        return 3 if chat_url is None else 5

    if not send(page, diff_prompt(args.project, args.hash, canary, 1), [single]):
        status = "COPILOT_REFUSED" if chat_refused(page) else "SEND_BLOCKED"
        run.state(status, chat=chat_url, note="Round 1 did not land; review the chat window.")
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
        if staged and send(page, diff_prompt(args.project, args.hash, canary, 2, sources), staged):
            review2, raw2, round2_problems = read_reply(page, heading, args.timeout, lambda r: review_problems(
                r, "contentHash", args.hash, sections, "NEEDS_SOURCE:"), "NEEDS_SOURCE:")
            (run.runtime / f"{args.project}-diff-round2.md").write_text(raw2, encoding="utf-8")
            if review2:
                final, rounds = review2, 2
            else:
                log("ROUND2_INCOMPLETE " + "; ".join(round2_problems) + " (keeping the complete round 1 review)")

    review = final
    out = run.runtime / f"{args.project}-diff-review.md"
    out.write_text(review, encoding="utf-8")
    verdict = field(review, "verdict").lower()
    echoed = args.hash in review
    run.state("REVIEW_READY", chat=chat_url, contentHash=args.hash, contentHashEchoed=echoed, verdict=verdict,
              rounds=rounds, sourceFiles=sources, reviewFile=str(out), round2Problems=round2_problems)
    run.ledger(conversationUrl=chat_url, contentHash=args.hash, verdict=verdict, rounds=rounds, reviewFile=str(out))
    finish(run, context, page)
    return 0


def mode_plan(args, p):
    run = Run(args, "plan")
    plan_file = Path(args.pack_file[0])
    if not plan_file.exists():
        run.state("PACK_INCOMPLETE", missing=[str(plan_file)])
        return 2
    heading = f"{args.project} Plan Review"
    single, canary = build_single_file(args.project, [plan_file], args.hash, run.runtime / "packs", "plan")
    copilot_project = args.copilot_project or args.project

    context = launch(p, args.profile)
    page = context.pages[0] if context.pages else context.new_page()
    chat_url = open_review_chat(run, page, context, copilot_project, args.hash)
    if not chat_url:
        context.close()
        return 3 if chat_url is None else 5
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
    run.state("REVIEW_READY", chat=chat_url, planHash=args.hash, planHashEchoed=args.hash in review,
              verdict=verdict, reviewFile=str(out))
    run.ledger(conversationUrl=chat_url, planHash=args.hash, verdict=verdict, reviewFile=str(out))
    finish(run, context, page)
    return 0


def mode_login(args, p):
    context = launch(p, args.profile)
    page = context.pages[0] if context.pages else context.new_page()
    page.goto(HOME_URL, wait_until="domcontentloaded", timeout=90000)
    log("WINDOW_OPEN sign in if asked, then close the window")
    hold_until_closed(context, page)
    log("STATE LOGIN_DONE")
    return 0


def parse_args(argv):
    ap = argparse.ArgumentParser(description="Metra Copilot review driver")
    ap.add_argument("mode", choices=["diff", "plan", "login"])
    ap.add_argument("--project", default="Metra")
    ap.add_argument("--copilot-project", default="")
    ap.add_argument("--hash", default="")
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
    args = ap.parse_args(argv)
    if args.mode in ("diff", "plan"):
        if not re.fullmatch(r"[0-9a-f]{64}", args.hash or ""):
            ap.error("--hash must be a 64-character lowercase hex sha256")
        if not args.pack_file:
            ap.error("--pack-file is required")
    return args


def main(argv=None):
    args = parse_args(sys.argv[1:] if argv is None else argv)
    from playwright.sync_api import sync_playwright
    state_path = Path(args.runtime) / f"{args.project}.{args.mode}.state.json"
    try:
        with sync_playwright() as p:
            code = {"diff": mode_diff, "plan": mode_plan, "login": mode_login}[args.mode](args, p)
    except Exception as exc:  # A page change should leave a readable state, not only a traceback.
        code = 9
        if args.mode != "login":
            Path(args.runtime).mkdir(parents=True, exist_ok=True)
            state_path.write_text(json.dumps({
                "project": args.project, "mode": args.mode, "status": "DRIVER_ERROR", "updatedUtc": utc_now(),
                "note": f"{type(exc).__name__}: {str(exc).splitlines()[0][:300]}",
            }, indent=2), encoding="utf-8")
        log(f"STATE DRIVER_ERROR {type(exc).__name__}: {str(exc).splitlines()[0][:300]}")
    result = {}
    if args.mode != "login" and state_path.exists():
        result = json.loads(state_path.read_text(encoding="utf-8"))
    log("RESULT " + json.dumps({"exitCode": code, **result}))
    return code


if __name__ == "__main__":
    sys.exit(main())
