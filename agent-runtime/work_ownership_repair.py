#!/usr/bin/env python3
"""Hand a resident's work volume to the agent user, off the boot path (#1254).

The entrypoint used to `chown -R` the whole work volume before the shim could
listen. On a 10.5M-file volume that took longer than the roll's health wait and
the resident was switched off. The volume is almost always already owned, so
boot now fixes only the top directory and runs this repair in the background.

This runs as root over a tree the resident can change while it runs, so it
never re-resolves a pathname: every stat, chown and descent is relative to an
open directory descriptor, symlinks are never followed, a directory is only
entered if the opened descriptor is the inode that was inspected, and the walk
stays on the root's filesystem.

Files that vanish mid-walk are expected and counted quietly. Any other error is
counted by errno name, never with a path, in the summary line written to the
container log and in state/work-ownership-repair.json.
"""

import errno
import json
import os
import stat
import sys
import time

UID = GID = 1000
RECEIPT = "work-ownership-repair.json"


def repair(root):
    counts = {"checked": 0, "changed": 0, "vanished": 0, "errors": {}}

    def failed(exc):
        if isinstance(exc, FileNotFoundError):
            counts["vanished"] += 1
        else:
            name = errno.errorcode.get(exc.errno, "unknown") if exc.errno else type(exc).__name__
            counts["errors"][name] = counts["errors"].get(name, 0) + 1

    try:
        top = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError as exc:
        failed(exc)
        return counts
    device = os.fstat(top).st_dev
    pending = [top]
    while pending:
        fd = pending.pop()
        try:
            with os.scandir(fd) as entries:
                names = [entry.name for entry in entries]
        except OSError as exc:
            failed(exc)
            names = []
        for name in names:
            try:
                st = os.stat(name, dir_fd=fd, follow_symlinks=False)
                counts["checked"] += 1
                if st.st_uid != UID or st.st_gid != GID:
                    os.chown(name, UID, GID, dir_fd=fd, follow_symlinks=False)
                    counts["changed"] += 1
                if not stat.S_ISDIR(st.st_mode) or st.st_dev != device:
                    continue
                child = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                opened = os.fstat(child)
                if (opened.st_dev, opened.st_ino) != (st.st_dev, st.st_ino):
                    # Swapped between the look and the open: leave it for the next boot.
                    os.close(child)
                    counts["vanished"] += 1
                    continue
                pending.append(child)
            except OSError as exc:
                failed(exc)
        os.close(fd)
    return counts


def write_receipt(state_dir, payload):
    """Replace state/<RECEIPT> without following anything the resident planted there."""
    try:
        dir_fd = os.open(state_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return
    tmp = f".{RECEIPT}.{os.getpid()}"
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644, dir_fd=dir_fd)
        with os.fdopen(fd, "w") as handle:
            if os.geteuid() == 0:
                os.fchown(handle.fileno(), UID, GID)
            json.dump(payload, handle)
            handle.write("\n")
        os.replace(tmp, RECEIPT, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
    except OSError:
        try:
            os.unlink(tmp, dir_fd=dir_fd)
        except OSError:
            pass
    finally:
        os.close(dir_fd)


def main(argv):
    root, state_dir = argv[1], argv[2]
    started = time.time()
    write_receipt(state_dir, {"status": "running", "started_at": int(started)})
    counts = repair(root)
    status = "failed" if counts["errors"] else "done"
    summary = {"status": status, "started_at": int(started),
               "seconds": round(time.time() - started, 1), **counts}
    write_receipt(state_dir, summary)
    print("work ownership repair: " + json.dumps(summary, sort_keys=True), file=sys.stderr, flush=True)
    return 1 if counts["errors"] else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
