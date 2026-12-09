"""Bootstrap only for new house-managed GitHub imports, never legacy homes.

The Rails approval is the authority, not an editable project-trust database.
This guard runs before repository hooks/sync. It does not kill existing code
or promise that resident-held credentials can be recalled.
"""
import io
import json
import os
from pathlib import Path
import subprocess
import urllib.error
import urllib.parse
import urllib.request

import imported_home


class RefuseRedirects(urllib.request.HTTPRedirectHandler):
    """Never follow a redirect: the request carries the house credential, and
    urllib would re-send it to whatever origin the Location names."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        target = urllib.parse.urlsplit(newurl).netloc or newurl
        message = (f"refused to follow a redirect ({code}) to {target} with the house credential; "
                   "check SOULSHOUSE_APP_URL")
        # The message is the body too, so handlers that print error.read() show it.
        raise urllib.error.HTTPError(req.full_url, code, message, headers, io.BytesIO(message.encode()))


NO_REDIRECT_OPENER = urllib.request.build_opener(RefuseRedirects)


class Refused(Exception):
    """A refusal this helper names in its own words: never a response body,
    token, configuration or repository text (#1279). An operator reading the
    one line can tell the house's answer from the home's ownership."""


def fetch_approval():
    base = os.environ.get("SOULSHOUSE_APP_URL", "").rstrip("/")
    token = os.environ.get("SOULSHOUSE_BEARER_TOKEN", "")
    if not base or not token:
        raise ValueError("Managed import bootstrap requires its house approval endpoint")
    request = urllib.request.Request(
        base + "/api/v1/agent/github_import_approval",
        headers={"Authorization": "Bearer " + token},
    )
    with NO_REDIRECT_OPENER.open(request, timeout=15) as response:
        raw = response.read(65537)
    if len(raw) > 65536:
        raise ValueError("Oversized approval response")
    return json.loads(raw)


def check(fetch=fetch_approval):
    if not os.environ.get("SOULSHOUSE_GITHUB_IMPORT_ID"):
        return False
    root, manifest = imported_home.validate()
    try:
        result = fetch()
    except urllib.error.HTTPError as error:
        raise Refused(f"the house refused this resident's key for its approval (HTTP {error.code})") from None
    except urllib.error.URLError:
        raise Refused("the house could not be reached for this resident's approval") from None
    expected = {
        "import_id": os.environ["SOULSHOUSE_GITHUB_IMPORT_ID"],
        "credential_fingerprint": os.environ.get("SOULSHOUSE_GITHUB_IMPORT_FINGERPRINT"),
        "repository": os.environ.get("SOULSHOUSE_GITHUB_IMPORT_REPOSITORY"),
        "branch": os.environ.get("SOULSHOUSE_GITHUB_IMPORT_BRANCH"),
        "portable_home_id": os.environ.get("SOULSHOUSE_PORTABLE_HOME_ID"),
        "home_profile": "portable_v1",
    }
    if result.get("approved") is not True or any(not value or result.get(key) != value for key, value in expected.items()):
        raise ValueError("Managed GitHub import approval changed; reapproval is required")
    if manifest["identity_id"] != expected["portable_home_id"]:
        raise ValueError("Managed import identity changed")
    if (result.get('sync_strategy', 'existing') != imported_home.sync_strategy() or
            result.get('sync_configuration', {}) != json.loads(os.environ.get('SOULSHOUSE_HOME_SYNC_CONFIGURATION', '{}'))):
        raise ValueError('Managed import sync selection changed')
    # Git configuration is host-generated, not copied from another installation.
    # credential.useHttpPath limits helper matching, not arbitrary resident code.
    commands = [
        ["remote", "set-url", "origin", "https://github.com/" + expected["repository"] + ".git"],
        ["config", "credential.useHttpPath", "true"],
        ["config", "--replace-all", "credential.helper", "!python3 /home/agent/github_import_credential.py"],
    ]
    for args in commands:
        try:
            subprocess.run(["git", "-c", "core.hooksPath=/dev/null", *args], cwd=root,
                           check=True, capture_output=True, timeout=10)
        except subprocess.CalledProcessError as error:
            if b"dubious ownership" in (error.stderr or b""):
                raise Refused(f"the home at {root} is not owned by the agent user, so git refuses to work in it") from None
            raise Refused(f"git could not configure the home at {root} (exit {error.returncode})") from None
    return True


def main(fetch=fetch_approval):
    try:
        check(fetch)
    except Refused as error:
        raise SystemExit(f"Managed GitHub import bootstrap refused: {error}")
    except Exception:
        # No upstream response, configuration, token or repository script text.
        raise SystemExit("Managed GitHub import bootstrap refused; check house approval")


if __name__ == "__main__":
    main()
