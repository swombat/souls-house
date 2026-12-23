"""One operation on a paired computer, through the house. Shared by
soulshouse-computer and soulshouse-browser."""
import io
import json
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request

MAX_BYTES = 8 * 1024 * 1024
ACTIVE = ("pending", "dispatched")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        target = urllib.parse.urlsplit(newurl).netloc or newurl
        message = (f"refused to follow a redirect ({code}) to {target} with the house credential; "
                   "check SOULSHOUSE_APP_URL")
        raise urllib.error.HTTPError(req.full_url, code, message, headers, io.BytesIO(message.encode()))


class House:
    def __init__(self, base, token):
        self.base = base.rstrip("/")
        self.token = token
        self.opener = urllib.request.build_opener(NoRedirect)

    def call(self, method, path, payload=None, raw=None):
        content_type = "application/octet-stream" if raw is not None else "application/json"
        data = raw if raw is not None else (json.dumps(payload).encode() if payload is not None else None)
        request = urllib.request.Request(
            self.base + path,
            data=data,
            headers={"Authorization": f"Bearer {self.token}", "Content-Type": content_type, "Accept": "application/json"},
            method=method,
        )
        with self.opener.open(request, timeout=60) as response:
            return response.read(MAX_BYTES + 1), response.headers.get("Content-Type", "")


def checked(value, what):
    if not re.fullmatch(r"[A-Za-z0-9]+", value):
        raise ValueError(f"Invalid {what}")
    return value


def from_environment():
    """The house as this resident, or None when the runtime gave no address or token."""
    base = os.environ.get("SOULSHOUSE_APP_URL") or os.environ.get("HELIXKIT_APP_URL")
    token = os.environ.get("SOULSHOUSE_BEARER_TOKEN") or os.environ.get("HELIXKIT_BEARER_TOKEN")
    return House(base, token) if base and token else None


def operations_path(computer):
    return f"/api/v1/companion_devices/{checked(computer, 'computer id')}/operations"


def settle(house, root, operation, wait):
    """Poll until the operation is over or `wait` seconds pass; returns its latest state."""
    deadline = time.monotonic() + wait
    while operation["state"] in ACTIVE and time.monotonic() < deadline:
        time.sleep(0.5)
        body, _ = house.call("GET", f"{root}/{operation['id']}")
        operation = json.loads(body)
    return operation


def fetch_result(house, root, op_id):
    """The result bytes and content type. The house hands them over once."""
    result, content_type = house.call("GET", f"{root}/{op_id}/body")
    if len(result) > MAX_BYTES:
        raise ValueError("Result exceeds 8 MiB")
    return result, content_type
