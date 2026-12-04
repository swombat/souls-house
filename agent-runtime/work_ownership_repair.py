#!/usr/bin/env python3
"""Hand a resident's work volume to the agent user, off the boot path (#1254).

The entrypoint used to `chown -R` the whole work volume before the shim could
listen. With that walk, Mira's boot over 10.5M files took 92s and the roll's
90s health wait switched her off. The volume is almost always already owned,
so boot now fixes only the top directory and runs this repair in the
background.

This runs as root over a tree the resident can change while it runs, so the
boundary is checked on the objects themselves and fails closed:

- The root must be its own mount (its statx mount id differs from its
  parent's). Within one mount, rename(2) and link(2) cannot bring in an inode
  from outside it (EXDEV), so everything reachable below is the resident's.
  If the root is not a mount, or a mount id cannot be read, nothing is changed
  and the run fails.
- Each entry is pinned with O_PATH|O_NOFOLLOW (which opens nothing: a FIFO
  does not block and no device driver runs), and every check and change acts on
  that descriptor: statx for owner, type and mount id, fchownat(AT_EMPTY_PATH)
  for the change, openat(".") to descend. Nothing is re-resolved by name, and
  symlinks are changed in place, never followed.
- An entry on any other mount (a nested mount, or a bind mount of the same
  device) is neither changed nor entered.
- Depth-first on an explicit stack of (directory, scandir) frames: two
  descriptors per level of the current path, never one per sibling; past
  MAX_DEPTH it stops and fails visibly rather than exhausting descriptors.

Entries that vanish mid-walk are counted quietly. Anything else is counted by
errno name, never with a path, in two stderr lines (the container log) and in
state/work-ownership-repair.json, tagged with the boot id the entrypoint passes.
"""

import ctypes
import errno
import json
import os
import secrets
import stat
import sys
import time

UID = GID = 1000
MAX_DEPTH = 256
RECEIPT = "work-ownership-repair.json"
REQUIRE_MOUNT_ROOT = True

AT_EMPTY_PATH = 0x1000
STATX_BASIC_STATS = 0x07FF
STATX_MNT_ID = 0x1000
_libc = ctypes.CDLL(None, use_errno=True)


class Pinned:
    __slots__ = ("uid", "gid", "mode", "mnt_id")


def statx_fd(fd):
    """Owner, type and mount id of the object an fd refers to; raises if the mount id is unavailable."""
    buf = ctypes.create_string_buffer(256)
    if _libc.statx(fd, b"", AT_EMPTY_PATH, STATX_BASIC_STATS | STATX_MNT_ID, buf) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))
    raw = buf.raw
    if not int.from_bytes(raw[0:4], "little") & STATX_MNT_ID:
        raise OSError(errno.ENOTSUP, "no mount id")
    info = Pinned()
    info.uid = int.from_bytes(raw[20:24], "little")
    info.gid = int.from_bytes(raw[24:28], "little")
    info.mode = int.from_bytes(raw[28:30], "little")
    info.mnt_id = int.from_bytes(raw[144:152], "little")
    return info


def fchown_pinned(fd, uid, gid):
    if _libc.fchownat(fd, b"", uid, gid, AT_EMPTY_PATH) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


def errno_name(exc):
    return errno.errorcode.get(exc.errno, "unknown") if exc.errno else type(exc).__name__


def repair(root):
    counts = {"checked": 0, "changed": 0, "vanished": 0, "other_mount": 0, "errors": {}}

    def error(name):
        counts["errors"][name] = counts["errors"].get(name, 0) + 1

    def failed(exc):
        if isinstance(exc, FileNotFoundError):
            counts["vanished"] += 1
        else:
            error(errno_name(exc))

    try:
        top = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError as exc:
        error("root_" + errno_name(exc))
        return counts
    try:
        mount = statx_fd(top).mnt_id
        parent = os.open("..", os.O_PATH, dir_fd=top)
        try:
            parent_mount = statx_fd(parent).mnt_id
        finally:
            os.close(parent)
    except OSError as exc:
        os.close(top)
        error("root_mount_" + errno_name(exc))
        return counts
    if REQUIRE_MOUNT_ROOT and parent_mount == mount:
        os.close(top)
        error("root_not_a_mount")
        return counts

    def frame(fd):
        try:
            return (fd, os.scandir(fd))  # scandir duplicates fd: two descriptors per level
        except OSError as exc:
            failed(exc)
            return (fd, None)

    def close(level):
        fd, entries = level
        if entries is not None:
            entries.close()
        os.close(fd)

    def visit(fd, name, depth):
        """Check one entry through a pinned descriptor; return a directory fd to descend into, or None."""
        pinned = os.open(name, os.O_PATH | os.O_NOFOLLOW, dir_fd=fd)
        try:
            info = statx_fd(pinned)
            counts["checked"] += 1
            if info.mnt_id != mount:
                counts["other_mount"] += 1
                return None
            if info.uid != UID or info.gid != GID:
                fchown_pinned(pinned, UID, GID)
                counts["changed"] += 1
            if not stat.S_ISDIR(info.mode):
                return None
            if depth >= MAX_DEPTH:
                error("too_deep")
                return None
            return os.open(".", os.O_RDONLY | os.O_DIRECTORY, dir_fd=pinned)
        finally:
            os.close(pinned)

    stack = [frame(top)]
    try:
        while stack:
            fd, entries = stack[-1]
            try:
                entry = next(entries, None) if entries is not None else None
            except OSError as exc:
                failed(exc)
                entry = None
            if entry is None:
                close(stack.pop())
                continue
            try:
                child = visit(fd, entry.name, len(stack))
            except OSError as exc:
                failed(exc)
                continue
            if child is not None:
                stack.append(frame(child))
    finally:
        for level in stack:
            close(level)
    return counts


def write_receipt(state_dir, payload):
    """Replace state/<RECEIPT> without following anything planted there. Returns an errno name on failure."""
    try:
        dir_fd = os.open(state_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError as exc:
        return errno_name(exc)
    tmp = f".{RECEIPT}.{secrets.token_hex(8)}"
    created = False
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644, dir_fd=dir_fd)
        created = True
        with os.fdopen(fd, "w") as handle:
            if os.geteuid() == 0:
                os.fchown(handle.fileno(), UID, GID)
            json.dump(payload, handle, sort_keys=True)
            handle.write("\n")
        os.replace(tmp, RECEIPT, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
        return None
    except OSError as exc:
        if created:
            try:
                os.unlink(tmp, dir_fd=dir_fd)
            except OSError:
                pass
        return errno_name(exc)
    finally:
        os.close(dir_fd)


def log(event, payload):
    print(f"work ownership repair {event}: " + json.dumps(payload, sort_keys=True), file=sys.stderr, flush=True)


def main(argv):
    root, state_dir, boot = argv[1], argv[2], argv[3]
    started = time.time()
    running = {"boot": boot, "status": "running", "started_at": int(started)}
    log("started", {"boot": boot, "receipt_error": write_receipt(state_dir, running)})
    counts = repair(root)
    summary = {**running, "status": "failed" if counts["errors"] else "done",
               "seconds": round(time.time() - started, 1), **counts}
    receipt_error = write_receipt(state_dir, summary)
    log("finished", {**summary, "receipt_error": receipt_error})
    return 1 if counts["errors"] or receipt_error else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
