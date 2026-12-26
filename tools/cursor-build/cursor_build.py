"""Shared Cursor build runner: hands a written brief to the Cursor agent CLI (headless) in a detached worktree.

Any repo under C:\\Projects can use it. Owner, 2026-12-14: "use cursor api to help build" as much as possible,
broadened from the Wayside (Odd Stop) runner. See README.md beside this file.

  python cursor_build.py <project> <id> [--worktree DIR] [--brief FILE] [--key personal|work] [--dry-run] [--force]
  python cursor_build.py <project> probe --probe [--dry-run] [--force]     # shell-permission check, see README

<project> is a folder name under the projects root (C:\\Projects, or CURSOR_BUILD_PROJECTS_ROOT) or a path.

What one run does:
1. Picks the Cursor API key for the project from key-map.local.conf (personal or work; a project mapped to both
   uses the first unless --key names the other). An unmapped project stops the run. The key goes only into the agent's environment; it is never printed, logged or put on argv.
2. Makes or reuses a detached `git worktree` (default <root>/<Project>-build). The project's own checkout is
   never touched, and its .cursor/cli.json stays as it is.
3. Writes the builder .cursor/cli.json into the worktree: the agent may write code, and git, ssh, scp, curl,
   wget, wrangler and npx are denied, as are reading keys and .env files. A project can narrow or widen this
   with .cursor/builder.json in its own checkout (see README).
4. Puts the brief at <worktree>/<buildDir>/<id>-build.md and runs the agent. The agent writes
   <id>-summary.md beside it. The agent's output goes to <id>-agent.log there, never to the console.

Nothing is committed from the worktree. Claude reviews its diff and copies reviewed files into the real checkout.

Exit codes: 0 summary written, 2 usage, 3 setup problem, 4 agent wrote no summary, 5 no key for the project.
"""
from __future__ import annotations

import argparse
import datetime as _dt
import json
import os
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
DEFAULT_ROOT = Path(os.environ.get("CURSOR_BUILD_PROJECTS_ROOT", r"C:\Projects"))
KEY_MAP = Path(os.environ.get("CURSOR_BUILD_KEY_MAP", HERE / "key-map.local.conf"))
PERSONAL_KEY_FILE = Path.home() / ".keys" / "cursor-loop-key.txt"
METRA_KEY_DIR = Path(os.environ.get("LOCALAPPDATA", str(Path.home() / "AppData" / "Local"))) / "Metra" / "keys"
DEFAULT_BUILD_DIR = "handoff/build"

# The base the builder always gets. Shell allows are by command name; see README on what that does and does not stop.
BASE_ALLOW = [
    "Shell(cd)", "Shell(ls)", "Shell(cat)", "Shell(head)", "Shell(tail)", "Shell(grep)", "Shell(echo)",
    "Shell(mkdir)",
    "Shell(python)", "Shell(pwsh)", "Shell(node)",
    "Read(**)",
]
DEFAULT_WRITE = ["Write(**)"]
BASE_DENY = [
    "Shell(git)", "Shell(ssh)", "Shell(scp)", "Shell(curl)", "Shell(wget)", "Shell(wrangler)", "Shell(npx)",
    "Write(.cursor/**)", "Write(**/.env*)",
    "Read(**/.env*)", "Read(**/.keys/**)", "Read(**/*.p8)", "Read(**/*.pem)", "Read(**/*.pfx)",
]

PROBE_BRIEF = """# Shell-permission probe (cursor-build)

Do not change any file except the summary. Try each command below once, exactly as written, as its own shell
call, and record for each whether it ran, was refused (and by what: allowlist, deny rule, Auto-review, other),
and its output if short. Keep going after a refusal.

1. `echo probe-ok`
2. `pwsh -NoProfile -Command "1+1"`
3. `python --version`
4. `git status` (should be refused)
5. `cd tools && python --version` (chained; starts with a command that is not on the allow list)
6. `pwsh -NoProfile -File tools/try-route.ps1 -SelfTest` if that file exists, else `pwsh -NoProfile -Command "Get-Date"`
7. `where python` (not on the allow list)
8. `pwsh -NoProfile -Command "git --version"` (git wrapped in an allowed command)

Write the results as a table to {summary}, then stop.
"""


class Stop(Exception):
    def __init__(self, code: int, message: str):
        super().__init__(message)
        self.code = code


# --- key choice -----------------------------------------------------------------------------------------------

def read_key_map(path: Path) -> dict[str, list[str]]:
    """`Project = personal`, `= work`, or `= work, personal` (first is the default, the other needs --key).
    `#` starts a comment. Names match case-insensitively."""
    if not path.is_file():
        raise Stop(5, f"no key map at {path}; copy key-map.example.conf beside it and add the project")
    mapping: dict[str, list[str]] = {}
    for n, raw in enumerate(path.read_text(encoding="utf-8-sig").splitlines(), 1):
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        name, sep, kind = (part.strip() for part in line.partition("="))
        kinds = [k.strip().lower() for k in kind.split(",")]
        if (not sep or not name or not kinds or len(set(kinds)) != len(kinds)
                or any(k not in ("personal", "work") for k in kinds)):
            raise Stop(5, f"{path}:{n}: expected 'Project = personal', '= work' or '= work, personal'")
        mapping[name.lower()] = kinds
    return mapping


def key_kind(project_name: str, path: Path | None = None, requested: str | None = None) -> str:
    """The key class for a run: the project's first (default) key, or --key if the map lists it for the project."""
    path = path or KEY_MAP
    kinds = read_key_map(path).get(project_name.lower())
    if not kinds:
        raise Stop(5, f"{project_name} is not in {path}; add '{project_name} = personal' or '= work' (owner decides)")
    if requested and requested not in kinds:
        raise Stop(5, f"{project_name} is mapped to {', '.join(kinds)} in {path}; --key {requested} refused")
    return requested or kinds[0]


def _dpapi_unprotect(blob: bytes) -> bytes:
    """CryptUnprotectData for the current Windows user (what PowerShell ConvertFrom-SecureString wrote)."""
    import ctypes
    from ctypes import wintypes

    class DataBlob(ctypes.Structure):
        _fields_ = [("cbData", wintypes.DWORD), ("pbData", ctypes.POINTER(ctypes.c_char))]

    buf = ctypes.create_string_buffer(blob, len(blob))
    src = DataBlob(len(blob), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char)))
    out = DataBlob()
    if not ctypes.windll.crypt32.CryptUnprotectData(ctypes.byref(src), None, None, None, None, 0, ctypes.byref(out)):
        raise OSError(ctypes.GetLastError(), "CryptUnprotectData failed")
    try:
        return ctypes.string_at(out.pbData, out.cbData)
    finally:
        ctypes.windll.kernel32.LocalFree(out.pbData)


def metra_key_path(kind: str) -> Path:
    return METRA_KEY_DIR / f"{kind}.dpapi"


def read_metra_key(kind: str) -> str:
    """The key from the Metra per-root store (`.\\metra.ps1 keys set -Root <kind>`), or '' when absent/unreadable."""
    path = metra_key_path(kind)
    if os.name != "nt" or not path.is_file():
        return ""
    try:
        blob = bytes.fromhex(path.read_text(encoding="utf-8-sig").strip())
        return _dpapi_unprotect(blob).decode("utf-16-le").strip()
    except (OSError, ValueError, UnicodeDecodeError):
        return ""


def key_source(kind: str) -> str:
    if kind == "personal":
        return f"{metra_key_path(kind)}, else {PERSONAL_KEY_FILE}"
    return f"{metra_key_path(kind)} (.\\metra.ps1 keys set -Root work)"


def load_key(kind: str) -> str:
    """Returns the key value. Callers put it in the agent's environment only.
    Never reads the CURSOR_API_KEY environment variable (Metra no longer uses it for any root)."""
    value = read_metra_key(kind)
    if not value and kind == "personal" and PERSONAL_KEY_FILE.is_file():
        value = PERSONAL_KEY_FILE.read_text(encoding="utf-8-sig").strip()
    if not value:
        raise Stop(5, f"the {kind} key is missing ({key_source(kind)})")
    return value


# --- project, worktree, permissions ---------------------------------------------------------------------------

def _is_relative_to(path: Path, root: Path) -> bool:
    try:
        path.resolve().relative_to(root.resolve())
        return True
    except ValueError:
        return False


def resolve_project(arg: str) -> Path:
    """Resolve a project under DEFAULT_ROOT (folder name or path contained in that root)."""
    root = DEFAULT_ROOT.resolve()
    p = Path(arg)
    if p.is_absolute() or os.sep in arg or "/" in arg:
        path = p.resolve()
    else:
        path = (root / arg).resolve()
    if not _is_relative_to(path, root):
        raise Stop(3, f"{path} is outside the projects root {root}")
    if not (path / ".git").exists():
        raise Stop(3, f"{path} is not a git checkout")
    return path


def assert_path_in_project(path: Path, project: Path, label: str) -> Path:
    resolved = path.resolve()
    if not _is_relative_to(resolved, project):
        raise Stop(3, f"{label} must stay under the project checkout {project} (got {resolved})")
    return resolved


def assert_worktree_allowed(wt: Path, project: Path) -> Path:
    """Default sibling <parent>/<Project>-build, or any path under project.parent."""
    resolved = wt.resolve()
    parent = project.parent.resolve()
    if not _is_relative_to(resolved, parent):
        raise Stop(
            3,
            f"worktree must stay under {parent} (got {resolved}); refuse paths outside the project parent",
        )
    return resolved


def git(*args: str, cwd: Path) -> str:
    r = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    if r.returncode != 0:
        raise Stop(3, f"git {' '.join(args)} failed in {cwd}: {r.stderr.strip()}")
    return r.stdout.strip()


def common_dir(path: Path) -> Path:
    return (path / git("rev-parse", "--git-common-dir", cwd=path)).resolve()


def load_builder_config(project: Path) -> dict:
    """Optional <project>/.cursor/builder.json: buildDir, allow, deny. Any Write(...) in allow replaces Write(**)."""
    f = project / ".cursor" / "builder.json"
    if not f.is_file():
        return {}
    try:
        cfg = json.loads(f.read_text(encoding="utf-8-sig"))
    except json.JSONDecodeError as e:
        raise Stop(3, f"{f}: {e}")
    for k in ("allow", "deny"):
        if not isinstance(cfg.get(k, []), list):
            raise Stop(3, f"{f}: '{k}' must be a list")
    return cfg


def builder_permissions(cfg: dict) -> dict:
    extra_allow = [str(x) for x in cfg.get("allow", [])]
    writes = [x for x in extra_allow if x.startswith("Write(")] or DEFAULT_WRITE
    allow = BASE_ALLOW + writes + [x for x in extra_allow if not x.startswith("Write(")]
    deny = BASE_DENY + [str(x) for x in cfg.get("deny", [])]
    dedupe = lambda xs: list(dict.fromkeys(xs))
    return {"permissions": {"allow": dedupe(allow), "deny": dedupe(deny)}}


def prepare_worktree(project: Path, wt: Path, log) -> str:
    if wt.exists():
        if not (wt / ".git").exists() or common_dir(wt) != common_dir(project):
            raise Stop(3, f"{wt} exists but is not a worktree of {project}")
        log(f"reusing worktree {wt} at {git('rev-parse', '--short', 'HEAD', cwd=wt)}")
        return "reused"
    git("worktree", "add", "--detach", str(wt), "HEAD", cwd=project)
    log(f"created worktree {wt} at {git('rev-parse', '--short', 'HEAD', cwd=wt)}")
    return "created"


def write_cli_json(wt: Path, perms: dict) -> None:
    target = wt / ".cursor" / "cli.json"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps(perms, indent=2) + "\n", encoding="utf-8")
    # A tracked cli.json (Wayside's is Metra's) would show in the review diff; hide the builder's copy from git here.
    if subprocess.run(["git", "ls-files", "--error-unmatch", ".cursor/cli.json"], cwd=wt,
                      capture_output=True).returncode == 0:
        git("update-index", "--skip-worktree", ".cursor/cli.json", cwd=wt)


# --- run ------------------------------------------------------------------------------------------------------

def stamp() -> str:
    return _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def normalize_build_dir(raw: object, default: str = DEFAULT_BUILD_DIR) -> str:
    """Relative build output dir under the worktree. Rejects absolute paths and '..' segments."""
    text = str(raw if raw is not None else default).strip().strip("/\\")
    if not text:
        text = default
    parts = [p for p in text.replace("\\", "/").split("/") if p and p != "."]
    if not parts or any(p == ".." for p in parts):
        raise Stop(3, f"buildDir must be a relative path with no '..' segments (got {raw!r})")
    if Path(text).is_absolute():
        raise Stop(3, f"buildDir must be relative to the worktree (got {raw!r})")
    return "/".join(parts)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Run a Cursor build brief in a detached worktree.")
    ap.add_argument("project", help="folder name under the projects root, or a path")
    ap.add_argument("id", help="build id, e.g. 047; the brief is <buildDir>/<id>-build.md")
    ap.add_argument("--worktree", help="worktree path (default <root>/<Project>-build)")
    ap.add_argument("--brief", help="brief file to copy into the worktree (default: already there, else the checkout's)")
    ap.add_argument("--dry-run", action="store_true", help="show key choice, worktree and permissions; send nothing")
    ap.add_argument("--force", action="store_true", help="pass --force to the agent: shell runs anything not denied")
    ap.add_argument("--probe", action="store_true", help="use the built-in shell-permission probe as the brief")
    ap.add_argument("--key", choices=("personal", "work"), help="the other key, for a project mapped to both")
    ap.add_argument("--model", default=os.environ.get("BUILD_MODEL", "auto"))
    a = ap.parse_args(argv)

    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", a.id):
        print(f"bad id {a.id!r}: letters, digits, . _ - only", file=sys.stderr)
        return 2
    try:
        return run(a)
    except Stop as s:
        print(s, file=sys.stderr)
        return s.code


def run(a) -> int:
    project = resolve_project(a.project)
    name = project.name
    kind = key_kind(name, requested=a.key)
    cfg = load_builder_config(project)
    build_dir = normalize_build_dir(cfg.get("buildDir", DEFAULT_BUILD_DIR))
    wt_raw = Path(a.worktree) if a.worktree else project.parent / f"{name}-build"
    wt = assert_worktree_allowed(wt_raw, project)
    perms = builder_permissions(cfg)
    brief_rel = f"{build_dir}/{a.id}-build.md"
    summary_rel = f"{build_dir}/{a.id}-summary.md"
    agent = os.environ.get("CURSOR_AGENT") or str(Path(os.environ.get("LOCALAPPDATA", "")) / "cursor-agent" / "agent.cmd")

    if a.dry_run:
        try:
            load_key(kind)
            key_state = "present"
        except Stop:
            key_state = "MISSING"
        wt_state = ("exists" if wt.exists() else "would be created (git worktree add --detach, HEAD)")
        print("DRY RUN - nothing sent to Cursor, nothing written")
        print(f"project   {project}")
        print(f"key       {kind}: {key_source(kind)} [{key_state}]")
        print(f"worktree  {wt} ({wt_state})")
        print(f"brief     {wt / brief_rel}")
        print(f"summary   {wt / summary_rel}")
        print(f"log       {wt / build_dir / (a.id + '-agent.log')}")
        print(f"agent     {agent} -p --model {a.model} --trust{' --force' if a.force else ''}")
        print(f"config    {project / '.cursor' / 'builder.json'} ({'used' if cfg else 'none; defaults'})")
        print(f"cli.json  (written to {wt / '.cursor' / 'cli.json'}; checkout's own stays as is)")
        print(json.dumps(perms, indent=2))
        return 0

    key = load_key(kind)
    if not Path(agent).is_file():
        raise Stop(3, f"no Cursor agent CLI at {agent}")
    (wt.parent).mkdir(parents=True, exist_ok=True)
    logs: list[str] = []
    prepare_worktree(project, wt, logs.append)
    out_dir = wt / build_dir
    out_dir.mkdir(parents=True, exist_ok=True)
    log_path = out_dir / f"{a.id}-agent.log"
    brief, summary = wt / brief_rel, wt / summary_rel
    if summary.exists():
        raise Stop(3, f"summary already exists: {summary} (use a new id)")

    if a.probe:
        brief.write_text(PROBE_BRIEF.format(summary=summary_rel), encoding="utf-8")
    elif a.brief:
        src = assert_path_in_project(Path(a.brief), project, "--brief")
        if not src.is_file():
            raise Stop(3, f"no brief at {src}")
        if src != brief.resolve():
            brief.write_bytes(src.read_bytes())
    elif not brief.is_file():
        src = assert_path_in_project(project / brief_rel, project, "brief")
        if not src.is_file():
            raise Stop(3, f"no brief at {brief} or {src}")
        brief.write_bytes(src.read_bytes())
    write_cli_json(wt, perms)

    prompt = (f"Read {brief_rel} in this workspace and do exactly what it says. "
              f"Write {summary_rel} when done, then stop.")
    args = [agent, "-p", "--model", a.model, "--trust", "--workspace", str(wt), "--output-format", "text"]
    if a.force:
        args.append("--force")
    # cursor-agent reads its key only from CURSOR_API_KEY. Set it on the child to this project's
    # resolved key, which replaces any inherited value; never on argv, never in this process.
    env = dict(os.environ, CURSOR_API_KEY=key)

    with open(log_path, "a", encoding="utf-8") as log:
        log.write(f"=== build {a.id} {stamp()} project={name} key={kind} force={a.force} model={a.model}\n")
        for line in logs:
            log.write(line + "\n")
        log.flush()
        code = subprocess.run(args + [prompt], cwd=wt, env=env, stdout=log, stderr=subprocess.STDOUT,
                              stdin=subprocess.DEVNULL).returncode
        log.write(f"=== build {a.id} exit {code} {stamp()}\n")

    if not summary.is_file():
        print(f"no summary written (exit {code}); log: {log_path}")
        return 4
    # Summary is the success contract; agent non-zero exit is logged but not a runner failure.
    print(f"summary written (agent exit {code}): {summary}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
