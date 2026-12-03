"""Tests for agent-grade rich --guard-help / agy-accounts --help / -h output."""
import importlib.machinery
import importlib.util
import pathlib
import re
import subprocess

import pytest

REPO = pathlib.Path(__file__).resolve().parent.parent
AGY_GUARD = REPO / "agy-guard"
_LOADER = importlib.machinery.SourceFileLoader("agy_accounts_mod", str(REPO / "agy-accounts"))
_SPEC = importlib.util.spec_from_loader("agy_accounts_mod", _LOADER)
assert _SPEC is not None
agy_accounts = importlib.util.module_from_spec(_SPEC)
_LOADER.exec_module(agy_accounts)

ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")
BOX_RE = re.compile(r"[╭╰│├└]")


def test_agy_guard_help_variants():
    for flag in ("--guard-help", "--gh", "--guard-help-full"):
        res = subprocess.run([str(AGY_GUARD), flag], capture_output=True, text=True, check=False)
        assert res.returncode == 0, res.stderr
        markers = ["NAME\n", "\nUSAGE\n", "\nWORKFLOWS (COMMON USER STORIES)\n", "\nCOMMANDS\n", "\nCONTRACT & GOTCHAS\n", "Exit codes:"]
        pos = [res.stdout.index(m) for m in markers]
        assert pos == sorted(pos)
        assert not ANSI_RE.search(res.stdout)
        assert not BOX_RE.search(res.stdout)

    compact = subprocess.run([str(AGY_GUARD), "--guard-help-compact"], capture_output=True, text=True, check=False)
    assert compact.returncode == 0
    assert "Tip: pass --guard-help-full" in compact.stdout


@pytest.mark.parametrize(
    "argv",
    [
        ["-h"],
        ["--help"],
        ["--help-full"],
        ["--help-compact"],
        ["--help", "--compact"],
        ["-h", "--concise"],
        ["--help", "--full"],
        ["list", "-h"],
    ],
)
def test_agy_accounts_help_variants(argv, capsys):
    with pytest.raises(SystemExit) as exc:
        agy_accounts.main(argv)
    assert exc.value.code == 0
    out = capsys.readouterr().out
    assert out.strip()
    if "--help-full" in argv or "--full" in argv:
        markers = ["NAME\n", "\nUSAGE\n", "\nWORKFLOWS (COMMON USER STORIES)\n", "\nCOMMANDS\n", "\nCONTRACT & GOTCHAS\n", "Exit codes:"]
        pos = [out.index(m) for m in markers]
        assert pos == sorted(pos)
        assert not ANSI_RE.search(out)
        assert not BOX_RE.search(out)
    if "--help-compact" in argv or "--compact" in argv or "--concise" in argv:
        assert "Tip: pass --help-full" in out
