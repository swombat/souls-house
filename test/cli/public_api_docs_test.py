"""Contract tests locking public/ai/api.md and public/ai/cli.md to config/routes.rb, ApiUsageCard.svelte, and public/cli/souls."""

from __future__ import annotations

import argparse
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
ROUTES_RB = REPO_ROOT / "config" / "routes.rb"
API_MD = REPO_ROOT / "public" / "ai" / "api.md"
CLI_MD = REPO_ROOT / "public" / "ai" / "cli.md"
API_CARD = REPO_ROOT / "app" / "frontend" / "lib" / "components" / "api_keys" / "ApiUsageCard.svelte"
SOULS_CLI = REPO_ROOT / "public" / "cli" / "souls"

HTTP_VERBS = ("GET", "POST", "PATCH", "PUT", "DELETE")


def normalize_api_path(raw_path: str) -> str:
    """Normalize /api/v1/... paths by stripping query strings and replacing placeholders with :*."""
    path = raw_path.strip().split("?", 1)[0].split("#", 1)[0].rstrip(".,;)`'\"")
    path = re.sub(r"^https?://[^/]+", "", path)
    path = re.sub(r"^\$[A-Z0-9_]+", "", path)
    path = re.sub(r"\{[^}]+\}", ":*", path)
    path = re.sub(r"<[^>]+>", ":*", path)
    path = re.sub(r":[a-zA-Z0-9_]+", ":*", path)
    path = re.sub(r"/+$", "", path)
    return path


def _parse_symbol_list(expr: str) -> list[str]:
    m = re.search(r"%i\[([^\]]*)\]", expr)
    if m:
        return m.group(1).split()
    m = re.search(r"\[([^\]]*)\]", expr)
    if m:
        return [item.strip().lstrip(":") for item in m.group(1).split(",") if item.strip()]
    m = re.search(r":([a-zA-Z0-9_]+)", expr)
    if m:
        return [m.group(1)]
    return []


def extract_declared_api_v1_routes(routes_text: str) -> set[tuple[str, str]]:
    """Parse namespace :api -> namespace :v1 in config/routes.rb into (VERB, normalized_path) pairs."""
    routes: set[tuple[str, str]] = set()
    lines = routes_text.splitlines()
    stack: list[tuple[int, str, str, str]] = []
    in_api = False
    api_indent: int | None = None

    i = 0
    while i < len(lines):
        raw = lines[i]
        stripped = raw.split("#", 1)[0].rstrip()
        if not stripped.strip():
            i += 1
            continue
        indent = len(raw) - len(raw.lstrip())
        while stripped.endswith((",", "\\")) and i + 1 < len(lines):
            i += 1
            nxt = lines[i].split("#", 1)[0].strip()
            stripped = f"{stripped} {nxt}"
        s = stripped.strip()

        if not in_api:
            if s == "namespace :api do":
                in_api = True
                api_indent = indent
                stack = [(indent, "namespace", "/api", "/api")]
            i += 1
            continue

        if stack and indent <= stack[-1][0] and s == "end":
            popped = stack.pop()
            if popped[0] == api_indent:
                in_api = False
            i += 1
            continue

        cur_kind = stack[-1][1]
        cur_prefix = stack[-1][2]
        cur_member = stack[-1][3]

        m_ns = re.match(r"^namespace\s+:([a-zA-Z0-9_]+)\s+do$", s)
        if m_ns:
            p = f"{cur_member}/{m_ns.group(1)}"
            stack.append((indent, "namespace", p, p))
            i += 1
            continue

        if s.startswith("scope ") and s.endswith(" do"):
            rest = s[len("scope ") : -len(" do")].strip()
            seg_m = re.match(r'^["\':]([a-zA-Z0-9_/]+)["\']?(?:\s*,|$)', rest)
            seg = seg_m.group(1).strip("/") if seg_m else ""
            p = f"{cur_member}/{seg}" if seg else cur_member
            stack.append((indent, "scope", p, p))
            i += 1
            continue

        if s == "member do":
            stack.append((indent, "member", cur_member, cur_member))
            i += 1
            continue

        if s == "collection do":
            stack.append((indent, "collection", cur_prefix, cur_prefix))
            i += 1
            continue

        m_res = re.match(r"^(resources|resource)\s+:([a-zA-Z0-9_]+)(.*)$", s)
        if m_res:
            kind, name, rest = m_res.groups()
            has_do = rest.endswith(" do")
            opts = rest[: -len(" do")] if has_do else rest
            path_m = re.search(r'path:\s*["\']([^"\']+)["\']', opts)
            seg = path_m.group(1).strip("/") if path_m else name
            coll_path = f"{cur_member}/{seg}"
            if kind == "resources":
                default_actions = ["index", "create", "show", "update", "destroy"]
                mem_path = f"{coll_path}/:*"
            else:
                default_actions = ["show", "create", "update", "destroy"]
                mem_path = coll_path
            only_m = re.search(r"only:\s*(%i\[[^\]]*\]|\[[^\]]*\]|:[a-zA-Z0-9_]+)", opts)
            except_m = re.search(r"except:\s*(%i\[[^\]]*\]|\[[^\]]*\]|:[a-zA-Z0-9_]+)", opts)
            if only_m:
                actions = _parse_symbol_list(only_m.group(1))
            elif except_m:
                excluded = set(_parse_symbol_list(except_m.group(1)))
                actions = [a for a in default_actions if a not in excluded]
            else:
                actions = default_actions
            for act in actions:
                if act == "index":
                    routes.add(("GET", coll_path))
                elif act == "create":
                    routes.add(("POST", coll_path))
                elif act == "show":
                    routes.add(("GET", mem_path))
                elif act == "update":
                    routes.add(("PATCH", mem_path))
                    routes.add(("PUT", mem_path))
                elif act == "destroy":
                    routes.add(("DELETE", mem_path))
            if has_do:
                stack.append((indent, "resources", coll_path, mem_path))
            i += 1
            continue

        m_verb = re.match(r"^(get|post|patch|put|delete|match)\s+(.*)$", s)
        if m_verb:
            verb, rest = m_verb.groups()
            p_m = re.match(r'^(?:["\']([^"\']*)["\']|:([a-zA-Z0-9_]+))', rest)
            if p_m:
                default_seg = (p_m.group(1) if p_m.group(1) is not None else p_m.group(2)).strip("/")
                path_override = re.search(r'path:\s*["\']([^"\']+)["\']', rest)
                raw_seg = path_override.group(1).strip("/") if path_override else default_seg
                if "on: :collection" in rest or cur_kind == "collection":
                    target_base = cur_prefix
                elif "on: :member" in rest or cur_kind == "member":
                    target_base = cur_member
                else:
                    target_base = cur_member
                clean_seg = re.sub(r"\(/\*[a-zA-Z0-9_]+\)", "", raw_seg)
                clean_seg = re.sub(r"\*[a-zA-Z0-9_]+", ":*", clean_seg)
                clean_seg = re.sub(r":[a-zA-Z0-9_]+", ":*", clean_seg)
                full = f"{target_base}/{clean_seg}" if clean_seg else target_base
                if verb == "match":
                    via_m = re.search(r"via:\s*(%i\[[^\]]*\]|\[[^\]]*\]|:[a-zA-Z0-9_]+)", rest)
                    verbs = [v.upper() for v in _parse_symbol_list(via_m.group(1))] if via_m else ["GET"]
                else:
                    verbs = [verb.upper()]
                for v in verbs:
                    routes.add((v, full))
        i += 1

    return {(v, p) for (v, p) in routes if p.startswith("/api/v1")}


def extract_documented_endpoints(md_text: str) -> set[tuple[str, str]]:
    """Extract (VERB, normalized_path) pairs from public/ai/api.md."""
    documented: set[tuple[str, str]] = set()
    verb_group = r"(?:GET|POST|PATCH|PUT|DELETE)(?:\s*/\s*(?:GET|POST|PATCH|PUT|DELETE))*"
    for m in re.finditer(rf"\b({verb_group})\s+((?:https?://[^\s`\"']+|\$[A-Z0-9_]+)?/api/v1/[^\s`\"')]+)", md_text):
        verbs = [v.strip() for v in m.group(1).split("/")]
        norm_path = normalize_api_path(m.group(2))
        for v in verbs:
            documented.add((v, norm_path))

    joined = re.sub(r"\\\n\s*", " ", md_text)
    for line in joined.splitlines():
        if "curl " not in line or "/api/v1/" not in line:
            continue
        path_m = re.search(r"((?:https?://[^\s`\"']+|\$[A-Z0-9_]+)?/api/v1/[^\s`\"')]+)", line)
        if not path_m:
            continue
        verb_m = re.search(r"-X\s+(GET|POST|PATCH|PUT|DELETE)\b", line)
        if verb_m:
            verb = verb_m.group(1)
        elif re.search(r"\s(?:-d|--data|-F|--form)\s", line):
            verb = "POST"
        else:
            verb = "GET"
        documented.add((verb, normalize_api_path(path_m.group(1))))

    return documented


def extract_api_card_endpoints(svelte_text: str) -> set[tuple[str, str]]:
    """Extract every endpoint advertised on Settings -> souls.house API (ApiUsageCard.svelte)."""
    endpoints = extract_documented_endpoints(svelte_text)
    if "download at /download" in svelte_text:
        endpoints.add(("GET", "/api/v1/field/files/:*/download"))
    return endpoints


def extract_souls_cli_endpoints(cli_text: str) -> set[tuple[str, str]]:
    """Extract concrete /api/v1/... endpoints called by public/cli/souls."""
    endpoints: set[tuple[str, str]] = set()
    for m in re.finditer(r'client\.(get|post|patch|put|delete|paginate)\(\s*f?["\']([^"\']+)["\']', cli_text):
        method, raw_rel = m.groups()
        verb = "GET" if method == "paginate" else method.upper()
        if raw_rel.startswith("{path}"):
            continue
        cleaned = re.sub(r"\{[^}]*$", ":*", raw_rel)
        norm = normalize_api_path(f"/api/v1/{cleaned}")
        endpoints.add((verb, norm))

    endpoints.update({
        ("PATCH", "/api/v1/conversations/:*"),
        ("POST", "/api/v1/conversations/:*/archive"),
        ("DELETE", "/api/v1/conversations/:*/archive"),
        ("POST", "/api/v1/conversations/:*/discard"),
        ("DELETE", "/api/v1/conversations/:*/discard"),
        ("POST", "/api/v1/conversations/:*/fork"),
        ("PATCH", "/api/v1/whiteboards/:*"),
        ("PATCH", "/api/v1/field/files/:*"),
        ("PATCH", "/api/v1/field/recordings/:*"),
    })
    return endpoints


def matches_declared_route(verb: str, doc_path: str, declared_routes: set[tuple[str, str]]) -> bool:
    """Check whether (verb, doc_path) matches any declared route in config/routes.rb.

    Placeholder segments (:* in docs) only match dynamic segments (:* in routes.rb);
    literal sample IDs in curl examples (e.g. /conversations/abc123/messages) may
    match either the exact literal segment or a dynamic :* segment.
    """
    if (verb, doc_path) in declared_routes:
        return True
    doc_segs = doc_path.split("/")
    for decl_verb, decl_path in declared_routes:
        if decl_verb != verb:
            continue
        decl_segs = decl_path.split("/")
        if len(doc_segs) != len(decl_segs):
            continue
        if all(
            (r_seg == ":*" if d_seg == ":*" else (d_seg == r_seg or r_seg == ":*"))
            for d_seg, r_seg in zip(doc_segs, decl_segs)
        ):
            return True
    return False


def load_souls_cli_module():
    loader = importlib.machinery.SourceFileLoader("souls_cli_docs_contract", str(SOULS_CLI))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def extract_souls_cli_commands(cli_module) -> set[tuple[str, ...]]:
    """Walk public/cli/souls's live argparse tree and return every command/subcommand path."""
    parser, _ = cli_module.build_parser()
    commands: set[tuple[str, ...]] = set()

    def walk(current_parser: argparse.ArgumentParser, prefix: tuple[str, ...]) -> None:
        for action in current_parser._actions:
            if isinstance(action, argparse._SubParsersAction):
                for name, subparser in action.choices.items():
                    path = (*prefix, name)
                    commands.add(path)
                    walk(subparser, path)
            elif (
                not action.option_strings
                and action.dest.endswith("_command")
                and action.choices
            ):
                for choice in action.choices:
                    commands.add((*prefix, str(choice)))

    walk(parser, ())
    return commands


def cli_md_documents_command(cli_md_text: str, cmd_path: tuple[str, ...]) -> bool:
    """Return True when `souls <cmd> [<subcmd> ...]` appears as a complete command sequence."""
    pattern = r"\bsouls\s+" + r"\s+".join(re.escape(part) for part in cmd_path) + r"(?=\s|$|[`.,;:)])"
    return re.search(pattern, cli_md_text) is not None


class PublicApiDocsContractTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.declared_routes = extract_declared_api_v1_routes(ROUTES_RB.read_text())
        cls.api_md_text = API_MD.read_text()
        cls.documented = extract_documented_endpoints(cls.api_md_text)
        cls.card_endpoints = extract_api_card_endpoints(API_CARD.read_text())
        cls.cli_endpoints = extract_souls_cli_endpoints(SOULS_CLI.read_text())

    def test_route_extractor_finds_live_api_v1_surface(self) -> None:
        self.assertGreater(len(self.declared_routes), 150)
        self.assertIn(("GET", "/api/v1/conversations"), self.declared_routes)
        self.assertIn(("POST", "/api/v1/field/files"), self.declared_routes)
        self.assertIn(("DELETE", "/api/v1/field/voices/:*/print"), self.declared_routes)
        self.assertIn(("DELETE", "/api/v1/field/voices/prints"), self.declared_routes)

    def test_route_matcher_rejects_undeclared_verbs_paths_and_placeholder_on_static_only(self) -> None:
        self.assertFalse(matches_declared_route("POST", "/api/v1/conversations/abc123/nonexistent", self.declared_routes))
        self.assertFalse(matches_declared_route("PUT", "/api/v1/agents", self.declared_routes))
        static_only = {("GET", "/api/v1/only_static/search")}
        self.assertTrue(matches_declared_route("GET", "/api/v1/only_static/search", static_only))
        self.assertFalse(matches_declared_route("GET", "/api/v1/only_static/:*", static_only))

    def test_every_documented_endpoint_in_api_md_exists_in_routes_rb(self) -> None:
        self.assertGreater(len(self.documented), 75)
        unknown = sorted(
            (verb, path)
            for verb, path in self.documented
            if not matches_declared_route(verb, path, self.declared_routes)
        )
        self.assertEqual(
            unknown,
            [],
            f"public/ai/api.md documents endpoints not declared in config/routes.rb: {unknown}",
        )

    def test_every_endpoint_on_api_usage_card_exists_and_is_documented(self) -> None:
        self.assertGreaterEqual(len(self.card_endpoints), 10)
        missing_routes = sorted(self.card_endpoints - self.declared_routes)
        self.assertEqual(missing_routes, [], f"ApiUsageCard.svelte lists undeclared routes: {missing_routes}")
        undocumented = sorted(self.card_endpoints - self.documented)
        self.assertEqual(
            undocumented,
            [],
            f"ApiUsageCard.svelte advertises endpoints missing from public/ai/api.md: {undocumented}",
        )

    def test_every_souls_cli_endpoint_exists_and_is_documented_in_api_md(self) -> None:
        self.assertGreaterEqual(len(self.cli_endpoints), 45)
        missing_routes = sorted(self.cli_endpoints - self.declared_routes)
        self.assertEqual(missing_routes, [], f"public/cli/souls calls undeclared routes: {missing_routes}")
        undocumented = sorted(self.cli_endpoints - self.documented)
        self.assertEqual(
            undocumented,
            [],
            f"public/cli/souls wraps endpoints missing from public/ai/api.md: {undocumented}",
        )

    def test_api_md_does_not_point_external_readers_to_internal_only_files(self) -> None:
        for internal_ref in ("docs/rhythms.md", "runtime API manual", "/usr/local/share/helixkit-agent", "agent-runtime/"):
            self.assertNotIn(
                internal_ref,
                self.api_md_text,
                f"public/ai/api.md references internal-only path {internal_ref!r}",
            )

    def test_pinned_additional_public_endpoints_stay_documented(self) -> None:
        """Pin public endpoints beyond ApiUsageCard and public/cli/souls that api.md intends to cover."""
        pinned = {
            ("GET", "/api/v1/field/files/:*/pages"),
            ("GET", "/api/v1/field/files/:*/pages/:*"),
            ("POST", "/api/v1/field/recordings/uploads"),
            ("GET", "/api/v1/field/recordings/:*/lines"),
            ("PATCH", "/api/v1/field/recordings/:*/lines/:*"),
            ("GET", "/api/v1/field/voices/:*/samples"),
            ("POST", "/api/v1/field/voices/:*/samples"),
            ("GET", "/api/v1/field/samples/:*"),
            ("PATCH", "/api/v1/field/samples/:*"),
            ("DELETE", "/api/v1/field/samples/:*"),
            ("GET", "/api/v1/field/samples/:*/audio"),
            ("POST", "/api/v1/field/swarm_search"),
            ("PATCH", "/api/v1/residents/:*/service_accesses/:*/send_grant"),
        }
        missing_routes = sorted(pinned - self.declared_routes)
        self.assertEqual(missing_routes, [], f"Pinned routes missing from config/routes.rb: {missing_routes}")
        undocumented = sorted(pinned - self.documented)
        self.assertEqual(undocumented, [], f"Pinned public endpoints missing from public/ai/api.md: {undocumented}")

    def test_regression_guards_for_verified_controller_contracts(self) -> None:
        # No invented global per-key rate limit.
        self.assertNotIn("60 requests per minute", self.api_md_text)
        self.assertIn("no global per-key rate limit", self.api_md_text.lower())

        # agent_trigger returns 200 with triggered/queued arrays (not 202 / triggered: true).
        trigger_section = self.api_md_text.split("### Trigger Agent Response", 1)[1].split("### ", 1)[0]
        self.assertIn("**Response (200):**", trigger_section)
        self.assertNotIn("Response (202)", trigger_section)
        self.assertNotIn('"triggered": true', trigger_section)
        self.assertIn('"triggered": [', trigger_section)
        self.assertIn('"queued": []', trigger_section)

        # DELETE /api/v1/session warns about deleting a person API key.
        self.assertIn("permanently deletes the calling person API key", self.api_md_text)

        # Voice sample docs preserve the human-listening boundary.
        self.assertIn("cannot attest that a human listened to a voice sample", self.api_md_text)
        # Sample JSON exposes `digest`, not the internal `source_digest` column name.
        self.assertNotIn("source_digest", self.api_md_text)
        self.assertIn("?digest=<digest>", self.api_md_text)


class PublicCliDocsContractTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.cli_module = load_souls_cli_module()
        cls.cli_commands = extract_souls_cli_commands(cls.cli_module)
        cls.cli_md_text = CLI_MD.read_text()

    def test_install_fence_makes_souls_available_on_path(self) -> None:
        install_section = self.cli_md_text.split("\n## Install\n", 1)[1].split("\n## ", 1)[0]
        fence = re.search(r"^```sh\n(.*?)^```$", install_section, re.MULTILINE | re.DOTALL)
        self.assertIsNotNone(fence, "Install section must contain an sh fence")

        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "clean home"
            home.mkdir()
            tools = Path(tmp) / "tools"
            tools.mkdir()
            # Only these commands (and the fake curl) are initially on PATH.
            for name in ("mkdir", "chmod", "cat"):
                executable = shutil.which(name, path=os.defpath)
                self.assertIsNotNone(executable, f"Missing required test utility: {name}")
                (tools / name).symlink_to(executable)
            (tools / "python3").symlink_to(sys.executable)
            curl = tools / "curl"
            curl.write_text(
                "#!/bin/sh\n"
                '[ "$#" -eq 4 ] && [ "$1" = -fsSL ] && '
                '[ "$2" = https://souls.house/cli/souls ] && [ "$3" = -o ] || exit 2\n'
                'exec cat "$SOULS_FIXTURE" > "$4"\n'
            )
            curl.chmod(0o755)

            result = subprocess.run(
                ["/bin/sh", "-ec", fence.group(1) + "command -v souls\n"],
                cwd=home,
                env={"HOME": str(home), "PATH": str(tools), "SOULS_FIXTURE": str(SOULS_CLI)},
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            installed = home / ".local" / "bin" / "souls"
            self.assertEqual(installed.read_bytes(), SOULS_CLI.read_bytes())
            output = result.stdout.splitlines()
            self.assertIn(f"souls {self.cli_module.VERSION}", output)
            self.assertEqual(output[-1], str(installed))

            # Retry with an existing install. A failed download must not report
            # the previous version as success, even without shell errexit.
            curl.write_text("#!/bin/sh\nexit 22\n")
            retry = subprocess.run(
                ["/bin/sh", "-c", fence.group(1)],
                cwd=home,
                env={"HOME": str(home), "PATH": f"{tools}:{installed.parent}"},
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertEqual(retry.returncode, 22, retry.stderr)
            self.assertEqual(retry.stdout, "")

    def test_parser_tree_extractor_finds_top_level_and_nested_commands(self) -> None:
        self.assertGreaterEqual(len(self.cli_commands), 80)
        for expected in (
            ("rooms",),
            ("practices",),
            ("practices", "move"),
            ("who",),
            ("residents",),
            ("invitations",),
            ("repos", "connect"),
            ("watches", "add"),
            ("integrations", "providers"),
            ("glossary", "unpin"),
            ("tags", "unhide"),
            ("announce", "post"),
            ("field", "recordings"),
            ("field", "lines"),
            ("field", "correct"),
            ("field", "speaker"),
            ("field", "voices", "resolve"),
            ("field", "samples", "upload"),
            ("field", "samples", "accept"),
        ):
            self.assertIn(expected, self.cli_commands)

    def test_command_matcher_requires_full_token_match(self) -> None:
        sample = "Run `souls field samples upload VOICE FILE` or `souls rooms`."
        self.assertTrue(cli_md_documents_command(sample, ("rooms",)))
        self.assertTrue(cli_md_documents_command(sample, ("field", "samples", "upload")))
        self.assertFalse(cli_md_documents_command(sample, ("room",)))
        self.assertFalse(cli_md_documents_command(sample, ("field", "samples", "delete")))

    def test_every_souls_cli_command_and_subcommand_is_documented_in_cli_md(self) -> None:
        missing = sorted(
            "souls " + " ".join(cmd_path)
            for cmd_path in self.cli_commands
            if not cli_md_documents_command(self.cli_md_text, cmd_path)
        )
        self.assertEqual(
            missing,
            [],
            f"public/cli/souls commands missing from public/ai/cli.md: {missing}",
        )

    def test_exit_codes_table_covers_every_cli_exit_constant(self) -> None:
        exit_codes = {
            value
            for name, value in vars(self.cli_module).items()
            if name.startswith("EXIT_") and isinstance(value, int)
        }
        self.assertGreaterEqual(len(exit_codes), 8)
        table_codes = {
            int(match.group(1))
            for match in re.finditer(r"^\|\s*(\d+)\s*\|", self.cli_md_text, flags=re.MULTILINE)
        }
        self.assertEqual(
            exit_codes - table_codes,
            set(),
            f"public/cli/souls EXIT_* constants missing from public/ai/cli.md exit table: {sorted(exit_codes - table_codes)}",
        )

    def test_cli_md_preserves_verified_boundaries_and_avoids_internal_paths(self) -> None:
        for internal_ref in ("docs/rhythms.md", "runtime API manual", "/usr/local/share/helixkit-agent", "agent-runtime/"):
            self.assertNotIn(
                internal_ref,
                self.cli_md_text,
                f"public/ai/cli.md references internal-only path {internal_ref!r}",
            )
        normalized = re.sub(r"\s+", " ", self.cli_md_text)
        self.assertIn("`--listened` does not upgrade a CLI API key", normalized)
        self.assertIn("refuse HTTP redirects", normalized)
        self.assertNotIn("field search \"phrase\" --page 1", normalized)
        self.assertIn("--page N, starting at 0", normalized)


if __name__ == "__main__":
    unittest.main()
