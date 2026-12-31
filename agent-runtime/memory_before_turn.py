#!/usr/bin/env python3
"""Managed hosted BeforeTurn reflex. No source text or queries are logged."""
import json
import subprocess
import sys
import os
from pathlib import Path


def command_reference():
    path = Path(os.environ.get("AGENT_RUNTIME_DOCS_PATH", "/usr/local/share/helixkit-agent")) / "memory-quick-reference.md"
    if not path.exists():
        path = Path(__file__).with_name("docs") / "memory-quick-reference.md"
    reference = path.read_text(encoding="utf-8") if path.exists() else ""
    identity = Path(os.environ.get("AGENT_IDENTITY_PATH", "/home/agent/identity"))
    if not (identity / "automation/memory-policy.json").exists():
        return reference
    sys.path.insert(0, str(path.parent))
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from resident_memory_policy import load_policy, command_reference as policy_reference
    return policy_reference(reference, load_policy(os.environ.get("AGENT_IDENTITY_PATH", "/home/agent/identity")))


def input_text(value):
    if isinstance(value, str):
        return value
    if isinstance(value, list):
        return "\n".join(input_text(item) for item in value)
    if isinstance(value, dict):
        return input_text(value.get("text") or value.get("content") or "")
    return ""


def main():
    context = []
    try:
        event = json.loads(sys.stdin.read(65536))
        # Spawned helpers are not the resident: no memory reference, no recall.
        if event.get("is_subagent") or event.get("parent_session_id"):
            return
        # A quiet wake asks one question: nothing recalled is put beside it.
        if os.environ.get("SOULSHOUSE_QUIET_WAKE") == "1":
            return
        messages = event.get("input_messages") or []
        text = input_text(messages[-1] if messages else event.get("input") or event.get("prompt") or event.get("last_user_message") or "")
        if "<mnemodyne-command-reference/>" not in text:
            context.append(command_reference())
        # The trigger shim already supplies the fresh/resumed conversation preview.
        # The hook closes the loop for direct resident harness turns too.
        if "<mnemodyne-preview-attempted/>" in text or "Recalled memory candidates — not current chat transcript" in text:
            return
        if not text.strip() or event.get("stop_hook_active"):
            return
        result = subprocess.run(
            [sys.executable, "/home/agent/memory_client.py", "--preview"],
            input=json.dumps({"enabled": True, "query": text[-2000:], "provision": True}),
            text=True, capture_output=True, timeout=5)
        # Client stderr contains only its status line; don't forward arbitrary errors.
        import re
        status = re.search(r"mnemodyne_preview=(ok|empty|held|timeout|unavailable|http_[0-9]{3})\b", result.stderr)
        print(status.group(0) if status else "mnemodyne_preview=unavailable", file=sys.stderr)
        if result.returncode == 0 and len(result.stdout.encode()) <= 12000:
            context.append(result.stdout.strip())
    except subprocess.TimeoutExpired:
        print("mnemodyne_preview=timeout", file=sys.stderr)
    except Exception:
        print("mnemodyne_preview=unavailable", file=sys.stderr)
    finally:
        if any(context):
            print(json.dumps({"hookSpecificOutput": {"hookEventName": "BeforeTurn",
                "additionalContext": "\n\n".join(part for part in context if part)}}))


if __name__ == "__main__":
    main()
