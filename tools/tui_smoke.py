#!/usr/bin/env python3
"""Drive the oi full-screen UI on a real pty and dump what it drew.

The TUI needs a controlling terminal, which a pipe cannot fake, so this is the
only way to exercise it without a human at a keyboard. Run it inside WSL (or any
Unix) where `oi` is a Linux binary:

    python3 tui_smoke.py ./oi commands
    python3 tui_smoke.py ./oi queue
    python3 tui_smoke.py ./oi queued
    python3 tui_smoke.py ./oi steer
    python3 tui_smoke.py ./oi busy-slash
    python3 tui_smoke.py ./oi compose
    python3 tui_smoke.py ./oi shell
    python3 tui_smoke.py ./oi keys
    python3 tui_smoke.py ./oi question
    python3 tui_smoke.py ./oi resume
    python3 tui_smoke.py ./oi model
    python3 tui_smoke.py ./oi image
    python3 tui_smoke.py ./oi thinking
    python3 tui_smoke.py ./oi tools
    python3 tui_smoke.py ./oi agents

`commands` walks the slash commands added this week. `queue` starts a slow turn,
types a second message while it runs, and checks that it was sent afterwards.
`queued` queues a prompt with ctrl+enter, lists it with ctrl+q, takes it back
into the composer with `e`, queues it again and steers it early with enter: the
queue is never invisible, and a steered row is one steer, not a second turn.
`steer` starts a slow turn, types during it, presses enter, and checks that the
running turn's next request carried the text while nothing was queued.
`compose` opens the draft in $EDITOR and sends what the editor wrote. `shell`
runs a `!` command and checks that the model saw nothing. `keys` moves the
editor handoff to `ctrl+x v` through the project config. `question` answers the
question tool's dialog on 80 columns: an option, then a typed answer. `resume`
runs a turn with a tool call, exits, and loads the session again by its short
id and through the session picker. `model` walks `/model`: providers, then one
provider's models, then applies the choice. `image` puts a PNG on a fake
Wayland clipboard, presses ctrl+v, and checks the marker and the block the
model received. `thinking` checks that a long reasoning block is one line until
ctrl+t opens it. `tools` checks three closed tool lines, a visible failure, one
call opened with ctrl+t, and every call opened with ctrl+o. `agents` starts two
sub-agents at 80 columns, one finishing and one failing, then checks the strip,
ctrl+g, both detail views and a JSON report.
"""

import base64
import fcntl
import glob
import json
import os
import pty
import re
import select
import signal
import struct
import sys
import tempfile
import termios
import time
import unicodedata

ANSI = re.compile(rb"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\a]*\a|\x1b[()][A-Z0-9]|\x1b[=>]")
CSI = re.compile(rb"\x1b\[([0-9;?]*)([ -/]*)([@-~])")


def strip(raw: bytes) -> str:
    text = ANSI.sub(b"", raw).decode("utf-8", "replace")
    return text.replace("\r", "")


def screen_dump(raw: bytes, cols=80, rows=30) -> str:
    """Replay the pty bytes and return the screen as the user sees it.

    The UI writes absolute cursor positions and plain runs, so a small VT
    replay is enough: position, printable runes, clear, and nothing else.
    Colors and modes do not change the text.
    """
    grid = [[" "] * cols for _ in range(rows)]
    y = x = 0
    i = 0
    while i < len(raw):
        b = raw[i]
        if b == 0x1B:
            m = CSI.match(raw, i)
            if m:
                params = m.group(1).decode()
                final = m.group(3)
                i = m.end()
                if final in b"Hf" and not params.startswith("?"):
                    parts = [p for p in params.split(";") if p]
                    ry = int(parts[0]) if len(parts) > 0 else 1
                    rx = int(parts[1]) if len(parts) > 1 else 1
                    y, x = ry - 1, rx - 1
                elif final == b"J":
                    grid = [[" "] * cols for _ in range(rows)]
                continue
            if raw[i:i + 2] == b"\x1b]":
                end = raw.find(b"\x07", i)
                i = end + 1 if end != -1 else i + 2
            else:
                i += 2
            continue
        if b == 0x0A:
            y = min(y + 1, rows - 1)
            i += 1
            continue
        if b == 0x0D:
            x = 0
            i += 1
            continue
        n = 1
        if b >= 0xF0:
            n = 4
        elif b >= 0xE0:
            n = 3
        elif b >= 0xC0:
            n = 2
        ch = raw[i:i + n].decode("utf-8", "replace")
        i += n
        w = 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1
        if 0 <= y < rows and 0 <= x < cols:
            grid[y][x] = ch
            if w == 2 and x + 1 < cols:
                grid[y][x + 1] = ""
        x += w
    return "\n".join("".join(row).rstrip() for row in grid)


class Tui:
    def __init__(self, argv, cols=120, rows=40, cwd=None, env=None):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            if cwd:
                os.chdir(cwd)
            os.environ.update(env or {})
            os.environ.setdefault("TERM", "xterm-256color")
            # Each scenario is its own short session; a daemon on the default
            # port would outlive it, collide with the next run, and under WSL
            # show up on the host as a relayed port.
            os.environ["OI_NO_DAEMON"] = "1"
            os.execv(argv[0], argv)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        self.out = b""

    def pump(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], max(0.02, end - time.time()))
            if not r:
                continue
            try:
                chunk = os.read(self.fd, 65536)
            except OSError:
                return
            if not chunk:
                return
            self.out += chunk

    def send(self, keys: str, wait=0.7):
        os.write(self.fd, keys.encode())
        self.pump(wait)

    def settle(self, quiet=1.0, limit=6.0):
        """Read until nothing arrives for `quiet` seconds."""
        start = time.time()
        last = len(self.out)
        while time.time() - start < limit:
            self.pump(quiet)
            if len(self.out) == last:
                return
            last = len(self.out)

    def close(self):
        try:
            os.write(self.fd, b"\x03\x03")
        except OSError:
            pass
        self.pump(0.5)
        try:
            os.kill(self.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        try:
            os.close(self.fd)
        except OSError:
            pass

    def text(self) -> str:
        return strip(self.out)


def check(name, text, needles):
    missing = [n for n in needles if n not in text]
    status = "PASS" if not missing else "FAIL missing " + repr(missing)
    print(f"[{status}] {name}")
    return not missing


def commands(binary, workdir):
    tui = Tui([binary], cwd=workdir)
    tui.settle()
    tui.send("/status\r", 0.8)
    tui.send("/agent explore\r", 0.9)
    tui.send("/status\r", 0.8)
    tui.send("/rules\r", 0.8)
    tui.send("/sessions \r", 1.0)
    tui.send("/status\r", 0.8)
    tui.send("/new\r", 0.6)
    tui.send("/help\r", 0.9)
    tui.send("/exit\r", 1.2)
    tui.close()
    out = tui.text()
    with open("tui-commands.txt", "w", encoding="utf-8") as f:
        f.write(out)
    ok = check("status shows the agent line", out, ["agent", "default"])
    ok &= check("agent picker/selection applies", out, ["explore", "agent \u2192 explore"])
    ok &= check("rules command answers", out, ["permission rules"])
    ok &= check("sessions picker is grouped", out, ["Sessions", "session"])
    ok &= check("help lists new commands", out, ["/fork", "/move", "/rules", "/agent"])
    return 0 if ok else 1


def queue(binary, workdir, model):
    tui = Tui([binary], cwd=workdir, env={"OI_MODEL": model})
    tui.settle()
    # A deliberately slow answer, then a second message while it runs.
    tui.send("Use the bash tool to run exactly: sleep 18 . Then reply with FIRST-DONE.\r", 1.5)
    tui.send("queued second message: reply with QUEUED-OK\r", 1.0)
    tui.pump(2.0)
    mid = tui.text()
    with open("tui-queue-mid.txt", "w", encoding="utf-8") as f:
        f.write(mid)
    # let the first turn finish and the queued one run
    tui.pump(45.0)
    tui.send("/exit\r", 1.0)
    tui.close()
    out = tui.text()
    with open("tui-queue.txt", "w", encoding="utf-8") as f:
        f.write(out)
    queued_hint = ("queued" in out.lower()) or ("runs when this turn ends" in out)
    print(("[PASS]" if queued_hint else "[FAIL]") + " footer mentions the queued prompt")
    sent = "QUEUED-OK" in out
    print(("[PASS]" if sent else "[FAIL]") + " the queued prompt was sent and answered")
    return 0 if queued_hint and sent else 1


def queued(binary, workdir):
    """A queued prompt is visible, reviewable, editable and steerable early."""
    tmpdir = tempfile.mkdtemp(prefix="oi-smoke-")
    mock = os.path.join(tmpdir, "mock.jsonl")
    record = os.path.join(tmpdir, "mock.rec")
    db = os.path.join(tmpdir, "oi.db")
    with open(mock, "w", encoding="utf-8") as f:
        # the first answer takes 15 s: there is time to queue, review and steer
        f.write(json.dumps({"text": "step one", "tool": "bash", "input": {"command": "true"}, "delay_ms": 15000}) + "\n")
        f.write(json.dumps({"text": "step two"}) + "\n")
        f.write(json.dumps({"text": "step three"}) + "\n")
    cfg = os.path.join(tmpdir, "config", "oi")
    os.makedirs(cfg)
    with open(os.path.join(cfg, "config.json"), "w", encoding="utf-8") as f:
        # yolo: the auto-mode reviewer would take a mock line of its own
        f.write('{"permission_mode":"yolo"}')
    tui = Tui([binary], cwd=workdir, env={
        "OI_MOCK_SCRIPT": mock,
        "OI_MOCK_RECORD": record,
        "OI_DB": db,
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
    })
    tui.settle()
    tui.send("start a slow turn\r", 1.2)

    # ctrl+enter queues the draft instead of steering it
    tui.send("QUEUED-ONE: also check the tests", 0.5)
    tui.send("\x1b[13;5u", 0.8)
    queued_frame = screen_dump(tui.out, 120, 40)
    open("tui-queued-mid.txt", "w", encoding="utf-8").write(queued_frame)
    foot = "1 queued" in queued_frame and "ctrl+q" in queued_frame
    print(("[PASS]" if foot else "[FAIL]") + " the composer foot shows the queued prompt")
    not_steered = "\u21b3 steer" not in queued_frame
    print(("[PASS]" if not_steered else "[FAIL]") + " ctrl+enter did not steer the turn")

    # ctrl+q lists it while the turn keeps running
    tui.send("\x11", 0.8)
    review = screen_dump(tui.out, 120, 40)
    open("tui-queued-list.txt", "w", encoding="utf-8").write(review)
    listed = "Queued prompts" in review and "QUEUED-ONE: also check the tests" in review
    print(("[PASS]" if listed else "[FAIL]") + " ctrl+q lists the queued prompt")

    # e puts it back in the composer and removes the row
    tui.send("e", 0.8)
    back = screen_dump(tui.out, 120, 40)
    restored = "QUEUED-ONE: also check the tests" in back and "1 queued" not in back
    print(("[PASS]" if restored else "[FAIL]") + " e takes the prompt back into the composer")

    # queue it again, then steer it from the list
    tui.send("\x15", 0.4)  # ctrl+u clears the draft
    tui.send("QUEUED-ONE: also check the tests", 0.4)
    tui.send("\x1b[13;5u", 0.7)
    tui.send("\x11", 0.7)
    tui.send("\r", 0.9)
    steered_frame = screen_dump(tui.out, 120, 40)
    open("tui-queued-steer.txt", "w", encoding="utf-8").write(steered_frame)
    steered = "\u21b3 steer" in steered_frame and "1 queued" not in steered_frame
    print(("[PASS]" if steered else "[FAIL]") + " enter in the list steers the prompt now")

    # a queued prompt nobody steers starts by itself when the turn ends
    tui.send("QUEUED-TWO: report the queue", 0.4)
    tui.send("\x1b[13;5u", 0.8)
    waiting = screen_dump(tui.out, 120, 40)
    open("tui-queued-waiting.txt", "w", encoding="utf-8").write(waiting)
    queued_quietly = "1 queued" in waiting
    print(("[PASS]" if queued_quietly else "[FAIL]") + " a second prompt queues while the turn runs")

    tui.pump(30.0)
    tui.send("/exit\r", 1.0)
    tui.close()
    out = tui.text()
    open("tui-queued.txt", "w", encoding="utf-8").write(out)

    requests = []
    if os.path.exists(record):
        with open(record, encoding="utf-8") as f:
            requests = [line for line in f.read().splitlines() if line.strip()]
    carried = len(requests) >= 2 and "QUEUED-ONE" in requests[1]
    print(("[PASS]" if carried else "[FAIL]") + " the next model request carries the steered prompt")
    later = any("QUEUED-TWO" in line for line in requests[2:]) and "QUEUED-TWO" not in (requests[0] if requests else "")
    print(("[PASS]" if later else "[FAIL]") + " the queued prompt ran by itself after the turn")
    ran = "step three" in out
    print(("[PASS]" if ran else "[FAIL]") + " the queued turn answered")
    kinds = event_kinds(db)
    print("  event kinds: %s" % " ".join(kinds))
    shape = kinds.count("user") == 2 and kinds.count("steer") == 1
    print(("[PASS]" if shape else "[FAIL]") + " one steer, then one queued turn of its own")
    empty = inbox_rows(db) == 0
    print(("[PASS]" if empty else "[FAIL]") + " the inbox is empty once every prompt ran")
    ok = foot and not_steered and listed and restored and steered and queued_quietly and carried
    return 0 if ok and later and ran and shape and empty else 1


def busy_slash(binary, workdir):
    """While a turn runs, a slash command is refused and a skill waits in the composer."""
    tmpdir = tempfile.mkdtemp(prefix="oi-smoke-")
    project = os.path.join(tmpdir, "project")
    os.makedirs(os.path.join(project, ".oi", "skills", "greeter"))
    with open(os.path.join(project, ".oi", "skills", "greeter", "SKILL.md"), "w", encoding="utf-8") as f:
        f.write("---\nname: greeter\ndescription: Says hello\n---\nSay hello to the user.\n")
    mock = os.path.join(tmpdir, "mock.jsonl")
    record = os.path.join(tmpdir, "mock.rec")
    db = os.path.join(tmpdir, "oi.db")
    with open(mock, "w", encoding="utf-8") as f:
        # the first answer takes 9 s: there is time to type a command mid-turn
        f.write(json.dumps({"text": "step one", "tool": "bash", "input": {"command": "true"}, "delay_ms": 9000}) + "\n")
        f.write(json.dumps({"text": "step two"}) + "\n")
        f.write(json.dumps({"text": "SKILL-RAN"}) + "\n")
    cfg = os.path.join(tmpdir, "config", "oi")
    os.makedirs(cfg)
    with open(os.path.join(cfg, "config.json"), "w", encoding="utf-8") as f:
        f.write('{"permission_mode":"yolo"}')
    tui = Tui([binary], cwd=project, env={
        "OI_MOCK_SCRIPT": mock,
        "OI_MOCK_RECORD": record,
        "OI_DB": db,
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
    })
    tui.settle()
    tui.send("start a slow turn\r", 1.2)

    tui.send("/status\r", 0.9)
    refused = screen_dump(tui.out, 120, 40)
    open("tui-busy-slash.txt", "w", encoding="utf-8").write(refused)
    worded = "cannot use slash command when turn running" in refused
    print(("[PASS]" if worded else "[FAIL]") + " a slash command is refused while a turn runs")
    kept = "/status" in refused
    print(("[PASS]" if kept else "[FAIL]") + " the refused line stays in the composer")
    did_not_run = "max out" not in refused
    print(("[PASS]" if did_not_run else "[FAIL]") + " the command printed nothing mid-turn")

    # A skill is a prompt template, not a command: its line goes back quietly.
    # Wait out the refusal hint (3 s) so it cannot be read as a new one.
    tui.pump(3.2)
    tui.send("\x15", 0.4)  # ctrl+u clears the draft
    tui.send("/greeter hello\r", 0.9)
    skill = screen_dump(tui.out, 120, 40)
    open("tui-busy-skill.txt", "w", encoding="utf-8").write(skill)
    quiet = "cannot use slash command when turn running" not in skill
    print(("[PASS]" if quiet else "[FAIL]") + " a skill line has no refusal")
    stayed = "/greeter hello" in skill
    print(("[PASS]" if stayed else "[FAIL]") + " the skill line stays in the composer")

    # the turn ends; the line is still there and runs on enter
    tui.pump(9.0)
    tui.settle()
    tui.send("\r", 1.5)
    tui.pump(2.0)
    out = tui.text()
    open("tui-busy-skill-ran.txt", "w", encoding="utf-8").write(out)
    ran = "SKILL-RAN" in out
    print(("[PASS]" if ran else "[FAIL]") + " the skill runs once the turn is over")
    tui.send("/exit\r", 1.0)
    tui.close()
    return 0 if worded and kept and did_not_run and quiet and stayed and ran else 1


def mock_env(tmpdir, line="ok from mock"):
    """A mock provider script plus the file that records each request."""
    script = os.path.join(tmpdir, "mock.jsonl")
    with open(script, "w", encoding="utf-8") as f:
        f.write(json.dumps({"text": line}) + "\n")
    return script, os.path.join(tmpdir, "mock.rec")


def compose(binary, workdir):
    """Ctrl+X E hands the draft to $EDITOR; the edited text is what gets sent."""
    tmpdir = tempfile.mkdtemp(prefix="oi-smoke-")
    mock, record = mock_env(tmpdir)
    editor = os.path.join(tmpdir, "editor.sh")
    with open(editor, "w", encoding="utf-8") as f:
        f.write('#!/bin/sh\nprintf "compose draft from editor\\n" > "$1"\n')
    os.chmod(editor, 0o755)
    tui = Tui([binary], cwd=workdir, env={
        "OI_MOCK_SCRIPT": mock,
        "OI_MOCK_RECORD": record,
        "EDITOR": editor,
        "VISUAL": "",
    })
    tui.settle()
    tui.send("\x18", 0.3)  # ctrl+x, then the leader's key
    tui.send("e", 2.5)
    out = tui.text()
    draft_ok = "compose draft from editor" in out
    print(("[PASS]" if draft_ok else "[FAIL]") + " ctrl+x e puts the editor text in the draft")
    tui.send("\r", 2.5)
    sent_ok = False
    if os.path.exists(record):
        with open(record, encoding="utf-8") as f:
            sent_ok = "compose draft from editor" in f.read()
    print(("[PASS]" if sent_ok else "[FAIL]") + " the edited draft reached the model")
    tui.send("/exit\r", 1.0)
    tui.close()
    out = tui.text()
    with open("tui-compose.txt", "w", encoding="utf-8") as f:
        f.write(out)
    return 0 if draft_ok and sent_ok else 1


def shell(binary, workdir):
    """A "!" command runs without a model turn."""
    tmpdir = tempfile.mkdtemp(prefix="oi-smoke-")
    mock, record = mock_env(tmpdir)
    tui = Tui([binary], cwd=workdir, env={
        "OI_MOCK_SCRIPT": mock,
        "OI_MOCK_RECORD": record,
    })
    tui.settle()
    tui.send("!echo hi-from-shell\r", 3.0)
    out = tui.text()
    ran = "hi-from-shell" in out and "[exit code 0]" in out
    print(("[PASS]" if ran else "[FAIL]") + " the shell output is in the transcript")
    quiet = not os.path.exists(record) or os.path.getsize(record) == 0
    print(("[PASS]" if quiet else "[FAIL]") + " the shell run made no model request")
    tui.send("/exit\r", 1.0)
    tui.close()
    out = tui.text()
    with open("tui-shell.txt", "w", encoding="utf-8") as f:
        f.write(out)
    return 0 if ran and quiet else 1


def undo(binary, workdir):
    """Ctrl+X U takes the last message back and puts it in the composer again."""
    tmpdir = tempfile.mkdtemp(prefix="oi-smoke-")
    mock, record = mock_env(tmpdir, "reply to undo")
    tui = Tui([binary], cwd=workdir, env={"OI_MOCK_SCRIPT": mock, "OI_MOCK_RECORD": record})
    tui.settle()
    tui.send("hello from undo\r", 4.0)
    tui.send("\x18", 0.3)
    tui.send("u", 2.0)
    out = tui.text()
    said = "back in the composer" in out
    print(("[PASS]" if said else "[FAIL]") + " ctrl+x u reports the undo")
    # The proof that the draft came back is that enter sends it again.
    tui.send("\r", 4.0)
    sent = False
    if os.path.exists(record):
        with open(record, encoding="utf-8") as f:
            lines = [line for line in f.read().splitlines() if line.strip()]
        sent = len(lines) >= 2 and "hello from undo" in lines[1]
    print(("[PASS]" if sent else "[FAIL]") + " the restored prompt is sent again")
    tui.send("/exit\r", 1.0)
    tui.close()
    with open("tui-undo.txt", "w", encoding="utf-8") as f:
        f.write(tui.text())
    return 0 if said and sent else 1


def palette(binary, workdir):
    """Ctrl+P opens the command menu from an empty composer."""
    tmpdir = tempfile.mkdtemp(prefix="oi-smoke-")
    mock, record = mock_env(tmpdir)
    tui = Tui([binary], cwd=workdir, env={"OI_MOCK_SCRIPT": mock, "OI_MOCK_RECORD": record})
    tui.settle()
    tui.send("\x10", 1.2)  # ctrl+p
    out = tui.text()
    opened = "Commands" in out and "/help" in out
    print(("[PASS]" if opened else "[FAIL]") + " ctrl+p opens the command menu")
    tui.send("status\r", 1.5)
    out = tui.text()
    ran = "session" in out and "model" in out
    print(("[PASS]" if ran else "[FAIL]") + " typing filters and enter runs the command")
    tui.send("/exit\r", 1.0)
    tui.close()
    with open("tui-palette.txt", "w", encoding="utf-8") as f:
        f.write(tui.text())
    return 0 if opened and ran else 1


def keys(binary, workdir):
    """A `keys` override moves the editor handoff to ctrl+x v."""
    tmpdir = tempfile.mkdtemp(prefix="oi-keys-")
    mock, record = mock_env(tmpdir)
    editor = os.path.join(tmpdir, "editor.sh")
    with open(editor, "w", encoding="utf-8") as f:
        f.write('#!/bin/sh\nprintf "keys draft from editor\\n" > "$1"\n')
    os.chmod(editor, 0o755)
    project = os.path.join(tmpdir, "project")
    os.makedirs(os.path.join(project, ".oi"))
    with open(os.path.join(project, ".oi", "config.json"), "w", encoding="utf-8") as f:
        f.write('{"keys":{"editor":"v"}}')
    tui = Tui([binary], cwd=project, env={
        "OI_MOCK_SCRIPT": mock,
        "OI_MOCK_RECORD": record,
        "EDITOR": editor,
        "VISUAL": "",
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
    })
    tui.settle()
    tui.send("\x18", 0.3)  # ctrl+x, then the old key
    tui.send("e", 1.5)
    out = tui.text()
    stale = "keys draft from editor" in out
    print(("[FAIL]" if stale else "[PASS]") + " ctrl+x e no longer opens the editor")
    tui.send("\x18", 0.3)  # ctrl+x, then the configured key
    tui.send("v", 2.5)
    out = tui.text()
    draft_ok = "keys draft from editor" in out
    print(("[PASS]" if draft_ok else "[FAIL]") + " ctrl+x v puts the editor text in the draft")
    tui.send("/exit\r", 1.0)
    tui.close()
    with open("tui-keys.txt", "w", encoding="utf-8") as f:
        f.write(tui.text())
    return 0 if draft_ok and not stale else 1


def tool_results(path):
    """Every tool_result text the model saw, in order."""
    out = []
    with open(path, encoding="utf-8") if os.path.exists(path) else [] as f:
        for line in f:
            try:
                body = json.loads(line)
            except ValueError:
                continue
            for msg in body.get("messages", []):
                for blk in msg.get("content") or []:
                    if isinstance(blk, dict) and blk.get("type") == "tool_result" and isinstance(blk.get("content"), str):
                        out.append(blk["content"])
    return out


def thinking(binary, workdir):
    """A long thinking block is one line until ctrl+t opens it, and back again."""
    tmpdir = tempfile.mkdtemp(prefix="oi-thinking-")
    project = os.path.join(tmpdir, "project")
    os.makedirs(project)
    mock = os.path.join(tmpdir, "mock.jsonl")
    record = os.path.join(tmpdir, "mock.rec")
    body = "\n".join("THINK-BODY-LINE-%02d the model reasons here" % i for i in range(1, 43))
    with open(mock, "w", encoding="utf-8") as f:
        f.write(json.dumps({"content": [
            {"type": "thinking", "thinking": body},
            {"type": "text", "text": "THINK-REPLY"},
        ]}) + "\n")
    cfg = os.path.join(tmpdir, "config", "oi")
    os.makedirs(cfg)
    with open(os.path.join(cfg, "config.json"), "w", encoding="utf-8") as f:
        f.write('{"permission_mode":"yolo"}')
    env = {
        "OI_MOCK_SCRIPT": mock, "OI_MOCK_RECORD": record, "OI_DB": os.path.join(tmpdir, "oi.db"),
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
    }
    tui = Tui([binary], cwd=project, cols=80, rows=30, env=env)
    tui.settle()
    tui.send("think about it\r", 4.0)
    tui.settle()
    collapsed = screen_dump(tui.out)
    open("tui-thinking-collapsed.txt", "w", encoding="utf-8").write(collapsed)
    line = "thinking"
    shut = line in collapsed and "lines" not in collapsed and "THINK-BODY-LINE" not in collapsed
    print(("[PASS]" if shut else "[FAIL]") + " the thinking block is one quiet line")
    tui.send("\x14", 1.0)  # ctrl+t
    tui.send("\x1b[5~\x1b[5~", 1.0)  # pgup: the start of the text
    opened = screen_dump(tui.out)
    open("tui-thinking-expanded.txt", "w", encoding="utf-8").write(opened)
    shown = line in opened and "THINK-BODY-LINE-01" in opened
    print(("[PASS]" if shown else "[FAIL]") + " ctrl+t shows the full text under the line")
    tui.send("\x14", 1.0)  # ctrl+t closes it again
    closed = screen_dump(tui.out)
    open("tui-thinking-closed-again.txt", "w", encoding="utf-8").write(closed)
    back = line in closed and "THINK-BODY-LINE" not in closed
    print(("[PASS]" if back else "[FAIL]") + " ctrl+t returns to the one line")
    tui.send("/exit\r", 1.0)
    tui.close()
    return 0 if shut and shown and back else 1


def tools(binary, workdir):
    """Three calls: closed lines, a visible failure, one opens, ctrl+o opens all."""
    tmpdir = tempfile.mkdtemp(prefix="oi-tools-")
    project = os.path.join(tmpdir, "project")
    os.makedirs(project)
    with open(os.path.join(project, "run.sh"), "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\nsleep 1.5\necho BASH-STDOUT-ONE\n")
    with open(os.path.join(project, "fail.sh"), "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\necho BASH-ERR-THREE >&2\nexit 3\n")
    with open(os.path.join(project, "note.txt"), "w", encoding="utf-8") as f:
        f.write("FILE-CONTENT-42\n")
    mock = os.path.join(tmpdir, "mock.jsonl")
    record = os.path.join(tmpdir, "mock.rec")
    with open(mock, "w", encoding="utf-8") as f:
        f.write(json.dumps({"tools": [
            {"name": "bash", "input": {"command": "sh run.sh"}},
            {"name": "read", "input": {"path": "note.txt"}},
            {"name": "bash", "input": {"command": "sh fail.sh"}},
        ]}) + "\n")
        f.write(json.dumps({"text": "TOOLS-DONE"}) + "\n")
    cfg = os.path.join(tmpdir, "config", "oi")
    os.makedirs(cfg)
    with open(os.path.join(cfg, "config.json"), "w", encoding="utf-8") as f:
        f.write('{"permission_mode":"yolo"}')
    env = {
        "OI_MOCK_SCRIPT": mock, "OI_MOCK_RECORD": record, "OI_DB": os.path.join(tmpdir, "oi.db"),
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
    }
    tui = Tui([binary], cwd=project, cols=80, rows=30, env=env)
    tui.settle()
    tui.send("run the three calls\r", 0.9)
    mid = screen_dump(tui.out)
    open("tui-tools-running.txt", "w", encoding="utf-8").write(mid)
    live = "bash · sh run.sh" in mid and "running…" in mid
    print(("[PASS]" if live else "[FAIL]") + " a running call says so on its line")
    tui.pump(4.0)
    tui.settle()
    collapsed = screen_dump(tui.out)
    open("tui-tools-collapsed.txt", "w", encoding="utf-8").write(collapsed)
    lines = "bash · sh run.sh" in collapsed and "read · note.txt" in collapsed and "bash · sh fail.sh" in collapsed
    print(("[PASS]" if lines else "[FAIL]") + " the three calls are one line each")
    failed = "bash · sh fail.sh · exit 3" in collapsed
    print(("[PASS]" if failed else "[FAIL]") + " the failed call keeps its exit code on the line")
    done = "running…" not in collapsed
    print(("[PASS]" if done else "[FAIL]") + " the line updates when the call finishes")
    hidden = not any(s in collapsed for s in ("BASH-STDOUT-ONE", "FILE-CONTENT-42", "BASH-ERR-THREE"))
    print(("[PASS]" if hidden else "[FAIL]") + " the closed calls hide their output")
    tui.send("\x14", 1.0)  # ctrl+t: the newest block, the failing call
    opened = screen_dump(tui.out)
    open("tui-tools-expanded.txt", "w", encoding="utf-8").write(opened)
    one = "BASH-ERR-THREE" in opened and "BASH-STDOUT-ONE" not in opened
    print(("[PASS]" if one else "[FAIL]") + " ctrl+t opens that call and only its output")
    tui.send("\x14", 1.0)  # close it again
    back = screen_dump(tui.out)
    again = "BASH-ERR-THREE" not in back and "bash · sh fail.sh" in back
    print(("[PASS]" if again else "[FAIL]") + " ctrl+t closes it back to the line")
    row = next((i for i, l in enumerate(back.split("\n")) if "bash · sh fail.sh" in l), None)
    if row is not None:
        tui.send("\x1b[<0;6;%dM\x1b[<0;6;%dm" % (row + 1, row + 1), 1.0)
    clicked = screen_dump(tui.out)
    one_click = "BASH-ERR-THREE" in clicked
    print(("[PASS]" if one_click else "[FAIL]") + " a click on the line opens the call")
    if row is not None:
        tui.send("\x1b[<0;6;%dM\x1b[<0;6;%dm" % (row + 1, row + 1), 1.0)
    unclicked = screen_dump(tui.out)
    shut_click = "BASH-ERR-THREE" not in unclicked and "bash · sh fail.sh" in unclicked
    print(("[PASS]" if shut_click else "[FAIL]") + " a second click closes it")
    tui.send("\x0f", 1.0)  # ctrl+o: every block
    every = screen_dump(tui.out)
    open("tui-tools-all.txt", "w", encoding="utf-8").write(every)
    all_open = all(s in every for s in ("BASH-STDOUT-ONE", "FILE-CONTENT-42", "BASH-ERR-THREE"))
    print(("[PASS]" if all_open else "[FAIL]") + " ctrl+o opens every call")
    tui.send("/exit\r", 1.0)
    tui.close()
    return 0 if live and lines and failed and done and hidden and one and again and one_click and shut_click and all_open else 1


def question(binary, workdir):
    """The question tool: an option, then a typed answer, one call, two questions."""
    tmpdir = tempfile.mkdtemp(prefix="oi-smoke-")
    mock = os.path.join(tmpdir, "mock.jsonl")
    record = os.path.join(tmpdir, "mock.rec")
    ask = {"tool": "question", "input": {"questions": [
        {"header": "Framework", "question": "Which router should I use?", "options": [{"label": "Add router", "description": "Install and wire it"}, {"label": "File router", "description": "Keep routes in files"}]},
        {"header": "Sessions", "question": "Where should sessions live?", "options": [{"label": "Local files", "description": "One file per session"}]},
    ]}}
    with open(mock, "w", encoding="utf-8") as f:
        f.write(json.dumps(ask) + "\n" + json.dumps({"text": "thanks for the answers"}) + "\n")
    # 80 columns: the dialog must fit the narrow screen
    tui = Tui([binary], cwd=workdir, cols=80, rows=30, env={"OI_MOCK_SCRIPT": mock, "OI_MOCK_RECORD": record})
    tui.settle()
    tui.send("pick one\r", 2.5)
    out = tui.text()
    shown = all(s in out for s in ["Which router should I use?", "Add router", "Install and wire it", "type to answer in your own words"])
    print(("[PASS]" if shown else "[FAIL]") + " the dialog shows the question, its options and the free-form row")
    tui.send("\r", 1.5)  # enter sends the highlighted option
    out = tui.text()
    second = "Where should sessions live?" in out
    print(("[PASS]" if second else "[FAIL]") + " the next question follows in order")
    tui.send("Redis\r", 2.5)  # typed: the answer is not one of the listed options
    tui.send("/exit\r", 1.0)
    tui.close()
    out = tui.text()
    open("tui-question.txt", "w", encoding="utf-8").write(out)
    expect = ('User has answered your questions: "Which router should I use?"="Add router", '
              '"Where should sessions live?"="Redis". You can now continue with the user\'s answers in mind.')
    answered = expect in tool_results(record)
    print(("[PASS]" if answered else "[FAIL]") + " the model received the answer line")
    print(("[PASS]" if "thanks for the answers" in out else "[FAIL]") + " the turn continued after the answers")
    return 0 if shown and second and answered else 1

def steer(binary, workdir):
    """Enter during a turn steers it: the same turn reads it, nothing queues."""
    tmpdir = tempfile.mkdtemp(prefix="oi-smoke-")
    mock = os.path.join(tmpdir, "mock.jsonl")
    record = os.path.join(tmpdir, "mock.rec")
    db = os.path.join(tmpdir, "oi.db")
    with open(mock, "w", encoding="utf-8") as f:
        # the first answer takes 4 s: there is time to type during it
        f.write(json.dumps({"text": "step one", "tool": "bash", "input": {"command": "true"}, "delay_ms": 4000}) + "\n")
        f.write(json.dumps({"text": "step two"}) + "\n")
    # yolo: the auto-mode reviewer would take a mock line of its own
    cfg = os.path.join(tmpdir, "config", "oi")
    os.makedirs(cfg)
    with open(os.path.join(cfg, "config.json"), "w", encoding="utf-8") as f:
        f.write('{"permission_mode":"yolo"}')
    tui = Tui([binary], cwd=workdir, env={
        "OI_MOCK_SCRIPT": mock,
        "OI_MOCK_RECORD": record,
        "OI_DB": db,
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
    })
    tui.settle()
    tui.send("start a slow turn\r", 1.2)
    tui.send("STEER-ME: also check the tests\r", 1.0)
    mid = tui.text()
    shown = "\u21b3 steer" in mid and "STEER-ME: also check the tests" in mid
    print(("[PASS]" if shown else "[FAIL]") + " the transcript shows the message as a steer")
    queued = "1 queued" in mid or "runs when this turn ends" in mid
    print(("[FAIL]" if queued else "[PASS]") + " it did not queue a prompt")
    tui.pump(10.0)
    tui.send("/exit\r", 1.0)
    tui.close()
    out = tui.text()
    with open("tui-steer.txt", "w", encoding="utf-8") as f:
        f.write(out)

    requests = []
    if os.path.exists(record):
        with open(record, encoding="utf-8") as f:
            requests = [line for line in f.read().splitlines() if line.strip()]
    carried = len(requests) >= 2 and "STEER-ME" in requests[1] and "STEER-ME" not in requests[0]
    print(("[PASS]" if carried else "[FAIL]") + " the next model request carries the steer")
    single = len(requests) == 2
    print(("[PASS]" if single else "[FAIL]") + " no second turn ran (%d requests)" % len(requests))
    kinds = event_kinds(db)
    print("  event kinds: %s" % " ".join(kinds))
    one_each = kinds.count("user") == 1 and kinds.count("steer") == 1
    print(("[PASS]" if one_each else "[FAIL]") + " one user event, one steer event, no second prompt")
    return 0 if shown and not queued and carried and single and one_each else 1


def inbox_rows(db):
    """How many prompts wait in the store's inbox."""
    import sqlite3
    if not os.path.exists(db):
        return 0
    con = sqlite3.connect(db)
    try:
        return int(con.execute("select count(*) from inbox").fetchone()[0])
    except sqlite3.Error:
        return 0
    finally:
        con.close()


def event_kinds(db):
    """Every event kind in the session store, in insert order."""
    import sqlite3
    if not os.path.exists(db):
        return []
    con = sqlite3.connect(db)
    try:
        return [str(r[0]) for r in con.execute("select kind from events order by rowid")]
    except sqlite3.Error:
        return []
    finally:
        con.close()


def resume(binary, workdir):
    """Run a turn with a tool call, exit, then load that session again."""
    tmpdir = tempfile.mkdtemp(prefix="oi-resume-")
    project = os.path.join(tmpdir, "project")
    os.makedirs(project)
    mock, record = mock_env(tmpdir, "RESUME-REPLY-777")
    with open(mock, "w", encoding="utf-8") as f:
        f.write(json.dumps({"text": "reading", "tool": "bash", "input": {"command": "echo TOOL-RESULT-777"}}) + "\n")
        f.write(json.dumps({"text": "RESUME-REPLY-777"}) + "\n")
    cfg = os.path.join(tmpdir, "config", "oi")
    os.makedirs(cfg)
    with open(os.path.join(cfg, "config.json"), "w", encoding="utf-8") as f:
        f.write('{"permission_mode":"yolo"}')
    db = os.path.join(tmpdir, "oi.db")
    env = {
        "OI_MOCK_SCRIPT": mock, "OI_MOCK_RECORD": record, "OI_DB": db,
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
    }
    tui = Tui([binary], cwd=project, env=env)
    tui.settle()
    tui.send("remember RESUME-PROMPT-777\r", 7.0)
    tui.send("/exit\r", 1.2)
    tui.close()
    sid = newest_session(db)
    print("  session %s" % sid)

    # The footer prints only the last 8 characters; -s accepts them.
    tui = Tui([binary, "-s", sid[-8:]], cwd=project, env=env)
    tui.settle()
    out = tui.text()
    with open("tui-resume.txt", "w", encoding="utf-8") as f:
        f.write(out)
    loaded = all(s in out for s in ["RESUME-PROMPT-777", "TOOL-RESULT-777", "RESUME-REPLY-777"])
    print(("[PASS]" if loaded else "[FAIL]") + " oi -s <short id> shows the prompt, the tool call and the reply")

    # The session picker switches sessions inside the UI; it must rebuild too.
    tui.send("/new\r", 1.2)
    start = len(tui.out)
    tui.send("/sessions ", 2.5)
    picker = "Sessions" in strip(tui.out[start:])
    tui.send("\r", 3.5)
    delta = strip(tui.out[start:])
    print(("[PASS]" if picker else "[FAIL]") + " /sessions opens the session picker")
    picked = "RESUME-REPLY-777" in delta and "TOOL-RESULT-777" in delta
    print(("[PASS]" if picked else "[FAIL]") + " the picker reloads the transcript")
    tui.send("/exit\r", 1.0)
    tui.close()
    return 0 if loaded and picker and picked else 1


def newest_session(db):
    """The newest session id in a test store."""
    import sqlite3
    con = sqlite3.connect(db)
    try:
        row = con.execute("select id from sessions order by created_ns desc limit 1").fetchone()
        return str(row[0])
    finally:
        con.close()


def model_picker(binary, workdir):
    """`/model` asks for the provider first, then shows that provider's models."""
    tmpdir = tempfile.mkdtemp(prefix="oi-model-")
    project = os.path.join(tmpdir, "project")
    os.makedirs(project)
    mock, record = mock_env(tmpdir, "ok")
    env = {
        "OI_MOCK_SCRIPT": mock, "OI_MOCK_RECORD": record, "OI_DB": os.path.join(tmpdir, "oi.db"),
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
    }
    tui = Tui([binary], cwd=project, env=env)
    tui.settle()

    # The old exact form still applies a model.
    start = len(tui.out)
    tui.send("/model anthropic/claude-haiku-5-5\r", 2.0)
    direct = "model \u2192 anthropic/claude-haiku-5-5" in strip(tui.out[start:])
    print(("[PASS]" if direct else "[FAIL]") + " /model provider/model still applies the choice")

    # Typed text that names no provider still searches every model.
    start = len(tui.out)
    tui.send("/model gpt", 2.0)
    filtered = "gpt" in strip(tui.out[start:])
    print(("[PASS]" if filtered else "[FAIL]") + " typing still filters every model")
    tui.send("\x15", 0.6)  # ctrl+u: clear the draft

    # Provider step.
    start = len(tui.out)
    tui.send("/model ", 2.5)
    shown = strip(tui.out[start:])
    providers = "Providers" in shown and "current provider" in shown and "anthropic/" in shown
    print(("[PASS]" if providers else "[FAIL]") + " /model lists providers, connected first, with the current one marked")

    # Choosing a provider opens that provider's models.
    start = len(tui.out)
    tui.send("openai\r", 2.5)
    models = strip(tui.out[start:])
    opened = "openai/" in models and "ctx" in models
    print(("[PASS]" if opened else "[FAIL]") + " choosing openai shows only its models")

    # Choosing a model applies it.
    start = len(tui.out)
    tui.send("\r", 2.5)
    applied = "model \u2192 openai/" in strip(tui.out[start:])
    print(("[PASS]" if applied else "[FAIL]") + " choosing a model applies it")

    start = len(tui.out)
    tui.send("/status\r", 2.0)
    status = "model     openai/" in strip(tui.out[start:])
    print(("[PASS]" if status else "[FAIL]") + " /status shows the chosen model")
    tui.send("/exit\r", 1.0)
    tui.close()
    with open("tui-model.txt", "w", encoding="utf-8") as f:
        f.write(tui.text())
    return 0 if direct and filtered and providers and opened and applied and status else 1


PNG_1PX = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
)


def image_blocks(path):
    """Every image block the model was sent, in order."""
    out = []
    if not os.path.exists(path):
        return out
    with open(path, encoding="utf-8") as f:
        for line in f:
            try:
                body = json.loads(line)
            except ValueError:
                continue
            for msg in body.get("messages", []):
                for blk in msg.get("content") or []:
                    if isinstance(blk, dict) and blk.get("type") == "image":
                        out.append(blk)
    return out


def image(binary, workdir):
    """Ctrl+V reads a clipboard image through the platform tool and attaches it."""
    tmpdir = tempfile.mkdtemp(prefix="oi-image-")
    project = os.path.join(tmpdir, "project")
    os.makedirs(project)
    bindir = os.path.join(tmpdir, "bin")
    os.makedirs(bindir)
    with open(os.path.join(bindir, "one.png"), "wb") as f:
        f.write(PNG_1PX)
    # A stand-in for wl-paste: list image/png, then hand the bytes over.
    tool = os.path.join(bindir, "wl-paste")
    with open(tool, "w", encoding="utf-8") as f:
        f.write('#!/bin/sh\nif [ "$1" = "--list-types" ]; then printf "image/png\\n"; else cat "$(dirname "$0")/one.png"; fi\n')
    os.chmod(tool, 0o755)
    mock, record = mock_env(tmpdir, "image-seen")
    env = {
        "OI_MOCK_SCRIPT": mock, "OI_MOCK_RECORD": record, "OI_DB": os.path.join(tmpdir, "oi.db"),
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
        "PATH": bindir + os.pathsep + os.environ.get("PATH", ""),
        "WAYLAND_DISPLAY": "wayland-0", "DISPLAY": "", "TMPDIR": tmpdir,
    }
    tui = Tui([binary], cwd=project, env=env)
    tui.settle()
    tui.send("\x16", 0.9)  # ctrl+v
    draft = strip(tui.out)
    marker = "[image #1]" in draft
    print(("[PASS]" if marker else "[FAIL]") + " ctrl+v puts the attachment marker in the draft")
    saved = glob.glob(os.path.join(tmpdir, "oi-paste-*.png"))
    on_disk = bool(saved) and open(saved[0], "rb").read() == PNG_1PX
    print(("[PASS]" if on_disk else "[FAIL]") + " the clipboard image was saved to a temp file")
    if saved:
        print("  temp file %s" % saved[0])
    # A terminal that pastes an image inline sends OSC 1337; same attachment.
    osc = "\x1b]1337;File=name=paste.png;inline=1:" + base64.b64encode(PNG_1PX).decode() + "\x07"
    tui.send(osc, 0.9)
    inline = "[image #2]" in strip(tui.out)
    print(("[PASS]" if inline else "[FAIL]") + " an inline OSC 1337 image paste attaches too")
    tui.send("describe this\r", 6.0)
    blocks = image_blocks(record)
    sent = any(b.get("source", {}).get("media_type") == "image/png"
               and base64.b64decode(b["source"]["data"]) == PNG_1PX for b in blocks)
    print(("[PASS]" if sent else "[FAIL]") + " the model received the image block")
    print("  image blocks in the request: %d" % len(blocks))
    tui.send("/exit\r", 1.0)
    tui.close()
    with open("tui-image.txt", "w", encoding="utf-8") as f:
        f.write(tui.text())
    return 0 if marker and on_disk and inline and sent else 1


def detail_box(frame, title):
    """The rows of the detail box whose border carries `title`."""
    rows = frame.split("\n")
    start = next((i for i, r in enumerate(rows) if title in r and r.startswith("\u256d")), None)
    if start is None:
        return ""
    out = []
    for r in rows[start:]:
        out.append(r)
        if r.rstrip().endswith("\u256f"):
            break
    return "\n".join(out)


def agents(binary, workdir):
    """Two children: one finishes, one fails. The strip, its key and its detail."""
    tmpdir = tempfile.mkdtemp(prefix="oi-agents-", dir=workdir)
    project = os.path.join(tmpdir, "project")
    os.makedirs(os.path.join(project, "src"))
    with open(os.path.join(project, "src", "auth.zig"), "w", encoding="utf-8") as f:
        f.write("pub fn handleCallback() void {}\n")
    mock = os.path.join(tmpdir, "mock.jsonl")
    record = os.path.join(tmpdir, "mock.rec")
    script = [
        # the parent starts two foreground children in one turn
        {"tools": [
            {"name": "agent", "input": {"type": "explore", "description": "scan the auth flow",
                                        "task": "Find the login callback. Report its file and its function."}},
            {"name": "agent", "input": {"type": "general", "description": "fix the login tests",
                                        "task": "Run the login tests and report what fails."}},
        ]},
        # explore: one tool call, then a slow final answer, so it stays running
        {"agent": "explore", "text": "reading", "tool": "read", "input": {"path": "src/auth.zig"}, "delay_ms": 1500},
        # general: the provider refuses it (400: no retry, so it fails at once)
        {"agent": "general", "error": "the provider refused the request", "status": 400},
        {"agent": "explore", "text": "## Found it\n\nThe callback lives in **src/auth.zig**, in `handleCallback`.", "delay_ms": 6000},
        {"text": "both children reported"},
        # a second delegation, this one asking for a JSON report
        {"tools": [
            {"name": "agent", "input": {"type": "explore", "description": "check the schema",
                                        "task": "Return the JSON the schema asks for.",
                                        "output_schema": {"type": "object", "properties": {"ok": {"type": "boolean"}}}}},
        ]},
        {"agent": "explore", "text": "{\"ok\":true,\"files\":[\"src/auth.zig\"],\"note\":\"the report is one object\"}"},
        {"text": "the schema child reported"},
    ]
    with open(mock, "w", encoding="utf-8") as f:
        for line in script:
            f.write(json.dumps(line) + "\n")
    cfg = os.path.join(tmpdir, "config", "oi")
    os.makedirs(cfg)
    with open(os.path.join(cfg, "config.json"), "w", encoding="utf-8") as f:
        f.write('{"permission_mode":"yolo"}')
    env = {
        "OI_MOCK_SCRIPT": mock, "OI_MOCK_RECORD": record, "OI_DB": os.path.join(tmpdir, "oi.db"),
        "XDG_CONFIG_HOME": os.path.join(tmpdir, "config"),
        "XDG_DATA_HOME": os.path.join(tmpdir, "data"),
    }
    tui = Tui([binary], cwd=project, cols=80, rows=30, env=env)
    tui.settle()
    tui.send("delegate this to two sub-agents\r", 1.2)
    tui.pump(3.0)
    collapsed = screen_dump(tui.out)
    open("tui-agents-strip.txt", "w", encoding="utf-8").write(collapsed)
    row = next((l for l in collapsed.split("\n") if "explore" in l and "general" in l), "")
    print("  strip: %s" % row.strip())
    both = "explore" in row and "general" in row and "\u2502" in row
    print(("[PASS]" if both else "[FAIL]") + " one row holds both children as tabs")
    marks = "\u25c6" in row and "running" not in row
    print(("[PASS]" if marks else "[FAIL]") + " the failed child keeps the error diamond")
    live = any(m in row for m in "\u280b\u2819\u2839\u2838\u283c\u2834\u2826\u2827\u2807\u280f")
    print(("[PASS]" if live else "[FAIL]") + " the running child shows an animated mark")
    key = "ctrl+g" in row
    print(("[PASS]" if key else "[FAIL]") + " the strip names its key")

    # ctrl+g cycles to the second child; enter opens its detail
    tui.send("\x07", 0.8)
    tui.send("\r", 1.2)
    failed = screen_dump(tui.out)
    open("tui-agents-detail-failed.txt", "w", encoding="utf-8").write(failed)
    box = detail_box(failed, "general \u00b7 error")
    opened = "fix the login tests" in box
    print(("[PASS]" if opened else "[FAIL]") + " enter opens the selected child's detail")
    reported = "provider refused" in box
    print(("[PASS]" if reported else "[FAIL]") + " the detail shows the failure as its report")
    tui.send("\x1b", 0.8)  # esc closes

    # the running child finishes on its own; no reload
    tui.pump(8.0)
    tui.settle()
    done = screen_dump(tui.out)
    open("tui-agents-done.txt", "w", encoding="utf-8").write(done)
    row = next((l for l in done.split("\n") if "explore" in l and "general" in l), "")
    print("  strip: %s" % row.strip())
    finished = "\u25cf explore" in row
    print(("[PASS]" if finished else "[FAIL]") + " the finished child turns into a filled dot without a reload")

    # select it back (two children: one step wraps) and read its report
    tui.send("\x07", 0.6)
    tui.send("\r", 1.2)
    report = screen_dump(tui.out)
    open("tui-agents-detail-report.txt", "w", encoding="utf-8").write(report)
    box = detail_box(report, "explore \u00b7 completed")
    head = box != ""
    print(("[PASS]" if head else "[FAIL]") + " the finished child's detail says completed")
    rendered = "Found it" in box and "src/auth.zig" in box and "**" not in box
    print(("[PASS]" if rendered else "[FAIL]") + " the report renders through the Markdown renderer")
    tui.send("\x1b", 0.6)

    # a click on the strip opens the tab under the pointer
    row_y = next((i for i, l in enumerate(report.split("\n")) if "explore" in l and "general" in l), None)
    if row_y is not None:
        tui.send("\x1b[<0;5;%dM\x1b[<0;5;%dm" % (row_y + 1, row_y + 1), 1.2)
    clicked = screen_dump(tui.out)
    open("tui-agents-click.txt", "w", encoding="utf-8").write(clicked)
    open_click = detail_box(clicked, "explore \u00b7 completed") != ""
    print(("[PASS]" if open_click else "[FAIL]") + " a click on a tab opens its detail")
    tui.send("\x1b", 0.6)

    # a JSON report is shown as labelled, pretty-printed text, never a blob
    tui.send("ask one more child for a schema report\r", 1.2)
    tui.pump(3.5)
    tui.settle()
    tui.send("\x07\x07", 1.0)  # two children on: select the third
    tui.send("\r", 1.2)
    json_frame = screen_dump(tui.out)
    open("tui-agents-json.txt", "w", encoding="utf-8").write(json_frame)
    box = detail_box(json_frame, "explore \u00b7 completed")
    labelled = "JSON report \u00b7 shown as text" in box
    print(("[PASS]" if labelled else "[FAIL]") + " a JSON report says it is shown as text")
    pretty = '"ok": true' in box
    print(("[PASS]" if pretty else "[FAIL]") + " the JSON report is pretty printed, not one blob")
    tui.send("\x1b", 0.6)

    # the composer still takes every ordinary key
    tui.send("typed while the strip is up", 1.0)
    draft = screen_dump(tui.out)
    typed = "typed while the strip is up" in draft
    print(("[PASS]" if typed else "[FAIL]") + " typing goes to the composer, not the strip")
    tui.send("\x15", 0.5)  # ctrl+u clears the draft
    tui.send("/exit\r", 1.0)
    tui.close()
    return 0 if (both and marks and live and key and opened and reported and finished and head
                 and rendered and open_click and labelled and pretty and typed) else 1


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    binary = os.path.abspath(sys.argv[1])
    mode = sys.argv[2]
    workdir = os.path.abspath(sys.argv[3] if len(sys.argv) > 3 else ".")
    if mode == "commands":
        return commands(binary, workdir)
    if mode == "queue":
        model = os.environ.get("OI_MODEL", "kenari/hy4-flash")
        return queue(binary, workdir, model)
    if mode == "queued":
        return queued(binary, workdir)
    if mode == "steer":
        return steer(binary, workdir)
    if mode == "busy-slash":
        return busy_slash(binary, workdir)
    if mode == "compose":
        return compose(binary, workdir)
    if mode == "shell":
        return shell(binary, workdir)
    if mode == "undo":
        return undo(binary, workdir)
    if mode == "palette":
        return palette(binary, workdir)
    if mode == "keys":
        return keys(binary, workdir)
    if mode == "question":
        return question(binary, workdir)
    if mode == "thinking":
        return thinking(binary, workdir)
    if mode == "tools":
        return tools(binary, workdir)
    if mode == "resume":
        return resume(binary, workdir)
    if mode == "model":
        return model_picker(binary, workdir)
    if mode == "image":
        return image(binary, workdir)
    if mode == "agents":
        return agents(binary, workdir)
    print(f"unknown mode {mode}")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
