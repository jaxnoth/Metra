"""Metra BoodleBox driver: sends one prompt (with optional files) to one BoodleBox bot and saves the reply.

Plan: plans/boodlebox-lane.plan.md (approved 2026-12-12). Bite 1 is the driver core (`ask`); bite 2 adds `review`,
the Copilot fallback review lane (same pack document, fill-in form and checks as tools/copilot-review). Bite 3
uses `ask` with `--lane research --terminal sources` for the research lane (citation mapping in the reply meta).

  python boodlebox_driver.py login    [--runtime DIR --profile DIR]
  python boodlebox_driver.py session  start|stop|status
  python boodlebox_driver.py snapshot
  python boodlebox_driver.py ask      --bot @handle --text-file F [--file F ...] [--lane L] [--project P]
                                      [--terminal none|sources|images]
  python boodlebox_driver.py review   --kind diff|plan --bot @handle --project P --hash H --pack-file F [...]
                                      (diff: --gate-branch B --gate-head SHA; plan: --plan-path F)
  python boodlebox_driver.py step     read-reply --attempt ID
  python boodlebox_driver.py abandon  --attempt ID
  python boodlebox_driver.py delete-chat --chat-url URL --expect-hash HEX [--project P]
      After a verified diff import, best-effort delete of that disposable /c/<uuid> chat (confirmed gone).

Every send walks a fixed sequence and needs positive confirmation read back from the page at each step;
anything ambiguous stops the run with a named status and nothing is sent:

  1 new chat      NEW_CHAT_UNCONFIRMED   /launch/chat with an empty prompt box
  2 bot           BOT_MISSING / BOT_UNCONFIRMED   picker and prompt box both name the bot whose handle matched
  3 modes         MODE_UNCONFIRMED       Coach, Comment and Memory switches read back off; no active-mode chips
  4 attachments   ATTACH_MISMATCH / ATTACH_INCOMPLETE   every manifest upload name shown, nothing extra, none busy
  5 submit        SEND_BLOCKED           one click on the enabled "Submit prompt" button
  6 bind chat     NO_VERIFIED_CHAT       /c/<uuid>, and the sent message carries this attempt's reference token
  7 reply         REPLY_TIMEOUT / REPLY_INCOMPLETE / BOODLE_REFUSED   see reply_state()

Each run has an attempt ID. The ledger (<runtime>/boodle-chats.jsonl) gets a pre-send row before step 5 and a
sent row right after the click. A failure after the click is POST_SEND_UNRESOLVED (exit 10): never resent by
this driver or by any fallback; reconcile with `step read-reply --attempt ID` or close with `abandon`.

Same safety model as tools/copilot-review: one run at a time (<runtime>/driver.lock, BUSY exit 8), an attach
session on a 127.0.0.1 debugging port, no automatic retries, the last stdout line is `RESULT <json>`.
Failure evidence is an allowlist (page structure and control states only; message text is replaced by its
length and a short hash) plus a screenshot of the composer area, written only if the evidence folder is
readable by nobody but the user, SYSTEM and Administrators.
"""
import argparse
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "copilot-review"))
import copilot_review as cr  # noqa: E402  Shared: lock, session plumbing, process checks.

ORIGIN = "https://box.boodle.ai"
NEW_CHAT_URL = ORIGIN + "/launch/chat"
HOSTS = ("box.boodle.ai",)
MODE_NAMES = ("Coach Mode", "Comment Mode", "Memory Mode")
LEDGER_NAME = "boodle-chats.jsonl"
LEDGER_DAYS = 90
STAGING_HOURS = 24
EVIDENCE_KEEP = 40
STABLE_SECONDS = 15
INDICATOR_GRACE_SECONDS = 30

log = cr.log
utc_now = cr.utc_now


# ---------------------------------------------------------------------------
# Pure helpers (no browser). Covered by test_boodlebox_driver.py.
# ---------------------------------------------------------------------------

HANDLE_RE = re.compile(r"^@[a-z0-9][a-z0-9.\-]{0,62}$")


def normalize_handle(handle):
    """'@chatgpt-6.1' from 'chatgpt-6.1' or '@ChatGPT-6.1'. Raises ValueError for anything else."""
    h = (handle or "").strip().lower()
    if h and not h.startswith("@"):
        h = "@" + h
    if not HANDLE_RE.match(h):
        raise ValueError(f"not a BoodleBox bot handle: {handle!r}")
    return h


def new_attempt_id():
    return datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ") + "-" + secrets.token_hex(3)


def reference_token(attempt_id):
    """Short token carried in the sent message so the chat can be bound to this attempt."""
    return "ref " + hashlib.sha256(attempt_id.encode("utf-8")).hexdigest()[:10]


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


# The upload dialog's accepted types (observed 2026-12-12). Anything else is sent as a .txt copy, the way the
# Copilot driver handles .ps1 files; binary types outside this list are refused.
ACCEPTED_SUFFIXES = frozenset({".pdf", ".docx", ".txt", ".md", ".json", ".csv", ".xlsx", ".pptx", ".png", ".jpg",
                               ".jpeg"})
BINARY_SUFFIXES = frozenset({".exe", ".dll", ".zip", ".7z", ".gz", ".msi", ".bin", ".gif", ".webp", ".bmp",
                             ".mp4", ".mov", ".mp3", ".wav", ".pfx", ".p12"})
SIZE_LIMITS = {".png": 10 << 20, ".jpg": 10 << 20, ".jpeg": 10 << 20, ".csv": 10 << 20, ".xlsx": 10 << 20}
DEFAULT_SIZE_LIMIT = 100 << 20


def upload_name(path, digest):
    """<stem>-<hash8><suffix>: two different files can never share an upload name. Unaccepted text types get
    .txt appended (deploy.ps1 -> deploy-1a2b3c4d.ps1.txt)."""
    p = Path(path)
    suffix = p.suffix.lower()
    if suffix in ACCEPTED_SUFFIXES:
        return f"{p.stem}-{digest[:8]}{p.suffix}"
    return f"{p.stem}-{digest[:8]}{p.suffix}.txt"


def file_manifest(paths):
    """[{path, uploadName, size, sha256}] for the files to attach. Raises ValueError on a duplicate upload name
    (the same content attached twice) or a missing file."""
    out, seen = [], set()
    for raw in paths:
        p = Path(raw)
        if not p.is_file():
            raise ValueError(f"attachment not found: {p}")
        if p.suffix.lower() in BINARY_SUFFIXES:
            raise ValueError(f"attachment type not accepted by BoodleBox: {p.name}")
        data = p.read_bytes()
        limit = SIZE_LIMITS.get(p.suffix.lower(), DEFAULT_SIZE_LIMIT)
        if len(data) > limit:
            raise ValueError(f"attachment too large for BoodleBox ({len(data)} bytes, limit {limit}): {p.name}")
        digest = sha256_bytes(data)
        name = upload_name(p, digest)
        if name in seen:
            raise ValueError(f"duplicate attachment: {p.name} (same content attached twice)")
        seen.add(name)
        out.append({"path": str(p.resolve()), "uploadName": name, "size": len(data), "sha256": digest})
    return out


def attachment_problems(manifest, shown, pending=(), errored=()):
    """Compare the composer with the manifest. Returns (status, problems); status '' when it matches exactly.

    shown: upload names visible as attachment chips; pending: names still uploading; errored: names showing an
    upload error. Anything still uploading or errored counts as not attached.
    """
    want = {m["uploadName"] for m in manifest}
    shown, pending, errored = set(shown), set(pending), set(errored)
    problems = []
    missing = sorted(want - shown)
    extra = sorted(shown - want)
    busy = sorted((pending | errored) & want)
    if missing:
        problems.append("missing: " + ", ".join(missing))
    if extra:
        problems.append("unexpected: " + ", ".join(extra))
    if busy:
        problems.append("not finished uploading: " + ", ".join(busy))
    if not problems:
        return "", []
    return ("ATTACH_INCOMPLETE" if busy and not missing and not extra else "ATTACH_MISMATCH"), problems


SELECTED_RE = re.compile(r"^(?:Open|Close) bot selection modal - (.+) is currently selected$")


def selected_bot_name(picker_label):
    m = SELECTED_RE.match((picker_label or "").strip())
    return m.group(1).strip() if m else ""


def bot_confirmed(want_name, picker_label, prompt_label):
    """True when both the picker button and the prompt box name the bot that was clicked."""
    return bool(want_name) and selected_bot_name(picker_label) == want_name \
        and (prompt_label or "").strip() == f"Your prompt to {want_name}"


def mode_problems(switches, active_chips):
    """switches: {mode name: checked (bool) or None if not found}; active_chips: labels in "Active prompt modes".
    Every mode in MODE_NAMES must read back as found and off, and no chip may be active."""
    problems = []
    for name in MODE_NAMES:
        state = switches.get(name)
        if state is None:
            problems.append(f"{name} switch not found")
        elif state:
            problems.append(f"{name} is on")
    if active_chips:
        problems.append("active mode chips: " + ", ".join(active_chips))
    return problems


HEADER_HANDLE_RE = re.compile(r"(?<![\w@])(@[a-z0-9][a-z0-9.\-]{0,62})(?![\w.\-])")


def reply_handle(header_text):
    """The bot handle shown in a reply's header ('' if none)."""
    m = HEADER_HANDLE_RE.search(header_text or "")
    return m.group(1) if m else ""


def reply_state(generating, submit_present, stable_for, terminal_ok, indicator_missing_for):
    """One poll of the reply. 'generating' | 'settling' | 'complete' | 'no-indicator'.

    Complete needs all three: the Stop button gone with Submit back, text unchanged for STABLE_SECONDS, and the
    lane's terminal check. If neither Stop nor Submit has been on the page for INDICATOR_GRACE_SECONDS, the
    page changed in a way the driver cannot read, and text stability alone is not trusted.
    """
    if generating:
        return "generating"
    if not submit_present:
        return "no-indicator" if indicator_missing_for >= INDICATOR_GRACE_SECONDS else "settling"
    if stable_for >= STABLE_SECONDS and terminal_ok:
        return "complete"
    return "settling"


REFUSAL_RE = re.compile(r"can.t (help|assist) with (that|this)|unable to (help|assist|respond)|violates? (our|the) "
                        r"(usage|content) polic|content (was )?(flagged|filtered)", re.I)


def is_refusal(text):
    """A short reply that is only a refusal. Long replies that mention policy in passing are not refusals."""
    t = (text or "").strip()
    return bool(t) and len(t) < 600 and bool(REFUSAL_RE.search(t))


CITATION_MARK_RE = re.compile(r"\[(\d+)\]")
LINK_CITATION_RE = re.compile(r"^\s*\[?(\d+)\]?\s*$")
SOURCES_HEADING_RE = re.compile(r"(?im)^#{0,3}\s*sources?\b")


def map_citations(text, links):
    """Map inline [n] markers to hrefs from the reply's captured link elements.

    A citation counts as mapped only when a link element's accessible text is that marker (or the bare number),
    or the link text itself contains `[n]`. URLs are never inferred or looked up. Returns sources (distinct
    http(s) hrefs in order of first appearance), citationsMapped ({n: url} for markers that resolved), and
    unmappedCitations (marker numbers with no matching link).
    """
    markers, seen_markers = [], set()
    for m in CITATION_MARK_RE.finditer(text or ""):
        n = int(m.group(1))
        if n not in seen_markers:
            seen_markers.add(n)
            markers.append(n)

    by_num = {}
    sources, seen_urls = [], set()
    for link in links or []:
        href = (link.get("href") or "").strip()
        label = (link.get("text") or "").strip()
        if href.startswith(("http://", "https://")) and href not in seen_urls:
            seen_urls.add(href)
            sources.append(href)
        if not href.startswith(("http://", "https://")):
            continue
        bare = LINK_CITATION_RE.fullmatch(label)
        if bare:
            n = int(bare.group(1))
            if n not in by_num:
                by_num[n] = href
            continue
        for cm in CITATION_MARK_RE.finditer(label):
            n = int(cm.group(1))
            if n not in by_num:
                by_num[n] = href

    mapped = {str(n): by_num[n] for n in markers if n in by_num}
    unmapped = [n for n in markers if n not in by_num]
    return {"sources": sources, "citationsMapped": mapped, "unmappedCitations": unmapped}


def has_sources_section(reply):
    """True when the reply has link elements or a Sources heading (research terminal check)."""
    if reply.get("links"):
        return True
    return bool(SOURCES_HEADING_RE.search(reply.get("text") or ""))


def short_hash(text):
    return hashlib.sha256((text or "").encode("utf-8")).hexdigest()[:8]


KEEP_NAME_ROLES = frozenset({"button", "switch", "menuitem", "menuitemcheckbox", "tab", "dialog", "textbox",
                             "checkbox", "combobox", "listbox", "option", "radio"})


def redact_nodes(nodes):
    """Evidence allowlist. Keeps tag, role, control states, data-id, and the accessible name of UI controls
    outside messages and the chat list; every other name or text becomes '<len N #hash>'."""
    out = []
    for n in nodes:
        name = n.get("name") or ""
        keep = (n.get("role") or n.get("tag", "").lower()) in KEEP_NAME_ROLES and not n.get("inMessage") \
            and len(name) <= 80
        row = {k: n[k] for k in ("tag", "role", "checked", "disabled", "expanded", "busy", "dataId") if n.get(k)
               not in (None, "", False)}
        if name:
            row["name"] = name if keep else f"<len {len(name)} #{short_hash(name)}>"
        if n.get("href"):
            row["href"] = re.sub(r"[?#].*$", "", n["href"])
        out.append(row)
    return out


def inside_git_tree(path):
    """True when git says path is inside a working tree and not ignored there: runtime data must never be
    committable. Asks git rather than looking for .git entries (a stray C:\\.git is not a repository).
    False when git is not installed."""
    p = Path(path).resolve()
    d = p
    while not d.is_dir() and d != d.parent:
        d = d.parent
    try:
        inside = subprocess.run(["git", "-C", str(d), "rev-parse", "--is-inside-work-tree"],
                                capture_output=True, text=True, timeout=15)
        if inside.returncode != 0 or inside.stdout.strip() != "true":
            return False
        ignored = subprocess.run(["git", "-C", str(d), "check-ignore", "-q", "--no-index", str(p)],
                                 capture_output=True, text=True, timeout=15)
        return ignored.returncode != 0
    except (OSError, subprocess.SubprocessError):
        return False


ALLOWED_PRINCIPALS = ("NT AUTHORITY\\SYSTEM", "BUILTIN\\Administrators", "CREATOR OWNER", "OWNER RIGHTS")


ACE_RE = re.compile(r"^(.+?):(\((?:[A-Z]+|[A-Z]+(?:,[A-Z]+)+)\))+$")


def acl_problems(icacls_text, user, folder="", extra=()):
    """Principals other than the user, SYSTEM, Administrators that hold any access in `icacls <folder>` output.
    The first output line starts with the folder path itself, which may contain spaces; it is stripped."""
    allowed = {a.lower() for a in ALLOWED_PRINCIPALS} | {(user or "").lower()} | {e.lower() for e in extra if e}
    bad = []
    for line in (icacls_text or "").splitlines():
        line = line.strip()
        if folder and line.lower().startswith(str(folder).lower()):
            line = line[len(str(folder)):].strip()
        m = ACE_RE.match(line)
        if not m:
            continue
        principal = m.group(1).strip()
        if principal.lower() not in allowed and principal not in bad:
            bad.append(principal)
    return bad


def prune_ledger_lines(lines, now=None, days=LEDGER_DAYS):
    """Ledger rows newer than `days`; unparseable rows are dropped."""
    now = now or datetime.now(timezone.utc)
    cutoff = now - timedelta(days=days)
    keep = []
    for line in lines:
        try:
            row = json.loads(line)
            at = datetime.strptime(row["atUtc"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        except Exception:
            continue
        if at >= cutoff:
            keep.append(line if line.endswith("\n") else line + "\n")
    return keep


def attempt_rows(lines, attempt_id):
    rows = []
    for line in lines:
        try:
            row = json.loads(line)
        except Exception:
            continue
        if row.get("attempt") == attempt_id:
            rows.append(row)
    return rows


def lane_ready(readiness, lane):
    """readiness: parsed readiness.json. A lane is ready once its live acceptance run has been recorded."""
    entry = (readiness or {}).get(lane) or {}
    return bool(entry.get("readyUtc")) and bool(entry.get("attempts"))


def is_boodle_url(url):
    m = re.match(r"^https://([^/?#]+)(/|$)", url or "")
    return bool(m) and m.group(1).lower() in HOSTS


CHAT_URL_RE = re.compile(r"^https://box\.boodle\.ai/c/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})"
                         r"(?:[/?#]|$)")


def chat_id(url):
    m = CHAT_URL_RE.match(url or "")
    return m.group(1) if m else ""


def normalize_chat_url(url):
    """Canonical https://box.boodle.ai/c/<uuid> when an id is present; else trimmed original."""
    cid = chat_id(url)
    if not cid:
        return (url or "").strip()
    return f"{ORIGIN}/c/{cid}"


def chat_link_present(page, cid):
    """True when the sidebar (or page) still lists /c/<cid>."""
    if not cid:
        return False
    try:
        return bool(page.evaluate(
            """(cid) => !!document.querySelector(`a[href="/c/${cid}"], a[href*="/c/${cid}"]`)""",
            cid,
        ))
    except Exception:
        return False


def dismiss_overlays(page):
    """Close leftover modals (bot picker, etc.) that can steal the first dialog locator."""
    for _ in range(4):
        try:
            page.keyboard.press("Escape")
            page.wait_for_timeout(250)
        except Exception:
            break
    close = page.get_by_role("button", name=re.compile(r"^Close$", re.I))
    if close.count():
        try:
            close.first.click(timeout=1500)
            page.wait_for_timeout(300)
        except Exception:
            pass


def try_delete_chat_ui(page, cid=""):
    """Delete via Toggle chat actions menu -> Delete Chat -> dialog Delete.

    Live probe 2026-12-16: in-chat menu is authoritative; confirm text is
    "Are you sure you want to delete this chat?" with Cancel / Delete.
    """
    cid = cid or chat_id(page.url or "")
    if not cid:
        return False, "no chat id for delete"
    dismiss_overlays(page)
    if not chat_link_present(page, cid) and "/c/" + cid not in (page.url or ""):
        return True, "already absent from chat list"
    actions = page.get_by_role("button", name=re.compile(r"^Toggle chat actions menu$", re.I))
    if not actions.count():
        # Sidebar row "Open item actions menu" next to the /c/<cid> link.
        opened = page.evaluate(
            """(cid) => {
              const a = document.querySelector(`a[href="/c/${cid}"], a[href*="/c/${cid}"]`);
              if (!a) return false;
              let row = a.closest('li, [role=listitem]') || a.parentElement;
              for (let i = 0; i < 4 && row; i++) {
                const btn = [...row.querySelectorAll('button')].find(b =>
                  /item actions|actions menu/i.test(b.getAttribute('aria-label') || ''));
                if (btn) { btn.click(); return true; }
                row = row.parentElement;
              }
              return false;
            }""",
            cid,
        )
        if not opened:
            return False, "Toggle chat actions menu not found and sidebar item actions unavailable"
        page.wait_for_timeout(600)
    else:
        try:
            actions.first.click(timeout=5000)
        except Exception as exc:
            return False, f"chat actions menu click failed: {type(exc).__name__}"
        page.wait_for_timeout(600)

    delete_item = page.get_by_role("menuitem", name=re.compile(r"^Delete Chat$", re.I))
    if not delete_item.count():
        # Some builds expose Delete Chat as plain text inside the menu, not role=menuitem.
        delete_item = page.get_by_text("Delete Chat", exact=True)
    if not delete_item.count():
        return False, "Delete Chat not in chat actions menu"
    try:
        delete_item.last.click(timeout=5000)
    except Exception as exc:
        return False, f"Delete Chat click failed: {type(exc).__name__}"
    page.wait_for_timeout(1000)

    dialogs = page.locator("[role=dialog], [role=alertdialog]")
    confirm = None
    for i in range(dialogs.count()):
        try:
            text = dialogs.nth(i).inner_text() or ""
        except Exception:
            continue
        if re.search(r"delete this chat|delete chat", text, re.I):
            confirm = dialogs.nth(i).get_by_role("button", name=re.compile(r"^Delete$", re.I))
            break
    if confirm is None or not confirm.count():
        confirm = page.get_by_role("button", name=re.compile(r"^Delete$", re.I))
    if not confirm.count():
        return False, "Delete confirm button missing"
    try:
        confirm.last.click(timeout=5000)
    except Exception as exc:
        return False, f"Delete confirm failed: {type(exc).__name__}"
    page.wait_for_timeout(3000)
    return True, ""


def confirm_chat_gone(page, cid, chat_url):
    """True when /c/<cid> is no longer listed (URL shell alone is not enough)."""
    try:
        page.goto(NEW_CHAT_URL, wait_until="domcontentloaded", timeout=60000)
        page.wait_for_timeout(2000)
    except Exception:
        pass
    if chat_link_present(page, cid):
        return False
    try:
        page.goto(chat_url, wait_until="domcontentloaded", timeout=60000)
        page.wait_for_timeout(2000)
    except Exception:
        pass
    return not chat_link_present(page, cid)


# ---------------------------------------------------------------------------
# Run state, ledger, evidence
# ---------------------------------------------------------------------------

FAILURE_STATUSES = frozenset({"AUTH_NEEDED", "NEW_CHAT_UNCONFIRMED", "BOT_MISSING", "BOT_UNCONFIRMED",
                              "MODE_UNCONFIRMED", "ATTACH_MISMATCH", "ATTACH_INCOMPLETE", "SEND_BLOCKED",
                              "NO_VERIFIED_CHAT", "REPLY_TIMEOUT", "REPLY_INCOMPLETE", "BOODLE_REFUSED",
                              "POST_SEND_UNRESOLVED", "DELETE_FAILED"})
CURRENT = {"page": None, "run": None}
# The owner's other accounts allowed to read evidence (--evidence-reader / METRA_BOODLEBOX_EVIDENCE_READERS,
# semicolon-separated; the PowerShell lane fills it from boodlebox.evidenceReaders). Owner decision 2026-12-12:
# Domain account aliases for the same operator as the local profile owner (set via config, not hard-coded here).
EVIDENCE_READERS = []

EVIDENCE_JS = """() => {
  const sel = 'button,a,input,textarea,select,[role],h1,h2,h3,article,dialog,li[data-id]';
  return [...document.querySelectorAll(sel)].slice(0, 1500).map(e => ({
    tag: e.tagName, role: e.getAttribute('role') || (e.tagName === 'BUTTON' ? 'button' : ''),
    name: (e.getAttribute('aria-label') || (['BUTTON','A','H1','H2','H3'].includes(e.tagName) ? e.innerText : '')
           || '').trim().replace(/\\s+/g, ' ').slice(0, 200),
    checked: e.getAttribute('aria-checked') === 'true' || (e.type === 'checkbox' && e.checked),
    disabled: e.disabled === true || e.getAttribute('aria-disabled') === 'true',
    expanded: e.getAttribute('aria-expanded') === 'true',
    busy: e.getAttribute('aria-busy') === 'true',
    dataId: e.getAttribute('data-id') || '',
    href: e.tagName === 'A' ? (e.getAttribute('href') || '') : '',
    inMessage: !!e.closest('article,[role=log],nav')
  }));
}"""


def evidence_folder_ok(folder):
    """True when only the user, SYSTEM and Administrators can read the folder (Windows), or not on Windows."""
    if sys.platform != "win32":
        return True
    try:
        text = subprocess.run(["icacls", str(folder)], capture_output=True, text=True, timeout=15).stdout
    except Exception:
        return False
    user = f"{os.environ.get('USERDOMAIN', '')}\\{os.environ.get('USERNAME', '')}"
    bad = acl_problems(text, user, folder, EVIDENCE_READERS)
    if bad:
        log("EVIDENCE_REFUSED the evidence folder is readable by " + ", ".join(bad))
    return not bad


def save_evidence(runtime, label, page, tag):
    """Allowlisted page structure plus a composer-area screenshot. {} when not possible or not allowed."""
    if page is None:
        return {}
    try:
        if page.is_closed():
            return {}
        folder = Path(runtime) / "evidence"
        folder.mkdir(parents=True, exist_ok=True)
        if not evidence_folder_ok(folder):
            return {}
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        stem = f"{label}-{stamp}-{tag}".replace(" ", "_")
        structure = folder / (stem + ".json")
        structure.write_text(json.dumps({"url": re.sub(r"[?#].*$", "", page.url),
                                         "nodes": redact_nodes(page.evaluate(EVIDENCE_JS))}, indent=1),
                             encoding="utf-8")
        png = folder / (stem + ".png")
        area = composer(page)
        try:
            if not area.count():
                raise LookupError("no composer on the page")
            area.screenshot(path=str(png), timeout=10000)  # Composer and controls only, never the messages.
        except Exception:
            png = None
        for old in sorted(folder.glob("*.*"), key=lambda f: f.stat().st_mtime, reverse=True)[EVIDENCE_KEEP:]:
            old.unlink(missing_ok=True)
        log(f"EVIDENCE {structure}")
        return {"evidence": {"structure": str(structure), "screenshot": str(png) if png else "",
                             "url": re.sub(r"[?#].*$", "", page.url)}}
    except Exception as exc:
        log(f"EVIDENCE_FAILED {type(exc).__name__}")
        return {}


def run_label(args, mode):
    """State-file label: <project>.<lane> for ask, <project>.review-<kind> for review, else <project>.<mode>."""
    if mode == "ask":
        return f"{args.project}.{args.lane}"
    if mode == "review":
        return f"{args.project}.review-{args.kind}"
    return f"{args.project}.{mode}"


class Run:
    def __init__(self, args, mode):
        self.args = args
        self.mode = mode
        self.runtime = Path(args.runtime)
        self.runtime.mkdir(parents=True, exist_ok=True)
        self.label = run_label(args, mode)
        self.state_path = self.runtime / f"{self.label}.state.json"
        self.result = {}
        self.page = None
        self.attached = False
        self.auto_session = False
        self.attempt = getattr(args, "attempt", "") or ""
        self.sent = False  # True once Submit was clicked: any later failure is POST_SEND_UNRESOLVED.
        self._evidence_taken = set()
        CURRENT["run"] = self

    def state(self, status, **extra):
        if status in FAILURE_STATUSES and status not in self._evidence_taken and "evidence" not in extra:
            self._evidence_taken.add(status)
            extra.update(save_evidence(self.runtime, self.label, self.page, status.lower()))
        self.result = {"project": self.args.project, "mode": self.mode, "status": status, "updatedUtc": utc_now(),
                       **({"attempt": self.attempt} if self.attempt else {}), **extra}
        self.state_path.write_text(json.dumps(self.result, indent=2), encoding="utf-8")
        log("STATE " + status)

    def ledger(self, **row):
        path = self.runtime / LEDGER_NAME
        with path.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps({"atUtc": utc_now(), "project": self.args.project, "mode": self.mode,
                                     **({"attempt": self.attempt} if self.attempt else {}), **row}) + "\n")


def prune_runtime(runtime):
    """Ledger rows older than LEDGER_DAYS and staging folders older than STAGING_HOURS."""
    runtime = Path(runtime)
    ledger = runtime / LEDGER_NAME
    if ledger.exists():
        lines = ledger.read_text(encoding="utf-8").splitlines(keepends=True)
        keep = prune_ledger_lines(lines)
        if len(keep) != len(lines):
            ledger.write_text("".join(keep), encoding="utf-8")
    staging = runtime / "staging"
    if staging.is_dir():
        cutoff = time.time() - STAGING_HOURS * 3600
        for d in staging.iterdir():
            if d.is_dir() and d.stat().st_mtime < cutoff:
                shutil.rmtree(d, ignore_errors=True)


# ---------------------------------------------------------------------------
# Browser plumbing
# ---------------------------------------------------------------------------

def pick_page(context):
    pages = [pg for pg in context.pages if not pg.is_closed()]
    boodle = [pg for pg in pages if is_boodle_url(pg.url)]
    if boodle:
        return boodle[-1]
    return pages[0] if pages else context.new_page()


def attach(p, info):
    browser = p.chromium.connect_over_cdp(f"http://127.0.0.1:{int(info['port'])}")
    context = browser.contexts[0] if browser.contexts else browser.new_context()
    return context, pick_page(context)


def start_session(p, runtime, profile):
    return cr.start_session(p, runtime, profile, url=NEW_CHAT_URL,
                            ready_note="BoodleBox is open in the session window. Sign in there if asked. "
                                       "Stop with session stop.")


def open_browser(run, p):
    """(context, page) in the attach session: the running one, else one this run starts."""
    info = cr.session_info(run.runtime)
    if not info:
        info, status, note = start_session(p, run.runtime, run.args.profile)
        if info is None:
            raise RuntimeError(f"{status}: {note}")
        run.auto_session = True
    if not info["healthy"]:
        raise RuntimeError("A BoodleBox session is running but not answering on its debugging port. "
                           "Close its window or run session stop, then rerun.")
    context, page = attach(p, info)
    run.attached = True
    run.page = page
    CURRENT["page"] = page
    log(f"ATTACHED session on port {info['port']}")
    return context, page


def finish(run, p, success):
    """A session this run started closes after a clean finish; anything else stays open for snapshot/step."""
    if run.auto_session and success:
        log("SESSION_CLOSING clean finish; closing the session window this run opened")
        if not cr.stop_session(p, run.runtime):
            log("SESSION_STOP_PENDING the session window did not close; close it by hand")
    elif run.attached:
        log("LEFT_OPEN the session window stays on this page; use snapshot / step, or session stop when done")


def prompt_box(page):
    return page.locator('[role=textbox][contenteditable=true][aria-label^="Your prompt to "]').first


def composer(page):
    """The composer container: the innermost element holding both the prompt box and the Submit button."""
    return page.locator('div:has([aria-label^="Your prompt to "]):has(button[aria-label="Submit prompt"])'
                        ':not(:has(div[role=log]))').last


def signed_in(page):
    try:
        return prompt_box(page).count() > 0 and prompt_box(page).is_visible()
    except Exception:
        return False


def wait_signed_in(page, wait_s):
    deadline = time.time() + wait_s
    while time.time() < deadline:
        if signed_in(page):
            return True
        page.wait_for_timeout(2000)
    return signed_in(page)


def goto_new_chat(page):
    page.goto(NEW_CHAT_URL, wait_until="domcontentloaded", timeout=60000)
    page.wait_for_timeout(2500)


def dismiss_overlays(page):
    """Close welcome/tooltips/team/cookie dialogs that intercept composer clicks (2026-12-16 media DRIVER_ERROR)."""
    for _ in range(6):
        acted = False
        for name in ("Dismiss welcome message", "Close", "Cookie Preferences", "Accept", "Accept all"):
            btn = page.get_by_role("button", name=re.compile(r"^" + re.escape(name) + r"$", re.I))
            if name == "Cookie Preferences":
                # Preferences opens a panel - Escape is enough; do not click into settings.
                continue
            if btn.count():
                try:
                    btn.first.click(timeout=1500)
                    page.wait_for_timeout(250)
                    acted = True
                except Exception:
                    pass
        page.keyboard.press("Escape")
        page.wait_for_timeout(200)
        if not acted:
            # One more Escape pass, then stop when nothing dismissible was clicked.
            page.keyboard.press("Escape")
            page.wait_for_timeout(200)
            break


def new_chat_confirmed(page):
    """On /launch/chat with an empty prompt box and no attachment chips left over from an earlier attempt."""
    if not page.url.split("?")[0].rstrip("/").endswith("/launch/chat"):
        return False
    try:
        return (prompt_box(page).inner_text() or "").strip() == "" and not composer_chips(page)
    except Exception:
        return False


PICK_BOT_JS = """(handle) => {
  const d = [...document.querySelectorAll('[role=dialog]')].find(x => /Choose a bot/i.test(x.getAttribute('aria-label') || '')
             || x.querySelector('[aria-label="Bot Categories"]'));
  if (!d) return {dialog: false};
  const leaves = [...d.querySelectorAll('li')].filter(l => !l.querySelector('li'));
  const handles = [];
  let hit = null;
  for (const l of leaves) {
    const s = l.querySelector('small');
    if (!s) continue;
    const h = (s.textContent || '').trim();
    handles.push(h);
    if (h === handle) hit = l;
  }
  if (!hit) return {dialog: true, found: false, handles};
  const label = hit.querySelector('small').parentElement;
  const name = (label.childNodes[0] && label.childNodes[0].textContent || '').trim();
  hit.scrollIntoView({block: 'center'});
  const visible = hit.offsetHeight > 0;
  return {dialog: true, found: true, visible, name, handles};
}"""


def picker_button(page):
    return page.locator('button[aria-label*="bot selection modal"]').first


def picker_dialog_open(page):
    try:
        return "Close bot selection modal" in (picker_button(page).get_attribute("aria-label") or "")
    except Exception:
        return False


def select_bot(page, handle):
    """Pick the bot by its exact handle. Returns (status, info): status '' on a confirmed selection."""
    dismiss_overlays(page)
    if not picker_dialog_open(page):
        picker_button(page).click(timeout=15000)
        page.wait_for_timeout(1200)
    dialog = page.locator('[role=dialog]').filter(has=page.locator('[aria-label="Bot Categories"]')).first
    found = {"found": False, "visible": False, "handles": []}
    # Prefer the picker search box: the category rail may only expose Popular until scrolled, and
    # "AI Models" is not always a clickable button (2026-12-16 media @sdxl DRIVER_ERROR).
    search = dialog.locator("input")
    if search.count():
        # The search box can lag the dialog opening (2026-12-30 trial: a 30s fill timeout). Wait briefly, and let a
        # failed fill fall through to the category folders below instead of aborting the whole send.
        try:
            search.first.wait_for(state="visible", timeout=5000)
        except Exception:
            pass
        for needle in (handle.lstrip("@"), handle, handle.lstrip("@").replace("-", " ")):
            try:
                search.first.fill("", timeout=5000)
                search.first.fill(needle, timeout=5000)
            except Exception:
                continue
            page.wait_for_timeout(700)
            found = page.evaluate(PICK_BOT_JS, handle)
            if found.get("found") and found.get("visible"):
                break
    if not found.get("found") or not found.get("visible"):
        ai = dialog.get_by_role("button", name="AI Models", exact=True)
        if ai.count():
            try:
                ai.first.click(timeout=5000)
                page.wait_for_timeout(1000)
            except Exception:
                pass
        found = page.evaluate(PICK_BOT_JS, handle)
        if not found.get("visible"):
            # Vendor folders (h2 buttons) may be collapsed; open them one at a time until the handle shows.
            folders = dialog.locator("h2 > button")
            for i in range(folders.count()):
                folders.nth(i).click()
                page.wait_for_timeout(500)
                found = page.evaluate(PICK_BOT_JS, handle)
                if found.get("visible"):
                    break
    if not found.get("found") or not found.get("visible"):
        page.keyboard.press("Escape")
        return "BOT_MISSING", {"visibleHandles": sorted(set(found.get("handles") or []))}
    name = found["name"]
    row = dialog.locator("li:not(:has(li))").filter(
        has=page.locator("small", has_text=re.compile("^" + re.escape(handle) + "$")))
    # A pointer click lands on a sticky vendor heading (h2) that overlaps the rows (2026-12-12), so the row's
    # Select button gets a dispatched click. The read-back below is what proves the right bot was picked.
    row.locator("button").first.dispatch_event("click")
    page.wait_for_timeout(1200)
    if picker_dialog_open(page):
        page.keyboard.press("Escape")
        page.wait_for_timeout(500)
    picker_label = picker_button(page).get_attribute("aria-label") or ""
    prompt_label = prompt_box(page).get_attribute("aria-label") or ""
    if not bot_confirmed(name, picker_label, prompt_label):
        return "BOT_UNCONFIRMED", {"wanted": name, "picker": picker_label, "prompt": prompt_label}
    return "", {"botName": name}


def active_mode_chips(page):
    return page.evaluate("""() => [...document.querySelectorAll('ul[aria-label="Active prompt modes"] li')]
                              .map(l => (l.innerText || '').trim()).filter(Boolean)""")


def mode_switches_visible(page):
    """True when the Modes panel shows the required Coach/Comment/Memory switches."""
    return all(
        page.get_by_role("switch", name=re.compile("^" + re.escape(name))).count()
        for name in MODE_NAMES
    )


def open_modes_menu(page):
    """Open the Modes panel. Attach is a toggle - do not click it when Modes is already reachable."""
    dismiss_overlays(page)
    if mode_switches_visible(page):
        return
    modes_btn = page.get_by_role("button", name=re.compile(r"^\s*Modes\b"))
    if modes_btn.count() == 0:
        page.locator('button[aria-label="Attach, modes and skills"]').first.click(timeout=15000)
        page.wait_for_timeout(700)
        modes_btn = page.get_by_role("button", name=re.compile(r"^\s*Modes\b"))
    if modes_btn.count():
        modes_btn.first.click(timeout=15000)
        page.wait_for_timeout(700)
    if mode_switches_visible(page):
        return
    # Attach was open and the first click closed it; open again and enter Modes.
    page.locator('button[aria-label="Attach, modes and skills"]').first.click()
    page.wait_for_timeout(700)
    page.get_by_role("button", name=re.compile(r"^\s*Modes\b")).first.click()
    page.wait_for_timeout(700)


def read_mode_switches(page):
    out = {}
    for name in MODE_NAMES:
        sw = page.get_by_role("switch", name=re.compile("^" + re.escape(name)))
        out[name] = sw.first.is_checked() if sw.count() else None
    return out


def set_modes_off(page):
    """Turn Coach/Comment/Memory off and read every switch back. Returns the list of problems ([] = confirmed)."""
    for _ in range(3):  # Chips first: each has its own "Turn off <name>" button.
        chip = page.locator('ul[aria-label="Active prompt modes"] button[aria-label^="Turn off "]')
        if not chip.count():
            break
        chip.first.click()
        page.wait_for_timeout(600)
    switches = {name: None for name in MODE_NAMES}
    for _ in range(3):
        open_modes_menu(page)
        switches = read_mode_switches(page)
        if any(v is not None for v in switches.values()):
            break
        page.keyboard.press("Escape")
        page.wait_for_timeout(300)
    for name, on in switches.items():
        if on:
            page.get_by_role("switch", name=re.compile("^" + re.escape(name))).first.click()
            page.wait_for_timeout(500)
    switches = read_mode_switches(page)
    page.keyboard.press("Escape")
    page.wait_for_timeout(300)
    page.keyboard.press("Escape")
    page.wait_for_timeout(500)
    return mode_problems(switches, active_mode_chips(page)), switches


COMPOSER_FILES_JS = """() => {
  const box = document.querySelector('[role=textbox][aria-label^="Your prompt to "]');
  let c = box; for (let i = 0; i < 10 && c && !c.querySelector('button[aria-label="Submit prompt"]'); i++) c = c.parentElement;
  if (!c) return [];
  return [...c.querySelectorAll('li')].filter(li => li.querySelector('[role=status]')).map(li => {
    const status = (li.querySelector('[role=status]').innerText || '').trim();
    const m = status.match(/[\u201c"](.+?)[\u201d"]/);
    return {name: m ? m[1] : '', status};
  });
}"""

STAGED_JS = """() => {
  const dialogs = [...document.querySelectorAll('[role=dialog]')];
  const d = dialogs.find(x => /Attach knowledge/i.test(x.getAttribute('aria-label') || '')
                         || x.querySelector('input[type=file]')) || null;
  if (!d) return [];
  return [...d.querySelectorAll('[aria-label$=" from items to upload"]')]
    .map(b => b.getAttribute('aria-label').replace(/^Remove /, '').replace(/ from items to upload$/, ''));
}"""


def attach_knowledge_dialog(page):
    """The upload dialog. Prefer aria-label when present; fall back to file-input dialog (2026-12-16 UI)."""
    labeled = page.locator('[role=dialog][aria-label="Attach knowledge"]')
    if labeled.count():
        return labeled.first
    return page.locator('[role=dialog]').filter(has=page.locator('input[type=file]')).first


def chip_states(chips):
    """(shown, pending, errored) upload names from composer chips: {name, status}."""
    shown, pending, errored = set(), set(), set()
    for chip in chips:
        name, status = chip.get("name") or "", chip.get("status") or ""
        if not name:
            continue
        shown.add(name)
        if re.search(r"fail|error|unsupported|too large|could not", status, re.I):
            errored.add(name)
        elif not re.search(r"is finished processing", status, re.I):
            pending.add(name)
    return shown, pending, errored


def composer_chips(page):
    return page.evaluate(COMPOSER_FILES_JS)


def _click_or_dispatch(locator, timeout=15000):
    """Pointer click, falling back to a dispatched click when an overlay intercepts.

    After set_modes_off the launch-page centered container intercepts pointer events
    over the visible Attach item, so a plain click retries until the menu closes and
    times out (live probe 2026-12-23). A dispatched click reaches the handler without
    hit-testing - the same pattern select_bot uses for its Select button.
    """
    try:
        locator.click(timeout=timeout)
    except Exception:
        locator.dispatch_event("click", timeout=3000)


def open_attach_menu(page):
    """Click "Attach" in the composer menu, opening the menu first when needed.

    The menu item exists in the DOM even while its popover is closed (0x0 rect), so
    count() alone is not enough: a present-but-hidden item made click() time out
    (2026-12-23, every diff review). Gate on visibility instead. When the item is
    visible from the leftover modes panel, dispatch the click immediately: a pointer
    click there is intercepted by the launch centered container, and the retries let
    the hover-closed menu vanish before any fallback can run (live probe 2026-12-23).
    Only if that dispatch fails, normalize through the opener toggle path.
    """
    attach_item = page.get_by_role("button", name=re.compile(r"^\s*Attach\s*$"))
    if attach_item.count() and attach_item.first.is_visible():
        try:
            attach_item.first.dispatch_event("click", timeout=3000)
            page.wait_for_timeout(500)
            return attach_item
        except Exception:
            pass  # Panel closed under us; reopen through the opener below.
        attach_item = page.get_by_role("button", name=re.compile(r"^\s*Attach\s*$"))
    if not attach_item.count() or not attach_item.first.is_visible():
        _click_or_dispatch(page.locator('button[aria-label="Attach, modes and skills"]').first)
        page.wait_for_timeout(700)
        attach_item = page.get_by_role("button", name=re.compile(r"^\s*Attach\s*$"))
    _click_or_dispatch(attach_item.first)
    page.wait_for_timeout(500)
    return attach_item


def attach_files(page, manifest, staging):
    """Stage copies named by the manifest in the upload dialog, check the dialog lists exactly those, click
    Upload, then wait until every composer chip reads "finished processing" and nothing else is attached."""
    staging.mkdir(parents=True, exist_ok=True)
    paths = []
    for m in manifest:
        dest = staging / m["uploadName"]
        shutil.copyfile(m["path"], dest)
        paths.append(str(dest))
    names = [m["uploadName"] for m in manifest]
    dismiss_overlays(page)
    open_attach_menu(page)
    # Some builds open a submenu (Upload File / From Knowledge) before the knowledge dialog.
    upload_file = page.get_by_role("button", name=re.compile(r"^\s*Upload File\s*$"))
    if upload_file.count():
        try:
            upload_file.first.click(timeout=3000)
            page.wait_for_timeout(500)
        except Exception:
            pass
    dialog = attach_knowledge_dialog(page)
    dialog.wait_for(state="visible", timeout=15000)
    dialog.locator('input[type=file]').first.set_input_files(paths)
    page.wait_for_timeout(1500)
    staged = page.evaluate(STAGED_JS)
    status, problems = attachment_problems(manifest, staged)
    if status:
        dialog.get_by_role("button", name="Cancel", exact=True).click()
        return status, ["upload dialog: " + p for p in problems]
    dialog.get_by_role("button", name="Upload", exact=True).click()
    for _ in range(60):  # Up to ~90s for BoodleBox to finish processing the files.
        page.wait_for_timeout(1500)
        shown, pending, errored = chip_states(composer_chips(page))
        status, problems = attachment_problems(manifest, shown, pending, errored)
        if not status:
            return "", []
        if errored:
            break
    return status, problems


def submit_button(page):
    return page.locator('button[aria-label="Submit prompt"]:not([disabled]):visible').last


def type_and_submit(page, text):
    box = prompt_box(page)
    box.click()
    page.keyboard.insert_text(text)
    page.wait_for_timeout(800)
    try:
        submit_button(page).click(timeout=60000)
    except Exception as exc:
        return f"Submit prompt stayed disabled ({type(exc).__name__})"
    return ""


def bind_chat(page, token, wait_s=60):
    """The /c/<uuid> URL once the page has moved there and the sent message carries the token, else ''."""
    deadline = time.time() + wait_s
    while time.time() < deadline:
        page.wait_for_timeout(1500)
        if chat_id(page.url):
            sent = page.locator('div[role=log] article:not([data-id$="-response"])')
            if sent.count() and token in (sent.last.inner_text() or ""):
                return page.url.split("?")[0]
    return ""


READ_JS = """() => {
  const gen = [...document.querySelectorAll('button[aria-label="Stop generating"]')].some(b => b.offsetParent !== null);
  const submit = !!document.querySelector('button[aria-label="Submit prompt"]');
  const arts = [...document.querySelectorAll('div[role=log] article[data-id$="-response"]')];
  const a = arts.length ? arts[arts.length - 1] : null;
  if (!a) return {gen, submit, found: false};
  const head = a.querySelector('[data-kind]');
  const body = a.querySelector('.message-body') ||
               [...a.children].find(c => !c.hasAttribute('data-kind') && !c.querySelector('[data-kind]')) || a;
  // A reply is several blocks (text, a collapsible agent-activity <details>, more text and code). Every block
  // except the activity section is the reply (2026-12-15: reading only the first block missed the review).
  const parts = [...body.children].filter(c => c.tagName !== 'DETAILS');
  const within = sel => parts.flatMap(c => [...(c.matches(sel) ? [c] : []), ...c.querySelectorAll(sel)]);
  const pres = within('pre').map(p => p.innerText);
  const links = within('a[href]').map(x => ({text: (x.innerText || '').trim(), href: x.href}));
  const images = within('img').map(i => ({src: i.currentSrc || i.src, alt: i.alt || '',
                                          loaded: i.complete && i.naturalWidth > 0}));
  return {gen, submit, found: true, dataId: a.getAttribute('data-id'), header: head ? head.innerText : '',
          text: parts.map(c => c.innerText || '').join('\\n'), pres, links, images};
}"""


def read_reply(page, handle, timeout_s, terminal_check, after_ids=frozenset()):
    """Wait for a complete reply from `handle`. Returns (status, reply): status '' when complete."""
    deadline = time.time() + timeout_s
    last_text, stable_since, missing_since = None, time.time(), None
    reply = {}
    while time.time() < deadline:
        page.wait_for_timeout(2500)
        r = page.evaluate(READ_JS)
        now = time.time()
        if not r["gen"] and not r["submit"]:
            missing_since = missing_since or now
        else:
            missing_since = None
        if not r.get("found") or r.get("dataId") in after_ids:
            if missing_since and now - missing_since >= INDICATOR_GRACE_SECONDS:
                return "REPLY_INCOMPLETE", {"problem": "neither Stop generating nor Submit prompt is on the page"}
            continue
        reply = r
        if r["text"] != last_text:
            last_text, stable_since = r["text"], now
        shown = reply_handle(r["header"])
        if shown and shown != handle:
            return "BOT_UNCONFIRMED", {"problem": f"reply came from {shown}, not {handle}", **r}
        state = reply_state(r["gen"], r["submit"], now - stable_since, bool(terminal_check(r)),
                            (now - missing_since) if missing_since else 0)
        if state == "no-indicator":
            return "REPLY_INCOMPLETE", {"problem": "neither Stop generating nor Submit prompt is on the page", **r}
        if state == "complete":
            if not shown:
                return "BOT_UNCONFIRMED", {"problem": "the reply header shows no bot handle", **r}
            if is_refusal(r["text"]):
                return "BOODLE_REFUSED", r
            return "", r
    return "REPLY_TIMEOUT", reply


TERMINAL_CHECKS = {
    "none": lambda r: bool((r.get("text") or "").strip()),
    "sources": has_sources_section,
    "images": lambda r: bool(r.get("images")) and all(i.get("loaded") for i in r["images"]),
}


def save_reply(run, chat_url, handle, reply):
    folder = run.runtime / "replies"
    folder.mkdir(parents=True, exist_ok=True)
    md = folder / f"{run.attempt}.md"
    md.write_text(reply.get("text") or "", encoding="utf-8")
    citations = map_citations(reply.get("text") or "", reply.get("links") or [])
    meta = folder / f"{run.attempt}.json"
    meta.write_text(json.dumps({"attempt": run.attempt, "bot": handle, "chat": chat_url, "savedUtc": utc_now(),
                                "pres": reply.get("pres") or [], "links": reply.get("links") or [],
                                "images": reply.get("images") or [],
                                "sources": citations["sources"],
                                "citationsMapped": citations["citationsMapped"],
                                "unmappedCitations": citations["unmappedCitations"]}, indent=2), encoding="utf-8")
    return md, meta


# ---------------------------------------------------------------------------
# Modes
# ---------------------------------------------------------------------------

def mode_login(args, p):
    run = Run(args, "login")
    _, page = open_browser(run, p)
    if not is_boodle_url(page.url):
        goto_new_chat(page)
    log("WINDOW_OPEN sign in to BoodleBox in the session window if asked")
    if not wait_signed_in(page, args.auth_wait):
        run.state("AUTH_NEEDED", note=f"Not signed in after {args.auth_wait}s; the window stays open. Rerun login.")
        return 3
    run.state("LOGIN_DONE", note="Signed in. The session window stays open; session stop closes it.")
    return 0


def mode_session(args, p):
    run = Run(args, "session")
    action = args.action or "status"
    info = cr.session_info(args.runtime)
    if action == "status":
        if not info:
            run.state("NO_SESSION", note="No BoodleBox session. Start one with session start.")
            return 0
        tabs = [{"url": re.sub(r"[?#].*$", "", t.get("url") or "")} for t in (cr.cdp_json(info["port"], "list") or [])
                if t.get("type") == "page"]
        run.state("SESSION_LIVE" if info["healthy"] else "SESSION_STUCK", pid=info["pid"], port=info["port"],
                  startedUtc=info.get("startedUtc"), tabs=tabs)
        return 0
    if action == "stop":
        if not info:
            run.state("NO_SESSION", note="No BoodleBox session was running.")
            return 0
        if not cr.stop_session(p, args.runtime):
            run.state("SESSION_STOP_PENDING", pid=info["pid"], note="The session browser did not close; close it by hand.")
            return 7
        run.state("SESSION_STOPPED")
        return 0
    started, status, note = start_session(p, args.runtime, args.profile)
    if started is None:
        run.state(status, note=note)
        return 7
    run.state("SESSION_LIVE", pid=started["pid"], port=started["port"], startedUtc=started.get("startedUtc"), note=note)
    return 0


SNAPSHOT_JS = """() => ({
  title: document.title,
  picker: (document.querySelector('button[aria-label*="bot selection modal"]') || {getAttribute: () => ''}).getAttribute('aria-label') || '',
  modes: [...document.querySelectorAll('ul[aria-label="Active prompt modes"] li')].map(l => l.innerText.trim()),
  generating: !!document.querySelector('button[aria-label="Stop generating"]'),
  submit: !!document.querySelector('button[aria-label="Submit prompt"]'),
  responses: document.querySelectorAll('div[role=log] article[data-id$="-response"]').length
})"""


def mode_snapshot(args, p):
    """Read-only: URL, picker, active modes, generating state, reply count. Clicks nothing."""
    run = Run(args, "snapshot")
    info = cr.session_info(args.runtime)
    if not info or not info["healthy"]:
        run.state("NO_SESSION", note="Snapshots need a running session (session start).")
        return 3
    _, page = attach(p, info)
    snap = page.evaluate(SNAPSHOT_JS)
    run.state("SNAPSHOT", url=re.sub(r"[?#].*$", "", page.url), signedIn=signed_in(page), **snap)
    return 0


def write_submission(run, record):
    """The immutable submission manifest: written once, read-only, before anything is sent."""
    sub_dir = run.runtime / "submissions"
    sub_dir.mkdir(parents=True, exist_ok=True)
    sub_path = sub_dir / f"{run.attempt}.json"
    sub_path.write_text(json.dumps(record, indent=2), encoding="utf-8")
    try:
        os.chmod(sub_path, 0o444)  # Read-only: the manifest does not change after the send.
    except OSError:
        pass
    return sub_path


def read_submission(runtime, attempt_id):
    path = Path(runtime) / "submissions" / f"{attempt_id}.json"
    if not path.exists():
        return {}
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def send_in_new_chat(run, p, handle, message, manifest, sub_path, lane):
    """Steps 1-6 of the send sequence. Returns (exit_code, page, chat_url); exit_code is None once the chat is
    bound. Every early return has already written its state and ledger rows."""
    _, page = open_browser(run, p)
    goto_new_chat(page)
    dismiss_overlays(page)
    if not wait_signed_in(page, run.args.auth_wait):
        run.state("AUTH_NEEDED", note="BoodleBox is not signed in. Run boodle login, then rerun.")
        finish(run, p, False)
        return 3, page, ""
    # 1 new chat
    if not new_chat_confirmed(page):
        run.state("NEW_CHAT_UNCONFIRMED", url=page.url, note="The new-chat page did not show an empty prompt box.")
        finish(run, p, False)
        return 5, page, ""
    # 2 bot
    status, info = select_bot(page, handle)
    if status:
        run.state(status, bot=handle, **info, note=f"{handle} could not be selected and confirmed; nothing sent.")
        finish(run, p, False)
        return 5, page, ""
    log(f"BOT {handle} ({info['botName']})")
    # 3 modes
    problems, switches = set_modes_off(page)
    if problems:
        run.state("MODE_UNCONFIRMED", problems=problems, switches=switches, note="Modes not confirmed off; nothing sent.")
        finish(run, p, False)
        return 5, page, ""
    log("MODES off (" + ", ".join(MODE_NAMES) + ")")
    # 4 attachments
    if manifest:
        status, problems = attach_files(page, manifest, run.runtime / "staging" / run.attempt)
        if status:
            run.state(status, problems=problems, note="The composer does not match the manifest; nothing sent.")
            finish(run, p, False)
            return 6, page, ""
        log("ATTACHED " + ", ".join(m["uploadName"] for m in manifest))
    if (prompt_box(page).inner_text() or "").strip():
        run.state("NEW_CHAT_UNCONFIRMED", note="The prompt box was not empty before typing; nothing sent.")
        finish(run, p, False)
        return 5, page, ""
    # 5 submit
    run.ledger(phase="pre-send", lane=lane, bot=handle, submission=str(sub_path))
    problem = type_and_submit(page, message)
    if problem:
        run.state("SEND_BLOCKED", note=problem + "; nothing sent.")
        run.ledger(phase="not-sent", status="SEND_BLOCKED")
        finish(run, p, False)
        return 6, page, ""
    run.sent = True
    run.ledger(phase="sent", lane=lane, bot=handle)
    log("SENT")
    # 6 bind
    chat_url = bind_chat(page, reference_token(run.attempt))
    if not chat_url:
        run.state("POST_SEND_UNRESOLVED", stage="bind", note="Sent, but no chat carrying this attempt's token was "
                  "found. Not resent. Reconcile with step read-reply --attempt, or abandon.")
        run.ledger(phase="unresolved", status="POST_SEND_UNRESOLVED", stage="bind")
        finish(run, p, False)
        return 10, page, ""
    run.ledger(phase="bound", chat=chat_url)
    log("CHAT " + chat_url)
    return None, page, chat_url


def mode_ask(args, p):
    """One prompt to one bot, walking the confirmed send sequence."""
    run = Run(args, "ask")
    run.attempt = new_attempt_id()
    handle = normalize_handle(args.bot)
    text = Path(args.text_file).read_text(encoding="utf-8").strip()
    if not text:
        run.state("SEND_REFUSED", note="The --text-file is empty.")
        return 2
    try:
        manifest = file_manifest(args.file)
    except ValueError as exc:
        run.state("ATTACH_MISMATCH", note=str(exc))
        return 6
    token = reference_token(run.attempt)
    sub_path = write_submission(run, {
        "attempt": run.attempt, "project": args.project, "lane": args.lane, "bot": handle,
        "attachments": manifest, "textSha256": sha256_bytes(text.encode("utf-8")),
        "token": token, "createdUtc": utc_now()})
    code, page, chat_url = send_in_new_chat(run, p, handle, f"{text}\n\n({token})", manifest, sub_path, args.lane)
    if code is not None:
        return code
    # 7 reply
    return collect_reply(run, p, page, chat_url, handle, args)


def reply_failed(run, p, chat_url, status, reply):
    """A sent message whose reply could not be read as complete. Saves any partial text; never resends."""
    partial = ""
    if reply.get("text"):
        partial_path = run.runtime / "replies" / f"{run.attempt}.partial.md"
        partial_path.parent.mkdir(parents=True, exist_ok=True)
        partial_path.write_text(reply["text"], encoding="utf-8")
        partial = str(partial_path)
    final = "POST_SEND_UNRESOLVED" if status in ("REPLY_TIMEOUT", "REPLY_INCOMPLETE") else status
    run.state(final, stage="reply", replyStatus=status, chat=chat_url, partial=partial,
              problem=reply.get("problem", ""), note="Sent, but no complete reply was read. Not resent.")
    run.ledger(phase="unresolved" if final == "POST_SEND_UNRESOLVED" else "done", status=status, chat=chat_url)
    finish(run, p, False)
    return 10 if final == "POST_SEND_UNRESOLVED" else 4


def collect_reply(run, p, page, chat_url, handle, args):
    status, reply = read_reply(page, handle, args.timeout, TERMINAL_CHECKS[args.terminal])
    if status:
        return reply_failed(run, p, chat_url, status, reply)
    md, meta = save_reply(run, chat_url, handle, reply)
    citations = map_citations(reply.get("text") or "", reply.get("links") or [])
    run.state("REPLY_READY", chat=chat_url, bot=handle, replyFile=str(md), metaFile=str(meta),
              links=len(reply.get("links") or []), images=len(reply.get("images") or []),
              sources=len(citations["sources"]), citationsMapped=len(citations["citationsMapped"]),
              unmappedCitations=citations["unmappedCitations"])
    run.ledger(phase="done", status="REPLY_READY", chat=chat_url, replyFile=str(md))
    finish(run, p, True)
    return 0


# ---------------------------------------------------------------------------
# Review lane (Copilot fallback). Same pack document, fill-in form and checks as tools/copilot-review.
# ---------------------------------------------------------------------------

REVIEW_KINDS = ("diff", "plan")
# Non-blank characters allowed outside the review block. A diff review may show its working there; a plan
# review keeps the short limit ("Here is the review:").
OUTSIDE_TEXT_LIMIT = {"diff": 12000, "plan": 400}

CASES_FILE = "REVIEW-CASES.md"
MARK_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"  # No 0/O or 1/I/L: a mark must survive being retyped.
MARK_POSITIONS = (0.5, 0.92)
# Placeholder text of the diff form; any of it left in a reply means that part was not filled in.
CASE_PLACEHOLDER = (
    "<the question from REVIEW-CASES.md> | <inputs> | <values you worked out> | <file and function> | "
    "<holds, fails or can't tell>"
)
DIFF_PLACEHOLDERS = (
    "<approve | changes-requested | blocked>",
    "<the two check codes from the attachment, comma-separated, in order>",
    "<files you looked at, comma-separated>",
    "<severity> | <file and function>",
    "<what you checked, and how you worked it out>",
    "<files you would need",
)
# Lines Metra writes into a saved review. A reviewer's own copies are dropped first.
STAMP_FIELDS = ("reviewDepth", "readCheck", "caseCheck", "countsForGate")


def new_marks():
    """Two random page marks such as K7QX-92MD. Stored in the submission manifest, never in the prompt."""
    def one():
        chars = "".join(secrets.choice(MARK_ALPHABET) for _ in range(8))
        return f"{chars[:4]}-{chars[4:]}"
    first = one()
    second = one()
    while second == first:
        second = one()
    return [first, second]


def place_marks(document, marks):
    """The attachment text with one mark about halfway through and one near the end.

    A mark goes on the nearest file boundary when one is close by, else on the next line break, so it does not
    split a line of code. The window stays small: a wider one let the second mark drift to 78% (2026-12-30), which
    left the last fifth of the attachment unproven.
    """
    size = len(document)
    edges = [m.start() for m in re.finditer(r"\n(?=### )", document)]
    spots = []
    for share in MARK_POSITIONS:
        want = int(size * share)
        near = min(edges, key=lambda e: abs(e - want), default=None)
        if near is not None and abs(near - want) <= size * 0.04 and near not in spots:
            spots.append(near)
        else:
            at = document.find("\n", want)
            spots.append(at if at >= 0 else size)
    out = document
    for spot, mark in sorted(zip(spots, marks), reverse=True):
        out = out[:spot] + f"\n\nCHECK CODE: {mark}\n" + out[spot:]
    return out


def pack_case_texts(text):
    """{case number: question text} from the pack's REVIEW-CASES.md section, in order; {} when the pack has none.

    Raises ValueError when the file is in the pack but no numbered case can be read from it, so a changed list
    format cannot quietly turn the case check off.
    """
    m = re.search(rf"(?m)^### (?:\S*/)?{re.escape(CASES_FILE)}(?: \[[^\]\n]*\])?[ \t]*$", text or "")
    if not m:
        return {}
    rest = text[m.end():]
    stop = re.search(r"(?m)^(?:### |===== END )", rest)
    section = rest[:stop.start()] if stop else rest
    if re.search(r"(?m)^deleted file mode ", section):
        return {}
    found = {}
    for n, body in re.findall(r"(?m)^[+ ]?(\d{1,3})\.[ \t]+(\S[^\r\n]*)", section):
        num = int(n)
        if num not in found:
            found[num] = body.strip()
    if not found:
        raise ValueError(f"{CASES_FILE} is in the pack but has no numbered cases (lines starting '1. ')")
    return found


def pack_cases(text):
    """Numbers of the cases in the pack's REVIEW-CASES.md section, in order; [] when the pack has none."""
    return list(pack_case_texts(text).keys())


OUTCOME_RE = re.compile(r"\b(holds?|fails?|can(?:no|')?t tell|cannot tell)\b", re.I)
FILE_RE = re.compile(r"[\w+\-]\.[A-Za-z]\w*")
CASE_STOPWORDS = frozenset({
    "the", "and", "for", "are", "its", "that", "this", "with", "from", "into", "then", "than", "when", "what",
    "which", "does", "not", "any", "can", "has", "have", "been", "there", "their", "they", "them", "you", "your",
})


def _stem_word(word):
    """Light suffix stripping so restated questions match across word forms (closes/closing, cancellation/cancel)."""
    w = word
    for suffix in ("ation", "ations", "tion", "ing", "edly", "ed", "es", "s"):
        if len(w) > len(suffix) + 2 and w.endswith(suffix):
            w = w[: -len(suffix)]
            break
    if len(w) > 3 and w[-1] == w[-2]:
        w = w[:-1]
    return w


def _case_words(text):
    return {_stem_word(w) for w in re.findall(r"[a-z0-9]{3,}", (text or "").lower()) if w not in CASE_STOPWORDS}


def case_matches_question(opening, question):
    """True when the start of a case entry restates the case's own question rather than answering something else."""
    q_words = _case_words(question)
    if not q_words:
        return True
    need = min(len(q_words), max(2, (len(q_words) * 3 + 9) // 10))
    return len(q_words & _case_words(opening)) >= need


def parse_case_answers(review, cases, case_texts=None):
    """{case number: 'holds' | 'fails' | "can't tell"} for the cases answered in the ### Cases section.

    An answer needs an outcome, some working, and (unless it is can't tell) a named file or function. When
    case_texts is given, the entry must also start by restating its own question. Form text copied back, a bare
    "Case 3: holds", an off-topic entry, and a missing entry are all left out, which makes the case not answered.
    """
    m = re.search(r"(?m)^### Cases\s*$", review or "")
    if not m:
        return {}
    section = review[m.end():]
    stop = re.search(r"(?m)^(?:#{1,3} |NEEDS_SOURCE:)", section)
    section = (section[:stop.start()] if stop else section).replace("\u2019", "'")
    worded = re.compile(r"(?im)^[ \t>|*_-]*case[ \t]*#?(\d{1,3})\b")
    numbered = re.compile(r"(?m)^[ \t>|*_-]*(\d{1,3})(?:\.(?=\s)|[ \t]*\||\))")
    starts = list(worded.finditer(section)) or list(numbered.finditer(section))
    answers = {}
    for i, start in enumerate(starts):
        number = int(start.group(1))
        block = section[start.end():starts[i + 1].start() if i + 1 < len(starts) else len(section)]
        if number not in cases or number in answers or re.search(r"<(?:the question|inputs|values you|file and|holds, )", block):
            continue
        fields = [f.strip() for f in block.strip().strip("|").split("|")]
        question = (case_texts or {}).get(number)
        if question:
            opening = fields[0] if len(fields) >= 2 and len(fields[0]) >= 10 else block[:240]
            if not case_matches_question(opening, question):
                continue
        hits = OUTCOME_RE.findall(fields[-1]) or OUTCOME_RE.findall(block)
        if not hits:
            continue
        word = hits[-1].lower()
        outcome = "holds" if word.startswith("hold") else "fails" if word.startswith("fail") else "can't tell"
        working = re.sub(r"[\s|*_:.-]+", "", OUTCOME_RE.sub("", block))
        if outcome != "can't tell" and (len(working) < 25 or not FILE_RE.search(block)):
            continue
        answers[number] = outcome
    return answers


def read_check(review, marks):
    """True when the reply's pageMarks line gives exactly the marks as comma-separated tokens.

    Each token is normalized to letters and digits only, so a dropped hyphen or backticks still match, but one
    concatenated token, a duplicate, or an extra token does not. No marks on record never passes.
    """
    def norm(token):
        return re.sub(r"[^A-Z0-9]", "", token.upper())
    given = [norm(t) for t in re.split(r"[,;]", cr.field(review, "pageMarks")) if norm(t)]
    want = [norm(m) for m in marks]
    return bool(want) and len(set(want)) == len(want) and sorted(given) == sorted(want)


def review_checks(review, marks, cases, proven=None, case_texts=None):
    """What Metra could establish about a diff review. status '' means it may be imported. Round 2 passes
    proven=True: only round 1 is asked for the page marks, and round 2 runs only when they were right.

    REVIEW_NOT_PROVEN_READ  a page mark is missing or wrong
    REVIEW_INCOMPLETE       a numbered case was skipped or answered a different question
    REVIEW_UNSETTLED        an approval with a case that fails or can't be told
    """
    answers = parse_case_answers(review, cases, case_texts=case_texts)
    skipped = [n for n in cases if n not in answers]
    fails = [n for n in cases if answers.get(n) == "fails"]
    unsure = [n for n in cases if answers.get(n) == "can't tell"]
    proven = read_check(review, marks) if proven is None else proven
    approves = cr.field(review, "verdict").lower() in ("approve", "pass")

    def listed(numbers):
        return ", ".join(str(n) for n in numbers)

    status, problems = "", []
    if approves and (fails or unsure):
        status = "REVIEW_UNSETTLED"
        if fails:
            problems.append(f"approves, but says case {listed(fails)} fails")
        if unsure:
            problems.append(f"approves, but can't tell on case {listed(unsure)}")
    if skipped:
        status = "REVIEW_INCOMPLETE"
        problems.insert(0, f"case {listed(skipped)} skipped or answered a different question ({len(cases) - len(skipped)} of {len(cases)} answered)")
    if not proven:
        status = "REVIEW_NOT_PROVEN_READ"
        problems.insert(0, "not proven read: the page marks in the attachment were missing or wrong")
    return {"status": status, "problems": problems, "readCheck": "passed" if proven else "not proven",
            "casesExpected": len(cases), "casesAnswered": len(answers), "casesSkipped": skipped,
            "casesFail": fails, "casesCantTell": unsure, "reviewDepth": "" if status else "L1",
            "countsForGate": not status}


def stamp_review(review, checks):
    """The review with Metra's own check lines after the verdict. Lines the reviewer wrote for those fields go."""
    own = re.compile(r"^\W*(?:" + "|".join(STAMP_FIELDS) + r")\W*:", re.I)
    lines = [ln for ln in review.split("\n") if not own.match(ln)]
    case_text = "no numbered cases" if not checks["casesExpected"] else (
        f"{checks['casesAnswered']} of {checks['casesExpected']} answered; {len(checks['casesFail'])} fail; "
        f"{len(checks['casesCantTell'])} can't tell")
    stamp = ([f"reviewDepth: {checks['reviewDepth']}"] if checks["reviewDepth"] else []) + [
        f"readCheck: {checks['readCheck']}", f"caseCheck: {case_text}",
        f"countsForGate: {'yes' if checks['countsForGate'] else 'no'}"]
    at = next((i for i, ln in enumerate(lines) if re.match(r"^\W*verdict\W*:", ln, re.I)), 0)
    return "\n".join(lines[:at + 1] + stamp + lines[at + 1:])


def save_checked_review(path, review, checks, sub):
    """Save a diff review plus <file>.checks.json, which ties Metra's checks to these exact bytes. The importer
    trusts that record, not the check lines in the text, which anyone could type."""
    path.write_text(stamp_review(review, checks), encoding="utf-8")
    record = {k: v for k, v in checks.items() if k != "problems"}
    record.update(contentHash=sub["hash"], bot=sub["bot"], sha256=sha256_bytes(path.read_bytes()), createdUtc=utc_now())
    Path(f"{path}.checks.json").write_text(json.dumps(record, indent=2), encoding="utf-8")


def resolve_needs(review, allowed, max_files):
    """(paths round 2 may send, names it cannot). A bare file name counts when exactly one allowed file has it:
    a reviewer cannot know the folder of a file it has not seen."""
    m = re.search(r"NEEDS_SOURCE:\s*(.*)", review or "")
    picked, unknown = [], []
    for token in (m.group(1).split(",") if m else []):
        name = token.strip().strip("`*. ").replace("\\", "/")
        if not name or name.upper() == "NONE":
            continue
        hits = [a for a in allowed if a.lower() == name.lower()] or \
               [a for a in allowed if a.lower().rsplit("/", 1)[-1] == name.lower().rsplit("/", 1)[-1]]
        if len(hits) == 1 and hits[0] not in picked:
            picked.append(hits[0])
        elif len(hits) != 1:
            unknown.append(name)
    return picked[:max_files], unknown + picked[max_files:]


def diff_review_prompt(project, content_hash, handle, round_no=1, sources=(), cases=(), can_send=True):
    """BoodleBox's code-review request: problems first, then the numbered cases. Worded as a friendly question,
    since rules aimed at the model can read as prompt injection to content filters (2026-12-09)."""
    lines = ["```markdown", f"## {review_heading('diff', project)}", f"reviewer: BoodleBox {handle}",
             "reviewType: diff", f"project: {project}", f"contentHash: {content_hash}",
             "verdict: <approve | changes-requested | blocked>"]
    if round_no == 1:
        lines.append("pageMarks: <the two check codes from the attachment, comma-separated, in order>")
    lines += ["evidenceInspected: <files you looked at, comma-separated>", "", "### Findings",
              "- <severity> | <file and function> | <what goes wrong, and the input that triggers it>"]
    if cases:
        lines += ["", "### Cases", *[f"Case {n} | {CASE_PLACEHOLDER}" for n in cases]]
    lines += ["", "### Verified", "- <what you checked, and how you worked it out>", "",
              "NEEDS_SOURCE: <files you would need to settle a case or a finding, or NONE>", "```"]
    form = "\n".join(lines)
    if round_no != 1:
        intro = (f"Thanks! Here are the full current versions of {', '.join(sources)}. Could you update your review "
                 f"of the {project} change with them" + (", going through every case again" if cases else "") + "?")
        return f"{intro}\n\nThe same form works well, in a markdown code block:\n\n{form}"
    parts = [f"Hi! Could you help me find the problems in this {project} code change (reference "
             f"{content_hash[:12]})? The attachment has the diff plus its review notes.",
             "I'm most interested in what would go wrong for someone using it: the file and function, the input that "
             "triggers it, and what happens. If you find nothing, that's fine too. I'd just like to see how you got there."]
    if cases:
        parts.append(f"{CASES_FILE} in the attachment has {len(cases)} numbered cases. Could you work through each one? "
                     f"Please start each entry by restating its question from {CASES_FILE}, then show the inputs, the "
                     "values you worked out, and the file and function, and end with \"holds\" if the code gets it "
                     "right, \"fails\" if it doesn't, or \"can't tell\".")
    parts.append("If you can't settle something because the code isn't in the attachment, please name the file there "
                 "and on the NEEDS_SOURCE line" + (", and I'll send it over." if can_send else "."))
    parts.append("The attachment also has two check codes hidden in it, one about halfway through and one near the "
                 "end. Each is on its own line starting with CHECK CODE:, and each code is eight letters or digits "
                 "with a dash in the middle. They aren't part of the code. Could you copy both codes, just as they are "
                 "written, into the pageMarks line of the form?")
    parts.append("This form in a markdown code block would be perfect. Feel free to use as much room as you need:")
    return "\n\n".join(parts) + "\n\n" + form


def review_heading(kind, project):
    return f"{project} External Review" if kind == "diff" else f"{project} Plan Review"


def review_end(kind):
    return "NEEDS_SOURCE:" if kind == "diff" else cr.PLAN_END


def review_prompt(kind, project, content_hash, canary, handle, round_no=1, sources=(), cases=(), can_send=True):
    """The request for one review. Diffs use BoodleBox's own form; plans use Copilot's with this bot named.
    Page marks are not a parameter here on purpose: the prompt must never be able to show them."""
    if kind == "diff":
        return diff_review_prompt(project, content_hash, handle, round_no, sources, cases, can_send)
    return cr.plan_prompt(project, content_hash, canary).replace("reviewer: Microsoft 365 Copilot",
                                                                 f"reviewer: BoodleBox {handle}")


def end_line_present(reply, end_prefix):
    """Terminal check: some line of the reply starts with the form's closing line."""
    for block in [*(reply.get("pres") or []), reply.get("text") or ""]:
        for line in block.splitlines():
            if line.strip().strip("`*").strip().upper().startswith(end_prefix.upper()):
                return True
    return False


def outside_text_chars(text, pres):
    """Non-blank characters of the reply outside its code blocks (Coach tips and the like)."""
    rest = text or ""
    for block in pres or []:
        if block:
            rest = rest.replace(block, "", 1)
    return len(re.sub(r"\s+", "", rest))


def check_review(reply, kind, project, content_hash, canary=None):
    """(review, problems): the review block extracted from a reply and the reasons it is not Valid ([] = Valid)."""
    heading = review_heading(kind, project)
    end = review_end(kind)
    pres = reply.get("pres") or []
    source = next((b for b in reversed(pres) if heading in b), "") or (reply.get("text") or "")
    review = cr.extract_review(source, heading)
    if review:
        review = cr.trim_at_end(review, end)
    if review and kind == "diff":  # extract_review restores the shared headings; Cases is only used here.
        review = re.sub(r"(?m)^[ \t]*\**Cases\**:?[ \t]*$", "### Cases", review)
    sections = ("Verified", "Findings") if kind == "diff" else ("Verified", "Findings", "Questions")
    hash_field = "contentHash" if kind == "diff" else "planHash"
    problems = cr.review_problems(review, hash_field, content_hash, sections, end, canary)
    if review and kind == "diff" and not any("placeholders" in p for p in problems):
        left = [ph for ph in DIFF_PLACEHOLDERS if ph in review]
        if left:
            problems.append("form placeholders left unfilled: " + "; ".join(left))
    outside = outside_text_chars(reply.get("text") or "", pres)
    if outside > OUTSIDE_TEXT_LIMIT[kind]:
        problems.append(f"{outside} characters of text outside the review block")
    return review, problems


def stage_round2_sources(needs, repo_root, folder):
    """Copy the requested files (already in the outbound-checked allowed list) for round 2; paths must stay
    inside the repository root. Returns (staged paths, repository-relative names)."""
    root = Path(repo_root).resolve()
    if folder.exists():
        shutil.rmtree(folder)
    folder.mkdir(parents=True)
    staged, names = [], []
    for rel in needs:
        src = (root / rel).resolve()
        try:
            src.relative_to(root)
        except ValueError:
            continue
        if not src.is_file():
            continue
        target = folder / src.name
        if target.exists():
            target = folder / rel.replace("/", "__")
        shutil.copyfile(src, target)
        staged.append(target)
        names.append(rel)
    return staged, names


def review_state(run, p, status, sub, chat_url, acceptance, code, success=False, **extra):
    run.state(status, lane="review", kind=sub["kind"], bot=sub["bot"], chat=chat_url, submission=sub["path"],
              acceptance=acceptance, **{sub["hashField"]: sub["hash"]}, **extra)
    run.ledger(phase="done", status=status, chat=chat_url, **({"reviewFile": extra["reviewFile"]}
                                                              if extra.get("reviewFile") else {}))
    finish(run, p, success)
    return code


def finish_review(run, p, page, chat_url, sub, args, allow_round2=True):
    """Step 7 for a review: read the reply, check it, run round 2 when asked, and record the acceptance states.

    Sent and Complete are reached here; Valid means the review passed the same checks as a Copilot review;
    Accepted is set later by inspect review import, never by the driver."""
    handle, kind, project = sub["bot"], sub["kind"], sub["project"]
    end = review_end(kind)
    status, reply = read_reply(page, handle, args.timeout, lambda r: end_line_present(r, end))
    if status:
        return reply_failed(run, p, chat_url, status, reply)
    save_reply(run, chat_url, handle, reply)
    acceptance = {"sent": True, "complete": True, "valid": False, "accepted": False}
    diff = kind == "diff"
    # A diff is held to its page marks and cases below; only plans quote the attachment's last line.
    review, problems = check_review(reply, kind, project, sub["hash"], None if diff else sub.get("canary"))
    if problems:
        return review_state(run, p, "REVIEW_INVALID", sub, chat_url, acceptance, 4, problems=problems,
                            note="The reply is complete but is not a valid review; nothing to import.")
    final, rounds, sources, unsent = review, 1, [], []
    marks, cases = sub.get("marks") or [], sub.get("cases") or []
    case_texts = {int(k): v for k, v in (sub.get("caseTexts") or {}).items()}
    checks = review_checks(review, marks, cases, case_texts=case_texts) if diff else None
    allowed = sub.get("allowed") or []
    needs = []
    if diff and allow_round2 and checks["status"] in ("", "REVIEW_UNSETTLED"):
        # An unread attachment or skipped cases will not be fixed by more files.
        needs, unsent = resolve_needs(review, allowed, int(sub.get("maxFiles") or 0))
    if needs and sub.get("repoRoot"):
        staged, sources = stage_round2_sources(needs, sub["repoRoot"], run.runtime / "staging" / run.attempt / "round2")
        if staged:
            round1 = run.runtime / "replies" / f"{run.attempt}-round1-review.md"
            save_checked_review(round1, review, checks, sub)
            log("ROUND2 " + ", ".join(sources))
            problems = []
            try:
                manifest2 = file_manifest([str(s) for s in staged])
            except ValueError as exc:
                manifest2, problems = [], [f"round 2 files: {exc}"]
            if not problems:
                status, attach_problems = attach_files(page, manifest2, run.runtime / "staging" / run.attempt / "up2")
                if status:
                    problems = ["round 2 attachments: " + "; ".join(attach_problems)]
            if not problems:
                problem = type_and_submit(page, review_prompt(kind, project, sub["hash"], "", handle, 2, sources, cases))
                if problem:
                    problems = ["round 2 message did not send: " + problem]
            if not problems:
                status, reply2 = read_reply(page, handle, args.timeout, lambda r: end_line_present(r, end),
                                            after_ids=frozenset({reply.get("dataId")}))
                if status:
                    problems = [f"round 2 reply: {status}"]
                else:
                    review2, problems = check_review(reply2, kind, project, sub["hash"])
                    if not problems:
                        problems = cr.round2_source_problems(review2, sources)
                    if not problems:
                        final, rounds = review2, 2
            if problems:
                acceptance["valid"] = True  # Round 1 is valid; round 2 needs the operator.
                return review_state(run, p, "ROUND2_NEEDS_ATTENTION", sub, chat_url, acceptance, 4,
                                    problems=problems, sourceFiles=sources, round1ReviewFile=str(round1),
                                    round1Verdict=cr.field(review, "verdict").lower(),
                                    note=("Round 2 did not produce a usable review; the chat stays open. Import "
                                          f"round 1 on purpose with inspect review import -Path {round1}."))
    out = run.runtime / "replies" / f"{run.attempt}-review.md"
    extra = {"verdict": cr.field(final, "verdict").lower(), "reviewFile": str(out), "rounds": rounds,
             "sourceFiles": sources}
    if diff:
        if rounds == 2:  # Round 1 proved the attachment was read; the cases are judged on the final answer.
            checks = review_checks(final, marks, cases, proven=True, case_texts=case_texts)
        if checks["status"] and unsent:
            checks["problems"].append("asked for files Metra did not send: " + ", ".join(unsent))
        save_checked_review(out, final, checks, sub)
        extra.update(checks={k: v for k, v in checks.items() if k not in ("status", "problems")}, unsentSources=unsent)
    else:
        out.write_text(final, encoding="utf-8")
    if diff and checks["status"]:
        return review_state(run, p, checks["status"], sub, chat_url, acceptance, 4, problems=checks["problems"],
                            note="Saved for reading, but it does not count as a review for the gate and is not "
                                 "imported.", **extra)
    acceptance["valid"] = True
    return review_state(run, p, "REVIEW_READY", sub, chat_url, acceptance, 0, success=True, **extra)


def mode_review(args, p):
    """Send a review pack (diff or plan) to one bot and check the reply as Copilot's lane would."""
    run = Run(args, "review")
    run.attempt = new_attempt_id()
    handle = normalize_handle(args.bot)
    pack_files = [Path(f) for f in args.pack_file]
    missing = [str(f) for f in pack_files if not f.is_file()]
    if missing:
        run.state("PACK_INCOMPLETE", missing=missing, note="Pack files are missing; nothing sent.")
        return 2
    allowed = []
    if args.allowed_json:
        allowed = json.loads(Path(args.allowed_json).read_text(encoding="utf-8-sig"))
    single, canary = cr.build_single_file(args.project, pack_files, args.hash, run.runtime / "packs", args.kind)
    marks, cases, case_texts = [], [], {}
    if args.kind == "diff":
        document = single.read_text(encoding="utf-8")
        try:
            case_texts = pack_case_texts(document)
            cases = list(case_texts.keys())
        except ValueError as exc:
            run.state("PACK_INCOMPLETE", note=f"{exc}; nothing sent.")
            return 2
        marks = new_marks()
        single.write_text(place_marks(document, marks), encoding="utf-8")
    try:
        manifest = file_manifest([str(single)])
    except ValueError as exc:
        run.state("ATTACH_MISMATCH", note=str(exc))
        return 6
    token = reference_token(run.attempt)
    text = review_prompt(args.kind, args.project, args.hash, canary, handle, cases=cases,
                         can_send=args.max_files > 0)
    gate = ({"branch": args.gate_branch, "head": args.gate_head} if args.kind == "diff"
            else {"planPath": args.plan_path})
    record = {"attempt": run.attempt, "project": args.project, "lane": "review", "kind": args.kind, "bot": handle,
              "hashField": "contentHash" if args.kind == "diff" else "planHash", "hash": args.hash, "gate": gate,
              "packFile": str(single), "packSha256": sha256_bytes(single.read_bytes()), "canary": canary,
              "marks": marks, "cases": cases, "caseTexts": {str(k): v for k, v in case_texts.items()},
              "attachments": manifest, "allowed": allowed,
              "maxFiles": args.max_files, "repoRoot": args.repo_root,
              "trigger": args.trigger, "copilotChat": args.copilot_chat, "token": token,
              "textSha256": sha256_bytes(text.encode("utf-8")), "createdUtc": utc_now()}
    sub_path = write_submission(run, record)
    record["path"] = str(sub_path)
    code, page, chat_url = send_in_new_chat(run, p, handle, f"{text}\n\n({token})", manifest, sub_path, "review")
    if code is not None:
        return code
    return finish_review(run, p, page, chat_url, record, args)


def attempt_record(runtime, attempt_id):
    ledger = Path(runtime) / LEDGER_NAME
    lines = ledger.read_text(encoding="utf-8").splitlines() if ledger.exists() else []
    rows = attempt_rows(lines, attempt_id)
    merged = {}
    for r in rows:
        merged.update({k: v for k, v in r.items() if v not in (None, "")})
    return merged, rows


def mode_step(args, p):
    """step read-reply --attempt ID: read (never resend) the reply of an unresolved attempt."""
    run = Run(args, "step")
    run.attempt = args.attempt
    record, rows = attempt_record(args.runtime, args.attempt)
    if not rows:
        run.state("STEP_REFUSED", note=f"No ledger rows for attempt {args.attempt}.")
        return 2
    if any(r.get("phase") in ("done", "abandoned") for r in rows):
        run.state("STEP_REFUSED", note=f"Attempt {args.attempt} is already closed.")
        return 2
    chat_url = record.get("chat") or ""
    if not chat_id(chat_url):
        run.state("STEP_REFUSED", note="The attempt never bound to a chat; open it by hand from the BoodleBox chat "
                  "list, or abandon it.")
        return 2
    sub = read_submission(args.runtime, args.attempt)
    if sub.get("lane") == "review":
        # Read (never resend) a review attempt and check it as a review; round 2 is not started from here.
        args.kind = sub.get("kind") or "diff"
        args.project = sub.get("project") or args.project
        run = Run(args, "review")
        run.attempt = args.attempt
        sub["path"] = str(Path(args.runtime) / "submissions" / f"{args.attempt}.json")
    _, page = open_browser(run, p)
    page.goto(chat_url, wait_until="domcontentloaded", timeout=60000)
    page.wait_for_timeout(3000)
    if sub.get("lane") == "review":
        return finish_review(run, p, page, chat_url, sub, args, allow_round2=False)
    return collect_reply(run, p, page, chat_url, record.get("bot") or normalize_handle(args.bot), args)


def mode_abandon(args, p):
    run = Run(args, "abandon")
    run.attempt = args.attempt
    _, rows = attempt_record(args.runtime, args.attempt)
    if not rows:
        run.state("STEP_REFUSED", note=f"No ledger rows for attempt {args.attempt}.")
        return 2
    run.ledger(phase="abandoned", status="ABANDONED")
    run.state("ABANDONED", note="Closed by the operator; the BoodleBox chat (if any) is left as it is.")
    return 0


def mode_delete_chat(args, p):
    """Delete one BoodleBox chat after import eligibility. Confirms gone before recording DELETED."""
    run = Run(args, "delete-chat")
    url = normalize_chat_url(args.chat_url or args.url or "")
    cid = chat_id(url)
    expect_hash = (args.expect_hash or args.hash or "").strip().lower()
    if not cid or not is_boodle_url(url):
        run.state("DELETE_FAILED", note="delete-chat needs a BoodleBox /c/<uuid> URL.",
                  chat=url or "")
        run.ledger(phase="delete", chat=url, status="DELETE_FAILED", reason="missing or invalid chat URL",
                   contentHash=expect_hash or None)
        return 2
    if not expect_hash or not re.fullmatch(r"[0-9a-f]{64}", expect_hash):
        run.state("DELETE_FAILED", note="delete-chat needs --expect-hash (64-char hex) bound to the import.",
                  chat=url)
        run.ledger(phase="delete", chat=url, status="DELETE_FAILED", reason="missing expect-hash")
        return 2

    context, page = open_browser(run, p)
    try:
        page.goto(url, wait_until="domcontentloaded", timeout=60000)
        page.wait_for_timeout(2500)
        dismiss_overlays(page)
        if not chat_link_present(page, cid) and chat_id(page.url or "") != cid:
            page.goto(NEW_CHAT_URL, wait_until="domcontentloaded", timeout=60000)
            page.wait_for_timeout(2000)
        if not chat_link_present(page, cid):
            run.state("DELETED", chat=url, contentHash=expect_hash,
                      note="Chat already absent; recorded as deleted (idempotent).")
            run.ledger(phase="delete", chat=url, status="DELETED", contentHash=expect_hash,
                       reason="already absent")
            finish(run, p, success=True)
            return 0
        if expect_hash:
            try:
                body = page.locator("body").inner_text() or ""
            except Exception:
                body = ""
            if body and expect_hash[:12] not in body and expect_hash not in body:
                log("DELETE_HASH_SOFT_MISS body did not show expect-hash prefix; continuing with URL identity")

        # Prefer the chat page itself so Toggle chat actions menu is available.
        if chat_id(page.url or "") != cid:
            page.goto(url, wait_until="domcontentloaded", timeout=60000)
            page.wait_for_timeout(2000)
            dismiss_overlays(page)

        clicked, note = try_delete_chat_ui(page, cid)
        if not clicked:
            run.state("DELETE_FAILED", chat=url, contentHash=expect_hash,
                      note=note or "Delete UI did not run")
            run.ledger(phase="delete", chat=url, status="DELETE_FAILED", contentHash=expect_hash,
                       reason=note or "ui")
            finish(run, p, success=False)
            return 6
        if not confirm_chat_gone(page, cid, url):
            run.state("DELETE_FAILED", chat=url, contentHash=expect_hash,
                      note="Delete clicked but chat still appears in the list.")
            run.ledger(phase="delete", chat=url, status="DELETE_FAILED", contentHash=expect_hash,
                       reason="still present")
            finish(run, p, success=False)
            return 6
        run.state("DELETED", chat=url, contentHash=expect_hash)
        run.ledger(phase="delete", chat=url, status="DELETED", contentHash=expect_hash)
        finish(run, p, success=True)
        return 0
    except Exception as exc:
        run.state("DELETE_FAILED", chat=url, contentHash=expect_hash,
                  note=f"{type(exc).__name__}: {exc}")
        run.ledger(phase="delete", chat=url, status="DELETE_FAILED", contentHash=expect_hash,
                   reason=type(exc).__name__)
        finish(run, p, success=False)
        return 9


def parse_args(argv):
    default_runtime = Path(os.environ.get("METRA_BOODLEBOX_RUNTIME") or (Path.home() / "AppData/Local/Metra/boodlebox"))
    ap = argparse.ArgumentParser(description="Metra BoodleBox driver")
    ap.add_argument("mode", choices=["login", "session", "snapshot", "ask", "review", "step", "abandon",
                                     "delete-chat"])
    ap.add_argument("action", nargs="?", default="", help="session: start|stop|status; step: read-reply")
    ap.add_argument("--project", default="Metra")
    ap.add_argument("--lane", default="ask", help="ask: lane label for state and ledger (review, research, media)")
    ap.add_argument("--bot", default="")
    ap.add_argument("--text-file", default="")
    ap.add_argument("--file", action="append", default=[])
    ap.add_argument("--terminal", choices=sorted(TERMINAL_CHECKS), default="none",
                    help="what a finished reply must contain: text (none), links (sources), loaded images")
    ap.add_argument("--attempt", default="")
    ap.add_argument("--kind", choices=REVIEW_KINDS, default="diff", help="review: diff or plan")
    ap.add_argument("--hash", default="", help="review: the pack contentHash (diff) or planHash (plan)")
    ap.add_argument("--expect-hash", default="",
                    help="delete-chat: sha256 bound to the imported review (contentHash)")
    ap.add_argument("--chat-url", default="", help="delete-chat: BoodleBox /c/<uuid> URL")
    ap.add_argument("--url", default="", help="delete-chat: alias for --chat-url")
    ap.add_argument("--pack-file", action="append", default=[], help="review: pack file(s), concatenated in order")
    ap.add_argument("--allowed-json", default="", help="review: JSON list of files round 2 may send")
    ap.add_argument("--repo-root", default="", help="review: repository root for round 2 files")
    ap.add_argument("--max-files", type=int, default=5, help="review: round 2 file cap")
    ap.add_argument("--gate-branch", default="", help="review diff: branch under review")
    ap.add_argument("--gate-head", default="", help="review diff: HEAD commit under review")
    ap.add_argument("--plan-path", default="", help="review plan: the plan file under review")
    ap.add_argument("--trigger", default="", help="review: Copilot status that triggered a fallback, if any")
    ap.add_argument("--copilot-chat", default="", help="review: the Copilot chat of the failed run, if any")
    ap.add_argument("--runtime", default=str(default_runtime))
    ap.add_argument("--profile", default="")
    ap.add_argument("--timeout", type=int, default=900, help="seconds to wait for the reply")
    ap.add_argument("--auth-wait", type=int, default=180, help="seconds to wait for sign-in")
    ap.add_argument("--evidence-reader", action="append", default=[],
                    help="DOMAIN\\account (besides you, SYSTEM, Administrators) allowed to read the evidence folder")
    args = ap.parse_args(argv)
    if not args.profile:
        args.profile = str(Path(args.runtime) / "profile")
    env_readers = [r.strip() for r in (os.environ.get("METRA_BOODLEBOX_EVIDENCE_READERS") or "").split(";")]
    args.evidence_reader = [r for r in [*args.evidence_reader, *env_readers] if r]
    if args.mode == "review":
        if not re.fullmatch(r"[0-9a-f]{64}", args.hash or ""):
            ap.error("review needs --hash (64 lowercase hex characters)")
        if not args.pack_file:
            ap.error("review needs --pack-file")
        if args.kind == "diff" and not (args.gate_branch and re.fullmatch(r"[0-9a-f]{40}", args.gate_head or "")):
            ap.error("review --kind diff needs --gate-branch and a 40-character --gate-head")
        if args.kind == "plan" and not args.plan_path:
            ap.error("review --kind plan needs --plan-path")
    if args.mode in ("ask", "review"):
        if args.mode == "ask" and not args.text_file:
            ap.error("ask needs --text-file")
        try:
            normalize_handle(args.bot)
        except ValueError as exc:
            ap.error(str(exc))
    if args.mode == "session" and args.action not in ("", "start", "stop", "status"):
        ap.error("session takes start, stop, or status")
    if args.mode == "step" and args.action != "read-reply":
        ap.error("step takes read-reply")
    if args.mode in ("step", "abandon") and not re.fullmatch(r"\d{8}T\d{6}Z-[0-9a-f]{6}", args.attempt or ""):
        ap.error("--attempt must be an attempt ID like 20261212T213000Z-a1b2c3")
    if args.mode == "delete-chat":
        if not (args.chat_url or args.url):
            ap.error("delete-chat needs --chat-url (or --url)")
        expect = (args.expect_hash or args.hash or "")
        if not re.fullmatch(r"[0-9a-f]{64}", expect):
            ap.error("delete-chat needs --expect-hash (64-character lowercase hex sha256)")
    return args


def needs_lock(args):
    if args.mode == "snapshot":
        return False
    if args.mode == "session":
        return args.action in ("start", "stop")
    return True


MODES = {"login": mode_login, "session": mode_session, "snapshot": mode_snapshot, "ask": mode_ask,
         "review": mode_review, "step": mode_step, "abandon": mode_abandon, "delete-chat": mode_delete_chat}


def main(argv=None):
    args = parse_args(sys.argv[1:] if argv is None else argv)
    EVIDENCE_READERS[:] = args.evidence_reader
    runtime = Path(args.runtime)
    label = run_label(args, args.mode)
    state_path = runtime / f"{label}.state.json"
    if inside_git_tree(runtime):
        log("STATE RUNTIME_IN_REPO")
        log("RESULT " + json.dumps({"exitCode": 2, "status": "RUNTIME_IN_REPO",
                                    "note": f"The runtime folder {runtime} is inside a git working tree; refusing."}))
        return 2
    lock = None
    p = cr.LazyPlaywright()
    code = 9
    try:
        if needs_lock(args):
            lock = cr.acquire_lock(runtime, args.project, args.mode if not args.action else f"{args.mode} {args.action}")
            prune_runtime(runtime)
        try:
            code = MODES[args.mode](args, p)
        except Exception as exc:
            evidence = save_evidence(runtime, label, CURRENT["page"], "driver-error")
            try:
                exc.evidence = evidence
            except AttributeError:
                pass
            raise
        finally:
            p.stop()
    except cr.Busy as exc:
        log(f"STATE BUSY {exc}")
        log("RESULT " + json.dumps({"exitCode": 8, "project": args.project, "mode": args.mode, "status": "BUSY",
                                    "note": f"Another BoodleBox driver run is active: {exc}. Wait for it."}))
        return 8
    except Exception as exc:
        first = str(exc).splitlines()[0][:300] if str(exc) else ""
        run = CURRENT.get("run")
        sent = bool(run and run.sent)
        status = "POST_SEND_UNRESOLVED" if sent else "DRIVER_ERROR"
        code = 10 if sent else 9
        runtime.mkdir(parents=True, exist_ok=True)
        state_path.write_text(json.dumps({"project": args.project, "mode": args.mode, "status": status,
                                          "updatedUtc": utc_now(), "note": f"{type(exc).__name__}: {first}",
                                          **({"attempt": run.attempt, "stage": "driver-error"} if sent else {}),
                                          **getattr(exc, "evidence", {})}, indent=2), encoding="utf-8")
        if sent:
            run.ledger(phase="unresolved", status=status, stage="driver-error")
        log(f"STATE {status} {type(exc).__name__}: {first}")
    finally:
        cr.release_lock(lock)
    result = json.loads(state_path.read_text(encoding="utf-8")) if state_path.exists() else {}
    log("RESULT " + json.dumps({"exitCode": code, **result}))
    return code


if __name__ == "__main__":
    sys.exit(main())
