#!/usr/bin/env python3
"""Drive the oi full-screen UI on a real pty and dump what it drew.

The TUI needs a controlling terminal, which a pipe cannot fake, so this is the
only way to exercise it without a human at a keyboard. Run it inside WSL (or any
Unix) where `oi` is a Linux binary:

    python3 tui_smoke.py ./oi commands
    python3 tui_smoke.py ./oi queue
    python3 tui_smoke.py ./oi steer
    python3 tui_smoke.py ./oi compose
    python3 tui_smoke.py ./oi shell
    python3 tui_smoke.py ./oi keys
    python3 tui_smoke.py ./oi question

`commands` walks the slash commands added this week. `queue` starts a slow turn,
types a second message while it runs, and checks that it was sent afterwards.
`steer` starts a slow turn, types during it, presses enter, and checks that the
running turn's next request carried the text while nothing was queued.
`compose` opens the draft in $EDITOR and sends what the editor wrote. `shell`
runs a `!` command and checks that the model saw nothing. `keys` moves the
editor handoff to `ctrl+x v` through the project config. `question` answers the
question tool's dialog on 80 columns: an option, then a typed answer.
"""

import fcntl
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

ANSI = re.compile(rb"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\a]*\a|\x1b[()][A-Z0-9]|\x1b[=>]")


def strip(raw: bytes) -> str:
    text = ANSI.sub(b"", raw).decode("utf-8", "replace")
    return text.replace("\r", "")


class Tui:
    def __init__(self, argv, cols=120, rows=40, cwd=None, env=None):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            if cwd:
                os.chdir(cwd)
            os.environ.update(env or {})
            os.environ.setdefault("TERM", "xterm-256color")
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
    if mode == "steer":
        return steer(binary, workdir)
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
    print(f"unknown mode {mode}")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
