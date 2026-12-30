#!/usr/bin/env python3
"""Run the resident's own ~/state/on-boot.sh once, when their container starts.

Every process a resident starts dies with its container. A session_start hook
brings one back only when the resident next wakes, which can be most of a day
(jXQyOJ). This runs their script at boot instead (YMxgQJ).

The script lives in state, not identity, so an imported repository can't bring
boot code with it. The entrypoint starts this as `agent`, in the background,
after the import approval and trust checks. Nothing here can delay or fail a
boot: the entrypoint doesn't wait, and every problem ends in a log line.

- The script gets the same environment filter as the resident's tool shell, so
  provider keys the house holds don't reach it (trigger_shim.shell_env_excludes).
- It is first in line if the container runs out of memory, ahead of the shim.
- A script that takes the container down (a `pkill python3` also matches the
  shim) would otherwise loop for ever, with the resident unreachable to fix it.
  After MAX_STARTS starts in WINDOW_SECONDS it is skipped, and the log says so.
  If the starts can't be counted it is skipped too.
"""

import os
from pathlib import Path
import subprocess
import sys
import time

SCRIPT = "on-boot.sh"
LOG = "on-boot.log"
STARTS = "on-boot.starts"
MAX_STARTS = 3
WINDOW_SECONDS = 600
OOM_SCORE_ADJ = 500
ALLOWED_KEYS = frozenset({"OPENROUTER_API_KEY"})


def script_env(environ):
    """The environment without the names trigger_shim hides from tool shells."""
    def hidden(name):
        upper = name.upper()
        return (("KEY" in upper and name not in ALLOWED_KEYS)
                or "SECRET" in upper or upper == "TRIGGER_BEARER_TOKEN")
    return {name: value for name, value in environ.items() if not hidden(name)}


def recent_starts(path, now):
    try:
        lines = path.read_text(errors="replace").splitlines()
    except FileNotFoundError:
        return []
    starts = [int(line) for line in lines if line.isascii() and line.isdecimal()]
    return [start for start in starts if now - WINDOW_SECONDS < start <= now]


def claim_start(state, now):
    """Record this start, or say why the script must not run.

    The count is the only thing that stops a restart loop, so a start that
    can't be counted doesn't happen.
    """
    path = state / STARTS
    try:
        starts = recent_starts(path, now)
        if len(starts) >= MAX_STARTS:
            again = time.strftime("%H:%M:%S %Z", time.localtime(starts[-MAX_STARTS] + WINDOW_SECONDS))
            return (f"it was started {len(starts)} times in the last {WINDOW_SECONDS // 60} minutes, so it may be "
                    f"what keeps restarting this container. The house won't try again by itself: check the script, "
                    f"then run it by hand. A restart after {again} will run it")
        # Replaced whole, so a full disk can't empty the count it had.
        fresh = state / f"{STARTS}.new"
        fresh.write_text("".join(f"{start}\n" for start in [*starts, now]))
        os.replace(fresh, path)
    except OSError as error:
        return (f"the house could not count its starts in {STARTS} ({error.strerror}), and that count is what stops "
                f"a restart loop. Fix that, then run it by hand")
    return None


def open_log(path, fresh):
    if fresh:
        path.unlink(missing_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    os.fchmod(fd, 0o600)
    return fd


def note(fd, text):
    line = f"[souls.house {time.strftime('%Y-%m-%d %H:%M:%S %Z')}] {text}\n"
    try:
        os.write(fd, line.encode())
    except OSError:
        pass  # A full disk must not keep the script from running.


def prefer_for_oom():
    try:
        Path("/proc/self/oom_score_adj").write_text(str(OOM_SCORE_ADJ))
    except OSError:
        pass


def run(home, environ):
    state = home / "state"
    script = state / SCRIPT
    if not script.is_file():
        return None

    refusal = claim_start(state, int(time.time()))
    try:
        # A skipped boot adds to the log: what the last start said is the clue.
        fd = open_log(state / LOG, fresh=refusal is None)
    except OSError as error:
        print(f"on-boot: no log ({error.strerror}); output is discarded", file=sys.stderr)
        fd = os.open(os.devnull, os.O_WRONLY)
    if refusal:
        note(fd, f"skipped {SCRIPT}: {refusal}.")
        print(f"on-boot: skipped: {refusal}", file=sys.stderr)
        return None

    note(fd, f"starting {SCRIPT}")
    prefer_for_oom()
    began = time.monotonic()
    try:
        code = subprocess.call(["bash", str(script)], cwd=home, env=script_env(environ),
                               stdin=subprocess.DEVNULL, stdout=fd, stderr=fd, start_new_session=True)
    except (OSError, ValueError) as error:
        note(fd, f"could not start {SCRIPT}: {error}")
        return None
    ending = f"was killed by signal {-code}" if code < 0 else f"exited with code {code}"
    note(fd, f"{SCRIPT} {ending} after {time.monotonic() - began:.0f}s")
    return code


if __name__ == "__main__":
    run(Path.home(), os.environ)
