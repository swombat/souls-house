"""Defensive, bounded sampling of explicitly selected resident-home files."""

from __future__ import annotations

from dataclasses import dataclass
import os
from pathlib import Path
import stat
import unicodedata


MAX_PATH_BYTES = 1024
MAX_COMPONENT_BYTES = 255
MAX_COMPONENTS = 32
MAX_SAMPLE_BYTES = 1024 * 1024

# These are state/credential locations even when a caller supplies a
# non-hidden spelling. Hidden components are rejected separately.
_FORBIDDEN_COMPONENTS = frozenset(
    {
        "auth",
        "authentication",
        "api-keys",
        "api_keys",
        "certificates",
        "certs",
        "credential",
        "credentials",
        "gpg",
        "identity",
        "key",
        "keys",
        "keyring",
        "keyrings",
        "oauth",
        "passwords",
        "private",
        "private-keys",
        "private_keys",
        "secret",
        "secrets",
        "session",
        "sessions",
        "ssh",
        "state",
        "token",
        "tokens",
    }
)


@dataclass(frozen=True)
class Observation:
    status: str
    data: bytes | None


def validate_path(relative_path: str) -> tuple[str, ...]:
    """Return safe POSIX path components or raise ``ValueError``."""
    if not isinstance(relative_path, str) or not relative_path:
        raise ValueError("path must be a non-empty string")
    try:
        encoded = relative_path.encode("utf-8", "strict")
    except UnicodeEncodeError as exc:
        raise ValueError("path is not valid UTF-8") from exc
    if len(encoded) > MAX_PATH_BYTES:
        raise ValueError("path is too long")
    if relative_path.startswith("/") or "\\" in relative_path:
        raise ValueError("path must be a relative POSIX path")
    if any(unicodedata.category(char) == "Cc" for char in relative_path):
        raise ValueError("control characters are not allowed")

    components = tuple(relative_path.split("/"))
    if len(components) > MAX_COMPONENTS:
        raise ValueError("too many path components")
    for component in components:
        if not component or component in {".", ".."}:
            raise ValueError("path is not canonical")
        try:
            component_size = len(component.encode("utf-8", "strict"))
        except UnicodeEncodeError as exc:
            raise ValueError("component is not valid UTF-8") from exc
        if component_size > MAX_COMPONENT_BYTES:
            raise ValueError("path component is too long")
        if component.startswith("."):
            raise ValueError("hidden path components are not allowed")
        if component.casefold() in _FORBIDDEN_COMPONENTS:
            raise ValueError("credential and state paths are not allowed")
    return components


def _identity(info: os.stat_result) -> tuple[int, int, int]:
    return info.st_dev, info.st_ino, stat.S_IFMT(info.st_mode)


def _stable(info: os.stat_result) -> tuple[int, ...]:
    return (
        info.st_dev,
        info.st_ino,
        info.st_mode,
        info.st_nlink,
        info.st_size,
        info.st_mtime_ns,
        info.st_ctime_ns,
    )


def _revalidate_directories(
    home: Path,
    root_fd: int,
    root_info: os.stat_result,
    components: tuple[str, ...],
    expected: list[os.stat_result],
) -> bool:
    """Check that the path still names the directory chain used for sampling."""
    current_fd = os.dup(root_fd)
    try:
        if _identity(os.fstat(current_fd)) != _identity(root_info):
            return False
        try:
            current_root = os.stat(os.fspath(home), follow_symlinks=False)
        except OSError:
            return False
        if _identity(current_root) != _identity(root_info):
            return False
        for name, info in zip(components, expected):
            try:
                next_fd = os.open(
                    name,
                    os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                    dir_fd=current_fd,
                )
            except OSError:
                return False
            os.close(current_fd)
            current_fd = next_fd
            actual = os.fstat(current_fd)
            if _identity(actual) != _identity(info):
                return False
        return True
    finally:
        os.close(current_fd)


def sample_file(
    home: Path, relative_path: str, *, max_bytes: int
) -> Observation:
    """Read at most ``max_bytes`` from a regular, single-link file below home.

    ``missing`` is reserved for an absent path component. All policy violations,
    races, symlinks, and I/O failures are reported as ``unavailable``.
    """
    components = validate_path(relative_path)
    if (
        isinstance(max_bytes, bool)
        or not isinstance(max_bytes, int)
        or max_bytes < 0
        or max_bytes > MAX_SAMPLE_BYTES
    ):
        raise ValueError(f"max_bytes must be between 0 and {MAX_SAMPLE_BYTES}")

    root_fd = -1
    directory_fds: list[int] = []
    file_fd = -1
    try:
        root_fd = os.open(
            os.fspath(home),
            os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
        )
        root_info = os.fstat(root_fd)
        if not stat.S_ISDIR(root_info.st_mode):
            return Observation("unavailable", None)
        directory_fds.append(os.dup(root_fd))
        directory_info: list[os.stat_result] = []

        def absent(name: str) -> Observation:
            if _revalidate_directories(home, root_fd, root_info, components, directory_info):
                try:
                    os.stat(name, dir_fd=directory_fds[-1], follow_symlinks=False)
                except FileNotFoundError:
                    return Observation("missing", None)
            return Observation("unavailable", None)

        for component in components[:-1]:
            try:
                next_fd = os.open(
                    component,
                    os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                    dir_fd=directory_fds[-1],
                )
            except FileNotFoundError:
                return absent(component)
            info = os.fstat(next_fd)
            if not stat.S_ISDIR(info.st_mode) or info.st_dev != root_info.st_dev:
                os.close(next_fd)
                return Observation("unavailable", None)
            directory_fds.append(next_fd)
            directory_info.append(info)

        try:
            file_fd = os.open(
                components[-1],
                os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC,
                dir_fd=directory_fds[-1],
            )
        except FileNotFoundError:
            return absent(components[-1])

        before = os.fstat(file_fd)
        if (
            not stat.S_ISREG(before.st_mode)
            or before.st_nlink != 1
            or before.st_dev != root_info.st_dev
            or before.st_size > max_bytes
        ):
            return Observation("unavailable", None)

        # Verify the opened name still resolves to this inode without following
        # a replacement symlink. Directory descriptors anchor every lookup.
        try:
            named = os.stat(
                components[-1], dir_fd=directory_fds[-1], follow_symlinks=False
            )
        except OSError:
            return Observation("unavailable", None)
        if _identity(named) != _identity(before):
            return Observation("unavailable", None)

        chunks: list[bytes] = []
        remaining = max_bytes
        while remaining:
            chunk = os.read(file_fd, min(remaining, 64 * 1024))
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)

        after = os.fstat(file_fd)
        try:
            named_after = os.stat(
                components[-1], dir_fd=directory_fds[-1], follow_symlinks=False
            )
        except OSError:
            return Observation("unavailable", None)
        if (
            _stable(before) != _stable(after)
            or _stable(named_after) != _stable(after)
            or max_bytes - remaining != after.st_size
            or not _revalidate_directories(
                home, root_fd, root_info, components, directory_info
            )
        ):
            return Observation("unavailable", None)
        return Observation("present", b"".join(chunks))
    except (OSError, ValueError):
        return Observation("unavailable", None)
    finally:
        if file_fd >= 0:
            os.close(file_fd)
        for fd in directory_fds:
            os.close(fd)
        if root_fd >= 0:
            os.close(root_fd)
