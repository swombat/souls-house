#!/usr/bin/env python3
"""Hand a resident's work volume to the agent user, off the boot path (#1254).

The entrypoint used to `chown -R` the whole work volume before the shim could
listen. With that walk, Mira's boot over 10.5M files took 92s and the roll's
90s health wait switched her off. The volume is almost always already owned,
so boot now fixes only the top directory and runs this repair in the
background.

This runs as root over a tree the resident can change while it runs.

- Never re-resolves a pathname. Every look, open and chown is relative to an
  open directory descriptor, and symlinks are never followed.
- Mutates only what it inspected. A directory or file is reopened with
  O_PATH|O_NOFOLLOW and changed through that descriptor only if it is still the
  same inode. A symlink is changed in place (lchown) by name in its pinned
  parent.
- Stays inside the work mount. Entries on another device, and any mount point
  below the root (mounts are fixed by the container runtime before boot; the
  resident cannot add them), are neither changed nor entered. Within one mount,
  rename(2) and link(2) cannot bring in an inode from outside it (EXDEV), so
  whatever sits at a name in a pinned directory is still part of the work
  volume, which belongs to the resident by design.
- Walks depth-first with an explicit stack, holding two descriptors per level
  of the current path (the directory and its scandir), never one per sibling,
  and gives up visibly past MAX_DEPTH levels rather than exhausting them.

Files that vanish mid-walk are counted quietly. Anything else, including a
missing root, is counted by errno name, never with a path, in one summary
line on stderr (the container log) and in state/work-ownership-repair.json.
"""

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


def errno_name(exc):
    return errno.errorcode.get(exc.errno, "unknown") if exc.errno else type(exc).__name__


def mount_points_below(root):
    """(dev, ino) of every mount point strictly below root, from mountinfo."""
    prefix = os.path.realpath(root).rstrip("/") + "/"
    found = set()
    try:
        with open("/proc/self/mountinfo") as handle:
            for line in handle:
                point = line.split()[4].encode().decode("unicode_escape")
                if point.startswith(prefix):
                    try:
                        st = os.stat(point, follow_symlinks=False)
                        found.add((st.st_dev, st.st_ino))
                    except OSError:
                        pass
    except OSError:
        pass
    return found


def repair(root):
    counts = {"checked": 0, "changed": 0, "vanished": 0, "errors": {}}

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
    device = os.fstat(top).st_dev
    mounts = mount_points_below(root)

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
        """Check one entry; return a directory fd to descend into, or None."""
        st = os.stat(name, dir_fd=fd, follow_symlinks=False)
        counts["checked"] += 1
        if st.st_dev != device or (st.st_dev, st.st_ino) in mounts:
            return None
        wrong = st.st_uid != UID or st.st_gid != GID
        if stat.S_ISLNK(st.st_mode):
            if wrong:
                os.chown(name, UID, GID, dir_fd=fd, follow_symlinks=False)
                counts["changed"] += 1
            return None
        is_dir = stat.S_ISDIR(st.st_mode)
        if not wrong and not is_dir:
            return None
        # O_PATH opens no file: a FIFO does not block and no device driver runs.
        pinned = os.open(name, os.O_PATH | os.O_NOFOLLOW, dir_fd=fd)
        try:
            now = os.fstat(pinned)
            if (now.st_dev, now.st_ino) != (st.st_dev, st.st_ino):
                counts["vanished"] += 1  # swapped since the look; the next boot's walk gets it
                return None
            if wrong:
                os.chown(f"/proc/self/fd/{pinned}", UID, GID)
                counts["changed"] += 1
            if not is_dir:
                return None
            if depth >= MAX_DEPTH:
                error("too_deep")
                return None
            return os.open(f"/proc/self/fd/{pinned}", os.O_RDONLY | os.O_DIRECTORY)
        finally:
            os.close(pinned)

    stack = [frame(top)]
    try:
        while stack:
            fd, entries = stack[-1]
            entry = next(entries, None) if entries is not None else None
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
