"""Offline tests for cursor_build.py: key map, permissions, dry run. Never calls the Cursor agent.

  python -m pytest tools/cursor-build/test_cursor_build.py -q
"""
import ctypes
import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

import cursor_build as cb


def _map(tmp_path, text):
    p = tmp_path / "map.conf"
    p.write_text(text, encoding="utf-8")
    return p


def test_key_map_case_insensitive_and_comments(tmp_path):
    p = _map(tmp_path, "# c\nWayside = personal  # odd stop\nAcme-Thing=work\n\n")
    assert cb.key_kind("wayside", p) == "personal"
    assert cb.key_kind("acme-thing", p) == "work"


@pytest.mark.skipif(not hasattr(ctypes, "windll"), reason="DPAPI is Windows-only")
def test_metra_key_store_round_trip_and_work_has_no_env_fallback(tmp_path, monkeypatch):
    monkeypatch.setattr(cb, "METRA_KEY_DIR", tmp_path)
    monkeypatch.setattr(cb, "PERSONAL_KEY_FILE", tmp_path / "absent.txt")
    monkeypatch.setenv("CURSOR_API_KEY", "env-key-must-not-be-used")
    with pytest.raises(cb.Stop) as e:
        cb.load_key("work")
    assert e.value.code == 5
    enc = subprocess.run(
        ["powershell", "-NoProfile", "-Command",
         "ConvertFrom-SecureString (ConvertTo-SecureString 'test-work-key' -AsPlainText -Force)"],
        capture_output=True, text=True, check=True,
        env={k: v for k, v in os.environ.items() if k.upper() != "PSMODULEPATH"}).stdout.strip()
    (tmp_path / "work.dpapi").write_text(enc, encoding="utf-8")
    assert cb.load_key("work") == "test-work-key"


@pytest.mark.skipif(not hasattr(ctypes, "windll"), reason="DPAPI is Windows-only")
@pytest.mark.skipif(shutil.which("pwsh") is None, reason="pwsh 7 required for Save-MetraAiKey")
def test_save_metra_ai_key_file_is_readable_by_cursor_build(tmp_path, monkeypatch):
    # End to end: the exact file Save-MetraAiKey writes (what `keys set` stores) must
    # decrypt through cursor_build.read_metra_key, not just raw ConvertFrom-SecureString.
    # Save-MetraAiKey is module-internal, so invoke it in the Metra module session state.
    monkeypatch.setattr(cb, "METRA_KEY_DIR", tmp_path)
    monkeypatch.setattr(cb, "PERSONAL_KEY_FILE", tmp_path / "absent.txt")
    repo_root = Path(__file__).resolve().parents[2]
    module = (repo_root / "scripts" / "Metra.psd1").as_posix().replace("'", "''")
    directory = tmp_path.as_posix().replace("'", "''")
    script = (
        f"Import-Module '{module}' -Force; "
        "& (Get-Module Metra) { "
        f"Save-MetraAiKey -Root 'work' -Directory '{directory}' "
        "-Secure (ConvertTo-SecureString 'test-work-key' -AsPlainText -Force) }"
    )
    subprocess.run(
        ["pwsh", "-NoProfile", "-Command", script],
        capture_output=True, text=True, check=True,
        env={k: v for k, v in os.environ.items() if k.upper() != "PSMODULEPATH"})
    assert (tmp_path / "work.dpapi").is_file()
    assert cb.load_key("work") == "test-work-key"


def test_unmapped_project_stops(tmp_path):
    p = _map(tmp_path, "Wayside = personal\n")
    with pytest.raises(cb.Stop) as e:
        cb.key_kind("Other", p)
    assert e.value.code == 5


def test_two_keys_default_to_first_and_single_refuses_other_key(tmp_path):
    p = _map(tmp_path, "BrowseKit = work, personal\nWayside = personal\n")
    assert cb.key_kind("BrowseKit", p) == "work"
    assert cb.key_kind("BrowseKit", p, requested="personal") == "personal"
    assert cb.key_kind("Wayside", p, requested="personal") == "personal"
    with pytest.raises(cb.Stop):
        cb.key_kind("Wayside", p, requested="work")


def test_bad_kind_stops(tmp_path):
    with pytest.raises(cb.Stop):
        cb.read_key_map(_map(tmp_path, "Wayside = both\n"))
    with pytest.raises(cb.Stop):
        cb.read_key_map(_map(tmp_path, "Wayside = work, work\n"))


def test_default_permissions_allow_write_all_but_deny_git_and_keys():
    perms = cb.builder_permissions({})["permissions"]
    assert "Write(**)" in perms["allow"]
    for d in ("Shell(git)", "Shell(ssh)", "Shell(scp)", "Shell(curl)", "Shell(wrangler)", "Shell(npx)",
              "Read(**/.env*)", "Read(**/.keys/**)", "Write(.cursor/**)"):
        assert d in perms["deny"]


def test_project_writes_replace_write_all():
    perms = cb.builder_permissions({"allow": ["Write(src/**)", "Shell(dotnet)"], "deny": ["Write(src/gen/**)"]})
    allow, deny = perms["permissions"]["allow"], perms["permissions"]["deny"]
    assert "Write(**)" not in allow and "Write(src/**)" in allow and "Shell(dotnet)" in allow
    assert "Write(src/gen/**)" in deny and "Shell(git)" in deny


def test_normalize_build_dir_rejects_traversal():
    assert cb.normalize_build_dir("handoff/build") == "handoff/build"
    assert cb.normalize_build_dir(r"handoff\build") == "handoff/build"
    with pytest.raises(cb.Stop) as e:
        cb.normalize_build_dir("../escape")
    assert e.value.code == 3
    with pytest.raises(cb.Stop):
        cb.normalize_build_dir("handoff/../../escape")
    with pytest.raises(cb.Stop):
        cb.normalize_build_dir(r"C:\abs\path")


def test_resolve_project_stays_under_root(tmp_path, monkeypatch):
    root = tmp_path / "Projects"
    demo = root / "Demo"
    demo.mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(demo)], check=True)
    monkeypatch.setattr(cb, "DEFAULT_ROOT", root)
    assert cb.resolve_project("Demo") == demo.resolve()
    with pytest.raises(cb.Stop):
        cb.resolve_project(str(tmp_path / "outside"))


def test_brief_and_worktree_containment(tmp_path, monkeypatch):
    root = tmp_path / "Projects"
    demo = root / "Demo"
    demo.mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(demo)], check=True)
    monkeypatch.setattr(cb, "DEFAULT_ROOT", root)
    project = cb.resolve_project("Demo")
    inside = demo / "handoff" / "x.md"
    inside.parent.mkdir(parents=True)
    inside.write_text("ok", encoding="utf-8")
    assert cb.assert_path_in_project(inside, project, "--brief") == inside.resolve()
    with pytest.raises(cb.Stop):
        cb.assert_path_in_project(tmp_path / "secret.env", project, "--brief")
    sibling = root / "Demo-build"
    assert cb.assert_worktree_allowed(sibling, project) == sibling.resolve()
    with pytest.raises(cb.Stop):
        cb.assert_worktree_allowed(tmp_path / "elsewhere", project)


def test_dry_run_prints_no_key_and_writes_nothing(tmp_path, monkeypatch, capsys):
    repo = tmp_path / "Demo"
    repo.mkdir()
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    monkeypatch.setattr(cb, "KEY_MAP", _map(tmp_path, "Demo = work\n"))
    monkeypatch.setattr(cb, "DEFAULT_ROOT", tmp_path)
    monkeypatch.setenv("CURSOR_API_KEY", "sk-test-not-a-real-key")
    assert cb.main(["Demo", "001", "--dry-run"]) == 0
    out = capsys.readouterr().out
    assert "key       work:" in out and "[present]" in out
    assert "sk-test-not-a-real-key" not in out
    assert not (tmp_path / "Demo-build").exists()
    json.loads(out[out.index("{"):])  # the permissions block is valid JSON
