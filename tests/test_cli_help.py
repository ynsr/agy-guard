"""Tests for agent-grade rich --guard-help / agy-accounts --help / -h output."""
import importlib.machinery
import importlib.util
import json
import os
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
        assert len(res.stdout.splitlines()) <= 120
        assert len(res.stdout) <= 12000
        markers = ["NAME:", "USAGE:", "WORKFLOWS", "COMMANDS", "CONTRACT & GOTCHAS", "Exit codes:"]
        pos = [res.stdout.index(m) for m in markers]
        assert pos == sorted(pos)
        assert "Exit codes: 0 success" in res.stdout
        assert not ANSI_RE.search(res.stdout)
        assert not BOX_RE.search(res.stdout)

    compact = subprocess.run([str(AGY_GUARD), "--guard-help-compact"], capture_output=True, text=True, check=False)
    assert compact.returncode == 0
    assert "Tip: pass --guard-help-full" in compact.stdout

    help_json = subprocess.run([str(AGY_GUARD), "--guard-help-json"], capture_output=True, text=True, check=False)
    assert help_json.returncode == 0, help_json.stderr
    assert not ANSI_RE.search(help_json.stdout)
    data = json.loads(help_json.stdout)
    assert data["name"] == "agy-guard"
    assert data["exit_codes"]["0"] == "success"
    assert "--guard-help-json" in data["help_flags"]
    assert len(data["commands"]) >= 7


def test_agy_guard_one_block_per_command():
    src = AGY_GUARD.read_text()
    # Extract wrapper-owned subcommand dispatch arms (exclude --guard-* flags and -- pass-through)
    dispatch_block = src.rsplit('  case "$cmd" in\n', 1)[1].split("  esac", 1)[0]
    expected_cmds = []
    for line in dispatch_block.splitlines():
        m = re.match(r"^\s*([a-z0-9|_-]+)\)\s+", line)
        if not m:
            continue
        arms = m.group(1).split("|")
        for arm in arms:
            if not arm.startswith("--") and arm not in ("guard-help", "guard-version"):
                expected_cmds.append(arm)

    res = subprocess.run([str(AGY_GUARD), "--guard-help-full"], capture_output=True, text=True, check=False)
    assert res.returncode == 0, res.stderr
    commands_section = res.stdout.split("\nCOMMANDS\n", 1)[1].split("\n\nCONTRACT & GOTCHAS", 1)[0]
    header_lines = [ln for ln in commands_section.splitlines() if re.match(r"^  \S", ln)]
    for ln in header_lines:
        head = ln.split(" [", 1)[0].strip()
        assert "/" not in head, f"merged command block forbidden: {ln}"

    listed_cmds = [ln.split(" [", 1)[0].strip() for ln in header_lines]
    assert listed_cmds == expected_cmds

    help_json = subprocess.run([str(AGY_GUARD), "--guard-help-json"], capture_output=True, text=True, check=False)
    assert help_json.returncode == 0
    json_cmds = [c["name"] for c in json.loads(help_json.stdout)["commands"]]
    assert json_cmds == expected_cmds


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
    ],
)
def test_agy_accounts_help_variants(argv, capsys):
    with pytest.raises(SystemExit) as exc:
        agy_accounts.main(argv)
    assert exc.value.code == 0
    out = capsys.readouterr().out
    assert out.strip()
    if "--help-full" in argv or "--full" in argv:
        assert len(out.splitlines()) <= 120
        assert len(out) <= 12000
        markers = ["NAME:", "USAGE:", "WORKFLOWS", "COMMANDS", "CONTRACT & GOTCHAS", "Exit codes:"]
        pos = [out.index(m) for m in markers]
        assert pos == sorted(pos)
        assert "agy-guard accounts use next" in out
        assert "agy-guard accounts mark <name> ok --ack" in out
        assert "CLI_HELP_MODE" in out
        assert "precedence:" in out
        assert not ANSI_RE.search(out)
        assert not BOX_RE.search(out)
    if "--help-compact" in argv or "--compact" in argv or "--concise" in argv:
        assert "Tip: pass --help-full" in out


def test_agy_accounts_root_help_json(capsys):
    with pytest.raises(SystemExit) as exc:
        agy_accounts.main(["--help-json"])
    assert exc.value.code == 0
    out = capsys.readouterr().out
    assert not ANSI_RE.search(out)
    data = json.loads(out)
    assert data["name"] == "agy-accounts"
    assert len(data["subcommands"]) == 15
    assert "4" in data["exit_codes"] and "5" in data["exit_codes"]


def test_agy_accounts_root_full_lists_every_subcommand_individually(capsys):
    """Root COMMANDS: one block per subparser with its own safety tags; no merged `a / b` entries."""
    with pytest.raises(SystemExit) as exc:
        agy_accounts.main(["--help-full"])
    assert exc.value.code == 0
    out = capsys.readouterr().out
    section = out.split("\nCOMMANDS\n", 1)[1].split("\nCONTRACT & GOTCHAS", 1)[0]
    assert not re.search(r"^  (?:\S+ )*[\w-]+ / [\w-]+", section, re.M), "merged multi-command entry"
    names = list(agy_accounts._get_subparsers_map(agy_accounts.build_parser()))
    assert len(names) == 15
    for name in names:
        safety = agy_accounts._SUBCOMMAND_HELP_META[name]["safety"]
        assert re.search(rf"^  {re.escape(name)} \[{re.escape(safety)}\] — ", section, re.M), name


def test_agy_accounts_version(capsys):
    with pytest.raises(SystemExit) as exc:
        agy_accounts.main(["--version"])
    assert exc.value.code == 0
    assert capsys.readouterr().out.startswith(f"agy-accounts {agy_accounts.VERSION}")


READ_ONLY_DATA_LEAVES = {"list", "current", "verify", "classify", "launch-decide", "prompt"}
IDEMPOTENT_MUTATING_LEAVES = {"capture", "use", "mark", "backup", "restore", "quota-hit", "disabled-hit"}


ALL_SUBCOMMANDS = [
    ("list", False, False),
    ("current", False, False),
    ("add", True, False),
    ("capture", False, False),
    ("use", True, False),
    ("mark", True, True),
    ("remove", True, True),
    ("verify", False, False),
    ("backup", False, True),
    ("restore", True, False),
    ("classify", False, True),
    ("launch-decide", False, True),
    ("quota-hit", False, True),
    ("disabled-hit", False, False),
    ("prompt", False, False),
]


@pytest.mark.parametrize("cmd,has_args,has_opts", ALL_SUBCOMMANDS)
@pytest.mark.parametrize("flag", ["-h", "--help-full"])
def test_agy_accounts_subcommand_help_full_recursive(cmd, has_args, has_opts, flag, capsys):
    with pytest.raises(SystemExit) as exc:
        agy_accounts.main([cmd, flag])
    assert exc.value.code == 0
    out = capsys.readouterr().out
    assert len(out.splitlines()) <= 55
    assert len(out) <= 4500
    markers = ["NAME:", "USAGE:", "SAFETY:", "EXAMPLES:"]
    pos = [out.index(m) for m in markers]
    assert pos == sorted(pos)
    assert f"NAME: agy-guard accounts {cmd} —" in out
    assert f"USAGE: agy-guard accounts {cmd}" in out
    assert "| CONSTRAINTS: none" not in out
    assert "EXIT CODES:" not in out
    assert "Exit codes:" not in out
    assert not ANSI_RE.search(out)
    assert not BOX_RE.search(out)
    assert ("ARGUMENTS\n" in out) is has_args
    assert ("OPTIONS\n" in out) is has_opts
    if cmd in READ_ONLY_DATA_LEAVES:
        assert "OUTPUT:" in out
        assert "idempotent" not in out
    if cmd in IDEMPOTENT_MUTATING_LEAVES:
        assert "idempotent" in out
        assert "read-only" not in out
    if cmd != "classify":
        assert "ENV:" in out
        assert "(precedence: env > default)" in out
    if has_opts:
        opts_block = out.split("OPTIONS\n", 1)[1].split("\n\nEXAMPLES:", 1)[0]
        for global_flag in ("--quiet", "--json", "--dry-run", "--force", "--help", "--help-json"):
            assert global_flag not in opts_block


@pytest.mark.parametrize("cmd,_has_args,_has_opts", ALL_SUBCOMMANDS)
def test_agy_accounts_subcommand_help_json_recursive(cmd, _has_args, _has_opts, capsys):
    with pytest.raises(SystemExit) as exc:
        agy_accounts.main([cmd, "--help-json"])
    assert exc.value.code == 0
    out = capsys.readouterr().out
    assert not ANSI_RE.search(out)
    data = json.loads(out)
    assert data["name"] == cmd
    assert data["prog"] == f"agy-guard accounts {cmd}"
    if cmd in READ_ONLY_DATA_LEAVES:
        assert data["output"]
        assert "idempotent" not in data["safety"]
    if cmd in IDEMPOTENT_MUTATING_LEAVES:
        assert "idempotent" in data["safety"]
        assert "read-only" not in data["safety"]


@pytest.mark.parametrize("cmd,_has_args,_has_opts", ALL_SUBCOMMANDS)
def test_agy_accounts_subcommand_help_compact_recursive(cmd, _has_args, _has_opts, capsys):
    with pytest.raises(SystemExit) as exc:
        agy_accounts.main([cmd, "--help-compact"])
    assert exc.value.code == 0
    out = capsys.readouterr().out
    assert f"usage: agy-guard accounts {cmd}" in out
    assert "Tip: pass --help-full (or pipe) for full agent/man-page reference." in out


def test_agy_guard_help_passthrough(tmp_path):
    stub = tmp_path / "stub-cli"
    stub.write_text("#!/usr/bin/env bash\nprintf 'PASSTHROUGH:%s\\n' \"$*\"\n")
    stub.chmod(0o755)
    proxy = tmp_path / "fake-proxy.sh"
    import os
    env = os.environ.copy()
    env["ANTIGRAVITY_CLI_BIN"] = str(stub)
    env["AGY_GUARD_PROBE_URL"] = "http://127.0.0.1:1/nope"
    # Verify -h/--help are never intercepted by guard's management dispatch
    # (even when proxy check runs before exec, -h/--help must not print guard help).
    for flag in ("-h", "--help"):
        res = subprocess.run([str(AGY_GUARD), flag], env=env, capture_output=True, text=True, check=False)
        assert "fail-closed proxy launcher" not in res.stdout
        assert "NAME: agy-guard" not in res.stdout
