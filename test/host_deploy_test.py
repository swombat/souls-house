"""No Docker, SSH, credentials, network, or production DB used by these tests."""
import fcntl
import importlib.util
import contextlib
import io
import json
import runpy
import shutil
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import call, patch

OPS = Path(__file__).resolve().parents[1] / "ops/deploy"
sys.path.insert(0, str(OPS))
import gate
import worker

REAL_MOUNTED_SOURCES = worker.mounted_sources
REAL_PRUNE_BUILD_CACHES = worker.prune_build_caches
REAL_TRIM = worker.trim
REAL_KAMAL_BUILDER = worker.kamal_builder


class WorkflowAuthorityTest(unittest.TestCase):
    def test_owner_only_on_original_dispatch_and_rerun(self):
        workflows = OPS.parents[1] / ".github/workflows"
        transport = (workflows / "deploy-house.yml").read_text()
        self.assertNotIn("\nconcurrency:", transport)
        self.assertIn("\n    concurrency:\n      group: production-deploy", transport)
        condition = next(line.strip().removeprefix("if: ") for line in
                         transport.splitlines() if line.strip().startswith("if: "))
        self.assertEqual(
            "github.ref == 'refs/heads/master' && github.actor == 'swombat' "
            "&& github.triggering_actor == 'swombat'", condition)
        # Exercise the actual checked-in expression, not a separate predicate.
        from types import SimpleNamespace
        for ref in ["refs/heads/master", "refs/heads/other"]:
            for actor in ["swombat", "seuros", ""]:
                for triggering_actor in ["swombat", "seuros", ""]:
                    context = SimpleNamespace(ref=ref, actor=actor,
                                              triggering_actor=triggering_actor)
                    allowed = eval(condition.replace("&&", "and"),
                                   {"__builtins__": {}, "github": context})
                    self.assertEqual(
                        ref == "refs/heads/master" and actor == triggering_actor == "swombat",
                        allowed, (ref, actor, triggering_actor))
        for name in ["deploy-rails.yml", "deploy-chaos.yml", "deploy-both.yml",
                     "deploy-runtime.yml"]:
            caller = (workflows / name).read_text()
            self.assertIn("uses: ./.github/workflows/deploy-house.yml", caller)
            self.assertNotIn("runs-on:", caller)

    def test_automatic_deploy_is_rails_only_after_green_master_ci(self):
        caller = (OPS.parents[1] / ".github/workflows/deploy-rails-on-green.yml").read_text()
        self.assertIn("  workflow_run:\n    workflows: [CI]\n    types: [completed]\n    branches: [master]", caller)
        for condition in ["github.event.workflow_run.conclusion == 'success'",
                          "github.event.workflow_run.event == 'push'",
                          "github.event.workflow_run.head_branch == 'master'",
                          "vars.AUTO_DEPLOY_RAILS != 'false'"]:
            self.assertIn(condition, caller)
        self.assertIn("uses: ./.github/workflows/deploy-house.yml", caller)
        self.assertNotIn("runs-on:", caller)
        operations = [line.strip() for line in caller.splitlines() if line.strip().startswith("operation:")]
        self.assertEqual(["operation: rails", "operation: runtime"], operations)
        # The rebuild runs only after the Rails job, and only when the host
        # found the resident image changed. Never Chaos.
        rebuild = caller.split("\n  rebuild:\n", 1)[1]
        self.assertIn("needs: deploy", rebuild)
        self.assertIn("if: needs.deploy.outputs.runtime_rebuild_needed == 'true'", rebuild)
        # Bound to the commit CI tested, like the Rails job (#719 review).
        self.assertIn("expected_revision: ${{ github.event.workflow_run.head_sha }}", rebuild)
        self.assertNotIn("operation: chaos", caller)
        self.assertNotIn("operation: both", caller)
        transport = (OPS.parents[1] / ".github/workflows/deploy-house.yml").read_text()
        self.assertIn("value: ${{ jobs.deploy.outputs.runtime_rebuild_needed }}", transport)
        self.assertIn("runtime_rebuild_needed: ${{ steps.request.outputs.runtime_rebuild_needed }}", transport)
        # The tested commit travels to the host; nothing else chooses it.
        self.assertIn("expected_revision: ${{ github.event.workflow_run.head_sha }}", caller)
        self.assertIn("cancel-in-progress: false", caller)

    def test_owner_inputs_reach_the_host_only_through_env(self):
        workflows = OPS.parents[1] / ".github/workflows"
        transport = (workflows / "deploy-house.yml").read_text()
        script = transport.split("run: |", 1)[1]
        self.assertNotIn("${{", script)  # inputs are never interpolated into shell
        self.assertIn("ACCEPT_MIGRATIONS: ${{ inputs.accept_migrations }}", transport)
        self.assertIn("ACKNOWLEDGE_JOB: ${{ inputs.acknowledge_failed_job }}", transport)
        for name in ["deploy-chaos.yml", "deploy-both.yml"]:
            caller = (workflows / name).read_text()
            self.assertIn("accept_migrations: ${{ inputs.accept_migrations }}", caller)
        for name in ["deploy-chaos.yml", "deploy-both.yml", "deploy-runtime.yml", "deploy-rails.yml"]:
            self.assertIn("acknowledge_failed_job: ${{ inputs.acknowledge_failed_job }}",
                          (workflows / name).read_text())
        automatic = (workflows / "deploy-rails-on-green.yml").read_text()
        self.assertNotIn("acknowledge", automatic)
        self.assertNotIn("accept_migrations", automatic)

    def run_transport(self, ssh_script, **env):
        """Execute the checked-in transport script with a fake ssh on PATH."""
        transport = (OPS.parents[1] / ".github/workflows/deploy-house.yml").read_text()
        block = transport.split("        run: |\n", 1)[1].split("\n      # Marker steps", 1)[0]
        script = "\n".join(line[10:] for line in block.splitlines())
        with tempfile.TemporaryDirectory() as directory:
            fake = Path(directory) / "ssh"
            fake.write_text("#!/bin/bash\n" + ssh_script)
            fake.chmod(0o755)
            summary = Path(directory) / "summary"
            base = dict(PATH=f"{directory}:{os.environ['PATH']}", DEPLOY_KEY="k",
                        DEPLOY_KNOWN_HOSTS="h", DEPLOY_HOST="host.example", DEPLOY_PORT="22",
                        GITHUB_STEP_SUMMARY=str(summary), GITHUB_OUTPUT=str(Path(directory) / "out"),
                        OPERATION="chaos", EXPECTED_REVISION="", ACCEPT_MIGRATIONS="",
                        ACKNOWLEDGE_JOB="")
            base.update(env)
            result = subprocess.run(["bash", "-c", script], env=base, capture_output=True, text=True)
            calls = (Path(directory) / "calls").read_text() if (Path(directory) / "calls").exists() else ""
            return result, calls

    def test_refused_acknowledgement_stops_before_any_request(self):
        result, calls = self.run_transport(
            'echo "${@: -1}" >> "$(dirname "$0")/calls"\n'
            'case "${@: -1}" in acknowledge*) echo "Deployment request unavailable" >&2; exit 1;; esac\n'
            'echo \'{"id":"' + "b" * 32 + '","state":"success"}\'\n',
            ACKNOWLEDGE_JOB="a" * 32)
        self.assertNotEqual(0, result.returncode)
        self.assertEqual(["acknowledge " + "a" * 32], calls.splitlines())

    def test_accepted_acknowledgement_then_requests_with_acceptance(self):
        entry = "srv/daemon/migrations/001_init.sql@" + "1" * 40
        result, calls = self.run_transport(
            'echo "${@: -1}" >> "$(dirname "$0")/calls"\n'
            'echo \'{"id":"' + "b" * 32 + '","state":"success"}\'\n',
            ACKNOWLEDGE_JOB="a" * 32, ACCEPT_MIGRATIONS=entry)
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertEqual(["acknowledge " + "a" * 32, "chaos accept " + entry, "status " + "b" * 32],
                         calls.splitlines())

    def receipt_transport(self, receipt, operation="runtime", **env):
        job = "b" * 32
        return self.run_transport(
            'echo "${@: -1}" >> "$(dirname "$0")/calls"\n'
            'case "${@: -1}" in status*) echo \'' + json.dumps(receipt) + '\';; '
            '*) echo \'{"id":"' + job + '","state":"starting"}\';; esac\n',
            OPERATION=operation, **env)

    def test_successful_rails_deploy_passes_on_the_rebuild_answer(self):
        base = {"id": "b" * 32, "state": "success", "rails_revision": "c" * 40}
        for needed, expected in [(True, True), (False, False), (None, False)]:
            receipt = dict(base)
            if needed is not None:
                receipt["runtime_rebuild_needed"] = needed
            with tempfile.TemporaryDirectory() as directory:
                out = Path(directory) / "out"
                result, _calls = self.run_transport(
                    'case "${@: -1}" in status*) echo \'' + json.dumps(receipt) + '\';; '
                    '*) echo \'{"id":"' + "b" * 32 + '","state":"starting"}\';; esac\n',
                    OPERATION="rails", EXPECTED_REVISION="c" * 40, GITHUB_OUTPUT=str(out))
                self.assertEqual(0, result.returncode, result.stdout + result.stderr)
                self.assertEqual(expected, "runtime_rebuild_needed=true" in out.read_text(), needed)

    def test_automatic_rebuild_requests_the_tested_commit(self):
        receipt = {"id": "b" * 32, "state": "success", "rails_revision": "c" * 40}
        result, calls = self.run_transport(
            'echo "${@: -1}" >> "$(dirname "$0")/calls"\n'
            'case "${@: -1}" in status*) echo \'' + json.dumps(receipt) + '\';; '
            '*) echo \'{"id":"' + "b" * 32 + '","state":"starting"}\';; esac\n',
            OPERATION="runtime", EXPECTED_REVISION="c" * 40)
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertEqual("runtime expect " + "c" * 40, calls.splitlines()[0])
        result, _calls = self.run_transport("exit 1\n", OPERATION="chaos", EXPECTED_REVISION="c" * 40)
        self.assertEqual(2, result.returncode)

    def test_rebuild_waiting_only_on_busy_residents_is_green(self):
        receipt = {"id": "b" * 32, "state": "partial", "skipped": [7, 3], "waiting": [3, 7],
                   "held": [], "operation": "runtime"}
        result, _calls = self.receipt_transport(receipt)
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)

    def test_rebuild_with_anything_stuck_stays_red(self):
        stuck = [
            {"skipped": [3], "waiting": [3], "held": [9]},
            {"skipped": [3], "waiting": [3], "held": [], "births_alias_failed": True},
            # An unreachable VM is skipped but not something the sweep rolls.
            {"skipped": [3, 44], "waiting": [3], "held": []},
            # An older receipt that says nothing about who is waiting.
            {"skipped": [3], "held": []},
        ]
        for fields in stuck:
            receipt = dict(id="b" * 32, state="partial", operation="runtime", **fields)
            result, _calls = self.receipt_transport(receipt)
            self.assertNotEqual(0, result.returncode, fields)
        for state in ["failed", "interrupted"]:
            result, _calls = self.receipt_transport({"id": "b" * 32, "state": state})
            self.assertNotEqual(0, result.returncode, state)

    def test_a_deploy_that_shipped_nothing_is_red_named_and_rebuilds_nobody(self):
        # #313: a host that deployed nothing under a green GitHub job looks like a deploy.
        transport = (OPS.parents[1] / ".github/workflows/deploy-house.yml").read_text()
        for state, marker in [("superseded", "Master moved on, nothing deployed"),
                              ("deferred", "A backup held the switch, nothing deployed")]:
            receipt = {"id": "b" * 32, "state": state, "runtime_rebuild_needed": True}
            with tempfile.TemporaryDirectory() as directory:
                out = Path(directory) / "out"
                result, _calls = self.receipt_transport(receipt, operation="rails", GITHUB_OUTPUT=str(out))
                self.assertEqual(1, result.returncode, result.stdout + result.stderr)
                self.assertEqual([f"outcome={state}"], out.read_text().splitlines())
            step = next(block for block in transport.split("- name: ") if block.startswith(marker))
            self.assertIn(f"if: failure() && steps.request.outputs.outcome == '{state}'\n", step)

    def test_summary_reports_when_fallback_chaos_ref_differs_from_deployed_chaos(self):
        for state, extra in [
            ("success", {}),
            ("partial", {"skipped": [3], "waiting": [3], "held": []}),
        ]:
            with tempfile.TemporaryDirectory() as directory:
                summary = Path(directory) / "summary"
                receipt = dict(
                    id="b" * 32, state=state, operation="chaos",
                    chaos_revision="e" * 40, fallback_chaos_ref="a" * 40, **extra
                )
                result, _calls = self.receipt_transport(
                    receipt, operation="chaos", GITHUB_STEP_SUMMARY=str(summary)
                )
                self.assertEqual(0, result.returncode, result.stdout + result.stderr)
                text = summary.read_text()
                self.assertIn("Fallback `agent-runtime/chaos-ref` (`" + "a" * 40 + "`)", text)
                self.assertIn("deployed Chaos (`" + "e" * 40 + "`)", text)
        with tempfile.TemporaryDirectory() as directory:
            summary = Path(directory) / "summary"
            receipt = dict(id="b" * 32, state="success", operation="chaos", chaos_revision="e" * 40)
            result, _calls = self.receipt_transport(
                receipt, operation="chaos", GITHUB_STEP_SUMMARY=str(summary)
            )
            self.assertEqual(0, result.returncode, result.stdout + result.stderr)
            self.assertNotIn("Fallback `agent-runtime/chaos-ref`", summary.read_text())


class GateTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "runs").mkdir()
        self.patch = patch.object(gate, "ROOT", self.root)
        self.patch.start()
        self.addCleanup(self.patch.stop)

    def job(self, state="running", operation="rails"):
        job_id = "a" * 32
        path = self.root / "runs" / job_id
        path.mkdir()
        data = dict(id=job_id, state=state, operation=operation, step="test", secret="never return")
        gate.atomic(path / "status.json", data)
        gate.atomic(self.root / "current.json", data)
        return job_id

    def test_exact_command_grammar(self):
        for args in [["rails"], ["chaos"], ["both"], ["runtime"], ["status", "a" * 32]]:
            self.assertTrue(gate.valid_args(args))
        for args in [[], ["rails", "--help"], ["rails;id"], ["status", "../secret"],
                     ["status", "A" * 32], ["status", "a" * 31], ["status", "a" * 32, "extra"]]:
            self.assertFalse(gate.valid_args(args))

    def test_rails_and_runtime_alone_may_carry_an_exact_expected_revision(self):
        sha = "c" * 40
        self.assertTrue(gate.valid_args(["rails", "expect", sha]))
        self.assertTrue(gate.valid_args(["runtime", "expect", sha]))
        for args in [["chaos", "expect", sha], ["both", "expect", sha], ["rails", "expect", sha[:39]],
                     ["rails", "expect", "C" * 40], ["rails", "expect", "master"],
                     ["rails", "deploy", sha], ["rails", "expect", sha, "extra"]]:
            self.assertFalse(gate.valid_args(args), args)

    def forwarded(self, command):
        """What ssh-command hands to sudo for this SSH command; None if refused."""
        with patch.dict(os.environ, {"SSH_ORIGINAL_COMMAND": command}), patch.object(os, "execv") as execv:
            try:
                runpy.run_path(str(OPS / "ssh-command"))
            except SystemExit:
                execv.assert_not_called()
                return None
        path, args = execv.call_args.args
        self.assertEqual(("/usr/bin/sudo", ["sudo", "-n", "/opt/house-deploy/gate.py"]), (path, args[:3]))
        return args[3:]

    def test_the_forced_command_forwards_what_the_gate_accepts_and_no_more(self):
        sha, job = "c" * 40, "a" * 32
        two = f"both accept a.sql@{'1' * 40},b/c.sql@{'2' * 40}"
        for command in [*gate.OPERATIONS, f"rails expect {sha}", f"runtime expect {sha}", f"status {job}",
                        f"acknowledge {job}", f"chaos accept x/y.sql@{'1' * 40}", two]:
            self.assertEqual(command.split(), self.forwarded(command), command)
            self.assertTrue(gate.valid_args(command.split()), command)
        for command in [f"chaos expect {sha}", f"both expect {sha}", f"rails expect {sha[:39]}",
                        "rails expect master", f"acknowledge {job[:31]}", "acknowledge ../../etc",
                        f"release {job}", f"rails accept a.sql@{'1' * 40}", "chaos accept a.sql;id",
                        "chaos accept a b"]:
            self.assertIsNone(self.forwarded(command), command)
            self.assertFalse(gate.valid_args(command.split()), command)

    def main(self, *args):
        out = io.StringIO()
        previous = os.umask(0o022)
        try:
            with patch.object(sys, "argv", ["gate.py", *args]), contextlib.redirect_stdout(out):
                gate.main()
        finally:
            os.umask(previous)
        return json.loads(out.getvalue())

    def test_each_command_reaches_its_own_action(self):
        sha, entry = "c" * 40, "srv/migrations/001.sql@" + "1" * 40
        with patch.object(gate, "active", return_value=False), patch.object(gate, "exited", return_value=True), \
             patch.object(gate.subprocess, "run") as run:
            started = self.main("rails", "expect", sha)
            self.assertEqual(("rails", sha), (started["operation"], started["expected_revision"]))
            path = self.root / "runs" / started["id"] / "status.json"
            self.assertEqual(0o600, path.stat().st_mode & 0o777)
            self.assertEqual("interrupted", self.main("status", started["id"])["state"])
            run.reset_mock()
            # Refused in one fixed sentence: no path, id or exception text.
            for args in [("rails",), ("status", "b" * 32), ("acknowledge", "b" * 32)]:
                with self.assertRaises(SystemExit) as refused:
                    self.main(*args)
                self.assertEqual("Deployment request unavailable; inspect host status", refused.exception.code)
            with self.assertRaises(SystemExit) as refused:
                self.main("rails;id")
            self.assertEqual("Unsupported deployment command", refused.exception.code)
            run.assert_not_called()
            self.assertTrue(self.main("acknowledge", started["id"])["acknowledged"])
            accepted = self.main("chaos", "accept", entry)
            self.assertEqual(("chaos", [entry]), (accepted["operation"], accepted["accepted_migrations"]))

    def test_forced_command_refuses_before_sudo(self):
        for command in ["", "bash", "rails; id", "rails\n", " rails", "status ../../etc/passwd"]:
            result = subprocess.run([sys.executable, str(OPS / "ssh-command")],
                                    env={"SSH_ORIGINAL_COMMAND": command},
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Unsupported", result.stderr)

    def test_fixed_unit_start_and_private_permissions(self):
        with patch.object(gate.subprocess, "run") as run:
            result = gate.request("rails")
        self.assertEqual("starting", result["state"])
        self.assertRegex(result["id"], "^[0-9a-f]{32}$")
        self.assertEqual(run.call_args.args[0],
                         ["/usr/bin/systemctl", "start", "house-deploy-rails.service"])
        self.assertEqual(0o700, (self.root / "runs" / result["id"]).stat().st_mode & 0o777)

    def test_same_operation_attaches_without_start(self):
        job_id = self.job()
        with patch.object(gate, "active", return_value=True), patch.object(gate.subprocess, "run") as run:
            self.assertEqual(job_id, gate.request("rails")["id"])
            run.assert_not_called()
            with self.assertRaises(RuntimeError):
                gate.request("chaos")

    def test_expected_revision_is_recorded_and_returned(self):
        with patch.object(gate.subprocess, "run"):
            result = gate.request("rails", "c" * 40)
        self.assertEqual("c" * 40, result["expected_revision"])
        with patch.object(gate, "active", return_value=True):
            self.assertEqual("c" * 40, gate.status(result["id"])["expected_revision"])

    def test_running_job_with_another_expectation_is_not_joined(self):
        self.job()  # a running rails job with no expectation
        with patch.object(gate, "active", return_value=True), patch.object(gate.subprocess, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "Another deployment is running"):
                gate.request("rails", "c" * 40)
            run.assert_not_called()

    def test_superseded_is_terminal_and_does_not_block_the_next_request(self):
        self.job("superseded")
        with patch.object(gate, "active", return_value=False), patch.object(gate.subprocess, "run"):
            self.assertEqual("superseded", gate.status("a" * 32)["state"])
            self.assertEqual("starting", gate.request("rails")["state"])

    def test_deferred_is_terminal_and_does_not_block_the_next_request(self):
        self.job("deferred")
        with patch.object(gate, "active", return_value=False), patch.object(gate.subprocess, "run"):
            self.assertEqual("deferred", gate.status("a" * 32)["state"])
            self.assertEqual("starting", gate.request("rails")["state"])

    def test_status_projection_cannot_expose_private_fields(self):
        job_id = self.job()
        with patch.object(gate, "active", return_value=True):
            self.assertNotIn("secret", gate.status(job_id))

    def test_crashed_worker_is_interrupted_not_success_or_retry(self):
        job_id = self.job()
        with patch.object(gate, "active", return_value=False):
            self.assertEqual("interrupted", gate.status(job_id)["state"])
            with self.assertRaises(RuntimeError):
                gate.request("rails")

    def test_terminal_but_not_exited_worker_cannot_lose_new_request(self):
        self.job("success")
        with patch.object(gate, "active", return_value=True):
            with self.assertRaises(RuntimeError):
                gate.request("rails")

    def test_failed_worker_requires_operator_even_after_unit_exits(self):
        self.job("failed")
        with patch.object(gate, "active", return_value=False):
            with self.assertRaises(RuntimeError):
                gate.request("rails")

    def test_failed_rebuild_latches_rebuilds_but_not_rails(self):
        failed = self.job("failed", operation="runtime")
        with patch.object(gate, "active", return_value=False), patch.object(gate.subprocess, "run"):
            started = gate.request("rails", "c" * 40)
            self.assertEqual("rails", started["operation"])
            self.assertEqual(failed, json.loads((self.root / "runtime-latch.json").read_text())["id"])
            # The Rails job finished; rebuilds, Chaos and both stay latched.
            data = json.loads((self.root / "runs" / started["id"] / "status.json").read_text())
            data["state"] = "success"
            gate.atomic(self.root / "runs" / started["id"] / "status.json", data)
            for operation in ["runtime", "chaos", "both"]:
                with self.assertRaisesRegex(RuntimeError, "resident rebuild"):
                    gate.request(operation)
            self.assertEqual("rails", gate.request("rails")["operation"])

    def test_acknowledging_the_rebuild_latch_releases_rebuilds(self):
        failed = self.job("failed", operation="runtime")
        with patch.object(gate, "active", return_value=False), \
             patch.object(gate, "exited", return_value=True), patch.object(gate.subprocess, "run"):
            started = gate.request("rails")
            data = json.loads((self.root / "runs" / started["id"] / "status.json").read_text())
            data["state"] = "success"
            gate.atomic(self.root / "runs" / started["id"] / "status.json", data)
            with self.assertRaises(RuntimeError):
                gate.acknowledge(started["id"])  # not a latch
            self.assertTrue(gate.acknowledge(failed)["acknowledged"])
            self.assertFalse((self.root / "runtime-latch.json").exists())
            self.assertEqual("runtime", gate.request("runtime")["operation"])

    def test_failed_rails_or_chaos_still_latches_everything(self):
        for operation in ["rails", "chaos", "both"]:
            shutil.rmtree(self.root / "runs")
            (self.root / "runs").mkdir()
            self.job("failed", operation=operation)
            with patch.object(gate, "active", return_value=False):
                with self.assertRaises(RuntimeError):
                    gate.request("rails")
            self.assertFalse((self.root / "runtime-latch.json").exists())

    def queue(self, run, **fields):
        gate.atomic(self.root / "pending-rolls.json", {"run": run, "residents": [], "held": [], **fields})

    def test_held_sweep_blocks_rebuilds_until_its_run_is_acknowledged(self):
        # A busy-only rebuild finished partial (green); later its sweep held a roll.
        run = self.job("partial", operation="runtime")
        for fields in [{"held": [9]}, {"births_alias_failed": True}]:
            self.queue(run, **fields)
            with patch.object(gate, "active", return_value=False), patch.object(gate.subprocess, "run"):
                for operation in ["runtime", "chaos", "both"]:
                    with self.assertRaisesRegex(RuntimeError, "Held resident roll"):
                        gate.request(operation)
                rails = gate.request("rails", "c" * 40)
                self.assertEqual("rails", rails["operation"])
                # A newer Rails job doesn't release it either.
                data = json.loads((self.root / "runs" / rails["id"] / "status.json").read_text())
                data["state"] = "success"
                gate.atomic(self.root / "runs" / rails["id"] / "status.json", data)
                with self.assertRaisesRegex(RuntimeError, "Held resident roll"):
                    gate.request("runtime", "c" * 40)
                with self.assertRaises(RuntimeError):
                    gate.acknowledge(rails["id"])
                self.assertTrue(gate.acknowledge(run)["acknowledged"])
                self.assertFalse((self.root / "pending-rolls.json").exists())
                self.assertEqual("runtime", gate.request("runtime")["operation"])
            shutil.rmtree(self.root / "runs")
            (self.root / "runs").mkdir()
            run = self.job("partial", operation="runtime")

    def test_a_partial_run_that_is_still_the_latest_can_release_its_held_queue(self):
        run = self.job("partial", operation="runtime")
        self.queue(run, held=[9])
        with patch.object(gate, "active", return_value=False), patch.object(gate.subprocess, "run"):
            self.assertTrue(gate.acknowledge(run)["acknowledged"])
            self.assertEqual("runtime", gate.request("runtime")["operation"])

    def test_busy_only_queue_does_not_block_a_rebuild(self):
        run = self.job("partial", operation="runtime")
        self.queue(run, held=[])
        with patch.object(gate, "active", return_value=False), patch.object(gate.subprocess, "run"):
            self.assertEqual("runtime", gate.request("runtime")["operation"])

    def test_a_running_rebuilds_held_queue_cannot_be_acknowledged(self):
        # The run still writes its own queue; archiving it now would be undone.
        run = self.job("running", operation="runtime")
        self.queue(run, held=[9])
        with patch.object(gate, "active", return_value=True):
            with self.assertRaisesRegex(RuntimeError, "finished deployment"):
                gate.acknowledge(run)
        self.assertTrue((self.root / "pending-rolls.json").exists())

    def test_failed_run_with_held_queue_releases_both_at_once(self):
        run = self.job("failed", operation="runtime")
        self.queue(run, held=[9])
        with patch.object(gate, "active", return_value=False), \
             patch.object(gate, "exited", return_value=True), patch.object(gate.subprocess, "run"):
            gate.acknowledge(run)
            self.assertFalse((self.root / "pending-rolls.json").exists())
            self.assertFalse((self.root / "current.json").exists())
            self.assertEqual("runtime", gate.request("runtime")["operation"])

    def test_what_an_operator_needs_from_a_receipt_is_public(self):
        for field in ["runtime_rebuild_needed", "runtime_source", "waiting", "held", "absent",
                      "vm_without_server", "waiting_for_backups", "backups_cut_off", "backup_wait",
                      "backup_fence", "stale_pause_claims", "fallback_chaos_ref"]:
            self.assertIn(field, gate.FIELDS)

    def test_chaos_may_carry_reviewed_migration_changes(self):
        entry = "srv/daemon/migrations/001_init.sql@" + "1" * 40
        two = entry + ",var/proc/db/migrate/sqlite/0001_bigbang.sql@" + "2" * 40
        for args in [["chaos", "accept", entry], ["both", "accept", two]]:
            self.assertTrue(gate.valid_args(args), args)
        for args in [["rails", "accept", entry], ["runtime", "accept", entry],
                     ["chaos", "accept", ""], ["chaos", "accept", entry + "," + entry],
                     ["chaos", "accept", "../etc/x.sql@" + "1" * 40],
                     ["chaos", "accept", "a/../b.sql@" + "1" * 40],
                     ["chaos", "accept", "x.rb@" + "1" * 40],
                     ["chaos", "accept", "x.sql@" + "1" * 39],
                     ["chaos", "accept", ",".join(f"m{i}.sql@{'1' * 40}" for i in range(21))],
                     ["chaos", "accept", entry, "extra"]]:
            self.assertFalse(gate.valid_args(args), args)

    def test_accepted_changes_are_recorded_and_returned(self):
        accepted = ["srv/daemon/migrations/001_init.sql@" + "1" * 40]
        with patch.object(gate.subprocess, "run"):
            result = gate.request("chaos", accepted=accepted)
        with patch.object(gate, "active", return_value=True):
            self.assertEqual(accepted, gate.status(result["id"])["accepted_migrations"])
            with self.assertRaises(RuntimeError):
                gate.request("chaos")  # a running job with other acceptances is not joined

    def test_acknowledge_releases_only_the_named_exited_failure(self):
        job_id = self.job("failed")
        with patch.object(gate, "active", return_value=False), \
             patch.object(gate, "exited", return_value=True):
            with self.assertRaises(RuntimeError):
                gate.acknowledge("b" * 32)
            self.assertTrue(gate.acknowledge(job_id)["acknowledged"])
            self.assertFalse((self.root / "current.json").exists())
            self.assertTrue((self.root / "runs" / job_id / "acknowledged-current.json").exists())
            with patch.object(gate.subprocess, "run"):
                self.assertEqual("starting", gate.request("rails")["state"])

    def test_acknowledge_refuses_running_successful_or_still_exiting_jobs(self):
        for state, running in [("running", True), ("success", False), ("failed", True)]:
            shutil.rmtree(self.root / "runs" / ("a" * 32), ignore_errors=True)
            job_id = self.job(state)
            with patch.object(gate, "active", return_value=running), \
                 patch.object(gate, "exited", return_value=not running):
                with self.assertRaises(RuntimeError, msg=state):
                    gate.acknowledge(job_id)
            self.assertTrue((self.root / "current.json").exists())

    def test_only_a_positively_exited_unit_counts_as_exited(self):
        def unit(stdout, returncode=0):
            return subprocess.CompletedProcess([], returncode, stdout=stdout, stderr="")
        for result, expected in [(unit("inactive\n"), True), (unit("failed\n"), True),
                                 (unit("deactivating\n"), False), (unit("activating\n"), False),
                                 (unit("active\n"), False), (unit("reloading\n"), False),
                                 (unit(""), False), (unit("inactive\n", 1), False)]:
            with patch.object(gate.subprocess, "run", return_value=result):
                self.assertEqual(expected, gate.exited("chaos"), result)

    def test_failed_job_still_deactivating_is_not_acknowledged(self):
        job_id = self.job("failed")
        deactivating = subprocess.CompletedProcess([], 3, stdout="deactivating\n", stderr="")
        with patch.object(gate.subprocess, "run", return_value=deactivating):
            with self.assertRaises(RuntimeError):
                gate.acknowledge(job_id)
        self.assertTrue((self.root / "current.json").exists())

    def test_failed_unit_start_is_failed(self):
        with patch.object(gate.subprocess, "run", side_effect=subprocess.CalledProcessError(1, [])):
            self.assertEqual("failed", gate.request("rails")["state"])


class ReleaseTest(unittest.TestCase):
    def tree(self, **paths):
        return {"truncated": False, "tree": [
            {"path": path, "sha": sha, "type": "blob"} for path, sha in paths.items()]}

    def test_complete_migration_check_allows_additions(self):
        # Only applied SQL migrations are frozen: a README beside them, other SQL
        # and directory entries may change.
        before = self.tree(**{"db/migrations/001.sql": "a", "db/migrations/README.md": "a",
                              "tests/fixture.sql": "a"})
        before["tree"].append({"path": "db/migrations.sql", "sha": "a", "type": "tree"})
        after = self.tree(**{"db/migrations/001.sql": "a", "db/migrations/002.sql": "b",
                             **{f"src/{i}.rs": "changed" for i in range(350)}})
        worker.verify_migrations(before, after)

    def test_complete_migration_check_refuses_edits_deletions_and_renames(self):
        before = self.tree(**{"db/migrations/001.sql": "a"})
        for after in [self.tree(), self.tree(**{"db/migrations/001.sql": "b"}),
                      self.tree(**{"db/migrations/renamed.sql": "a"})]:
            with self.assertRaisesRegex(RuntimeError, "migrations changed"):
                worker.verify_migrations(before, after)

    def test_accepted_migration_change_passes_only_as_the_exact_listed_blob(self):
        path, sha = "srv/daemon/migrations/001_init.sql", "1" * 40
        runtime = {"var/proc/db/migrate/sqlite/0001.sql": "a" * 40}
        before = self.tree(**{path: sha}, **runtime)
        after = self.tree(**runtime)
        with self.assertRaises(worker.MigrationsChanged) as refused:
            worker.verify_migrations(before, after)
        self.assertEqual([f"{path}@{sha}"], refused.exception.changes)
        worker.verify_migrations(before, after, [f"{path}@{sha}"])
        # Same path at another blob, or an unlisted change alongside, still refuses.
        for b, a, accepted in [
                (self.tree(**{path: "2" * 40}, **runtime), after, [f"{path}@{sha}"]),
                (before, self.tree(), [f"{path}@{sha}"])]:
            with self.assertRaisesRegex(RuntimeError, "migrations changed"):
                worker.verify_migrations(b, a, accepted)

    def test_incomplete_or_unmarked_tree_fails_closed(self):
        good = self.tree()
        for bad in [{"truncated": True, "tree": []}, {"tree": []}]:
            for before, after in [(bad, good), (good, bad)]:
                with self.assertRaisesRegex(RuntimeError, "tree incomplete"):
                    worker.verify_migrations(before, after)

    def test_checks_upstream_migrate_directories_as_well_as_migrations(self):
        before = self.tree(**{"var/proc/db/migrate/sqlite/0001.sql": "a",
                              "var/proc/db/migrate/postgres/0001.sql": "b"})
        with self.assertRaisesRegex(RuntimeError, "migrations changed"):
            worker.verify_migrations(before, self.tree())

    def release(self, sha="a" * 40, date="2026-10-03"):
        name = f"chaos-linux-x86_64-{sha}.tar.gz"
        return dict(tag_name="build-" + sha, draft=False, published_at=date,
                    assets=[{"name": name}, {"name": name + ".sha256"}])

    def test_selects_newest_published_mainline_artifact(self):
        first, second = self.release(date="2026-10-01"), self.release("b" * 40)
        self.assertEqual("b" * 40, worker.published_revision([first, second], lambda _: True))

    def test_skips_draft_missing_asset_foreign_tag_and_off_mainline(self):
        good = self.release("c" * 40, "2026-10-01")
        flawed = {name: self.release() for name in ["draft", "checksum", "archive", "version tag", "short"]}
        flawed["draft"]["draft"] = True
        flawed["checksum"]["assets"].pop()
        flawed["archive"]["assets"].pop(0)
        flawed["version tag"]["tag_name"] = "a" * 40
        flawed["short"] = self.release("a" * 12)
        for name, release in flawed.items():
            self.assertEqual("c" * 40, worker.published_revision([release, good], lambda _: True), name)
        self.assertEqual("c" * 40, worker.published_revision(
            [self.release(), good], lambda sha: sha == "c" * 40))

    def test_no_artifact_is_failure_not_source_fallback(self):
        with self.assertRaises(RuntimeError):
            worker.published_revision([], lambda _: True)
        self.assertLess(worker.version_tuple("chaos 47.9.0"), worker.version_tuple("chaos 47.10.0"))
        self.assertLess(
            worker.version_tuple("chaos 47.15.0.1795125776"),
            worker.version_tuple("chaos 47.17.0+91be45ed"),
        )
        self.assertLess(
            worker.version_tuple("chaos 47.16.0+deadbeef"),
            worker.version_tuple("chaos 47.17.0+91be45ed"),
        )
        # Same-release builds with SemVer build metadata compare equal on the
        # numeric tuple (downgrade guard only fires across release numbers).
        self.assertEqual(
            worker.version_tuple("chaos 47.17.0+91be45ed"),
            worker.version_tuple("chaos 47.17.0+d1bee185-dirty"),
        )
        for bad in ("chaos arbitrary shell", "chaos 47.17.0+", "chaos 47.17.0+bad shell"):
            with self.assertRaises(RuntimeError):
                worker.version_tuple(bad)


class WorkerTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        config = self.root / "config"
        config.mkdir()
        (config / "settings.json").write_text("{}")
        (self.root / "runs" / ("a" * 32)).mkdir(parents=True)
        initial = dict(id="a" * 32, operation="both", state="starting", step="accepted")
        gate.atomic(self.root / "current.json", initial)
        gate.atomic(self.root / "runs" / ("a" * 32) / "status.json", initial)
        self.patches = [patch.object(worker, "ROOT", self.root), patch.object(worker, "CONFIG", config),
                        # No Docker or systemd here: no container mounts
                        # anything, and every latched unit has exited.
                        patch.object(worker, "mounted_sources", return_value=set()),
                        patch.object(worker, "unit_exited", return_value=True),
                        patch.object(worker, "trim", return_value={"caches": {"default": "ran"}})]
        for p in self.patches:
            p.start()
            self.addCleanup(p.stop)
        self.w = worker.Worker("both")
        self.addCleanup(lambda: self.w.log.close())

    def test_both_stops_if_rails_fails_and_never_exposes_error(self):
        with patch.object(self.w, "checkout"), \
             patch.object(self.w, "deploy_rails", side_effect=RuntimeError("SECRET")), \
             patch.object(self.w, "update_chaos") as runtime:
            self.w.execute()
        runtime.assert_not_called()
        self.assertEqual("failed", self.w.data["state"])
        self.assertNotIn("SECRET", json.dumps(self.w.data))
        self.assertIn("SECRET", (self.w.directory / "private.log").read_text())

    def test_partial_is_not_overwritten_with_success(self):
        with patch.object(self.w, "checkout"), patch.object(self.w, "deploy_rails"), \
             patch.object(self.w, "update_chaos",
                          side_effect=lambda: self.w.report("busy", state="partial", skipped=[7])):
            self.w.execute()
        self.assertEqual("partial", self.w.data["state"])

    def make_run(self, run, state, repo=True):
        directory = self.root / "runs" / run
        directory.mkdir(exist_ok=True)
        gate.atomic(directory / "status.json", dict(id=run, operation="rails", state=state, step="x"))
        (directory / "private.log").write_text("log")
        if repo:
            (directory / "repo" / "app").mkdir(parents=True)
            (directory / "repo" / "app" / "file.rb").write_text("source")
        return directory

    def clone(self):
        (self.w.repo / ".git").mkdir(parents=True)

    def test_a_finished_run_loses_its_checkout_and_keeps_its_receipt_and_log(self):
        # Success and failure both: the cleanup is in the finally path (#1057).
        for failure in (None, RuntimeError("SECRET")):
            with self.subTest(failure=failure):
                self.w.data.update(state="running")
                with patch.object(self.w, "checkout", side_effect=self.clone), \
                     patch.object(self.w, "deploy_rails", side_effect=failure), \
                     patch.object(self.w, "update_chaos"):
                    self.w.execute()
                self.assertEqual("failed" if failure else "success", self.w.data["state"])
                self.assertFalse(self.w.repo.exists())
                self.assertTrue((self.w.directory / "status.json").exists())
                self.assertTrue((self.w.directory / "private.log").exists())
                self.w.log = (self.w.directory / "private.log").open("a")

    def test_a_deferred_rails_deploy_ends_deferred_and_rebuilds_nothing(self):
        def deferred():
            self.w.report("deferred: backups still running at the wait limit; nothing deployed",
                          backup_wait="deferred")
            raise worker.BackupsDeferred("backups still running at the wait limit")
        with patch.object(self.w, "checkout"), patch.object(self.w, "deploy_rails", side_effect=deferred), \
             patch.object(self.w, "update_chaos") as runtime:
            self.w.execute()
        runtime.assert_not_called()
        self.assertEqual("deferred", self.w.data["state"])
        self.assertTrue(self.w.data["step"].startswith("deferred: "))

    def test_a_superseded_run_loses_its_checkout(self):
        def superseded():
            self.clone()
            self.w.report("master moved on; nothing deployed", state="superseded")
        with patch.object(self.w, "checkout", side_effect=superseded):
            self.w.execute()
        self.assertFalse(self.w.repo.exists())

    def test_a_run_clears_finished_runs_and_leaves_a_running_one(self):
        old = [self.make_run(c * 32, state) for c, state in
               (("b", "success"), ("c", "failed"), ("d", "partial"), ("e", "interrupted"), ("f", "superseded"))]
        running = self.make_run("9" * 32, "running")
        starting = self.make_run("8" * 32, "starting")
        with patch.object(self.w, "checkout", side_effect=self.clone), \
             patch.object(self.w, "deploy_rails"), patch.object(self.w, "update_chaos"):
            self.w.execute()
        for directory in old:
            self.assertFalse((directory / "repo").exists(), directory.name)
            self.assertEqual("log", (directory / "private.log").read_text())
            self.assertTrue((directory / "status.json").exists())
        self.assertTrue((running / "repo" / "app" / "file.rb").exists())
        self.assertTrue((starting / "repo" / "app" / "file.rb").exists())

    def test_prune_is_idempotent_and_skips_unreadable_receipts(self):
        self.make_run("b" * 32, "success")
        broken = self.make_run("c" * 32, "success")
        (broken / "status.json").write_text("{not json")
        self.make_run("d" * 32, "failed", repo=False)
        self.assertEqual(["b" * 32], worker.prune_checkouts(set()))
        self.assertEqual([], worker.prune_checkouts(set()))
        self.assertTrue((broken / "repo").exists())

    def test_a_checkout_a_container_still_mounts_is_kept(self):
        # Kamal's client timed out and its container couldn't be removed:
        # the run fails, and its clone stays while the container holds it.
        held = self.make_run("b" * 32, "failed")
        with patch.object(worker, "mounted_sources",
                          return_value={str(self.w.repo), str(held / "repo" / "app")}), \
             patch.object(self.w, "checkout", side_effect=self.clone), \
             patch.object(self.w, "deploy_rails", side_effect=RuntimeError("timeout")):
            self.w.execute()
        self.assertEqual("failed", self.w.data["state"])
        self.assertTrue(self.w.repo.exists())
        self.assertTrue((held / "repo").exists())
        self.assertIn("checkout kept", (self.w.directory / "private.log").read_text())
        # Once the container has gone, the next cleanup takes both.
        self.assertEqual(sorted(["a" * 32, "b" * 32]), sorted(worker.prune_checkouts(set())))

    def test_cleanup_is_skipped_while_another_holder_has_the_deployment_lock(self):
        # Mira's reproduction: snapshot and deletion only under the lock. A
        # sweep (or the prune CLI) holds it here for the whole run.
        import fcntl
        old = self.make_run("b" * 32, "success")
        self.w.repo.mkdir()
        self.w.settings["sweep_lock_wait_seconds"] = 0
        with (self.root / "deployment.lock").open("a") as holder:
            fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with patch.object(worker, "mounted_sources",
                              side_effect=AssertionError("snapshot without the lock")):
                self.w.execute()
        self.assertEqual("failed", self.w.data["state"])
        self.assertTrue(self.w.repo.exists())
        self.assertTrue((old / "repo").exists())
        self.assertIn("deployment lock was held", (self.w.directory / "private.log").read_text())

    def test_nothing_is_removed_when_docker_cannot_list_mounts(self):
        old = self.make_run("b" * 32, "success")
        with patch.object(worker, "mounted_sources", return_value=None), \
             patch.object(self.w, "checkout", side_effect=self.clone), \
             patch.object(self.w, "deploy_rails"), patch.object(self.w, "update_chaos"):
            self.w.execute()
            self.assertEqual([], worker.prune_checkouts())
        self.assertTrue(self.w.repo.exists())
        self.assertTrue((old / "repo").exists())
        self.assertIn("checkouts kept", (self.w.directory / "private.log").read_text())

    def test_a_successful_run_trims_the_build_caches_before_it_reports_success(self):
        # #1133, Reed on #1201: under the lock and while the run is still
        # running, so the gate never sees success with the unit still busy
        # pruning. The settings' limit; the outcome goes to the private log only.
        self.w.settings["build_cache_keep_gb"] = 12
        seen = []
        def prune(settings):
            seen.append((settings["build_cache_keep_gb"], self.w.data["state"], self.w.data["step"]))
            return {"caches": {"default": "ran", "kamal": "absent"}, "freed_bytes": 7}
        with patch.object(worker, "trim", side_effect=prune), \
             patch.object(self.w, "checkout", side_effect=self.clone), \
             patch.object(self.w, "deploy_rails"), patch.object(self.w, "update_chaos"):
            self.w.execute()
        self.assertEqual([(12, "starting", "trimming build caches")], seen)
        self.assertEqual("success", self.w.data["state"])
        log = (self.w.directory / "private.log").read_text()
        self.assertIn('build caches: {"caches": {"default": "ran", "kamal": "absent"}, "freed_bytes": 7}', log)
        self.assertNotIn("freed_bytes", json.dumps(self.w.data))

    def test_a_failed_partial_or_deferred_run_leaves_the_trim_to_the_next(self):
        def partial():
            self.w.report("busy", state="partial", skipped=[7])
        def deferred():
            raise worker.BackupsDeferred("backups still running at the wait limit")
        for name, step in (("failed", dict(deploy_rails=RuntimeError("SECRET"))),
                           ("partial", dict(update_chaos=partial)),
                           ("deferred", dict(deploy_rails=deferred))):
            with self.subTest(name), \
                 patch.object(worker, "trim",
                              side_effect=AssertionError("trimmed after a terminal state")), \
                 patch.object(self.w, "checkout"), \
                 patch.object(self.w, "deploy_rails", side_effect=step.get("deploy_rails")), \
                 patch.object(self.w, "update_chaos", side_effect=step.get("update_chaos")):
                self.w.data.update(state="starting")
                self.w.execute()
                self.assertEqual(name, self.w.data["state"])
                self.w.log = (self.w.directory / "private.log").open("a")

    def test_an_unreadable_cache_limit_is_logged_not_raised(self):
        for limit in (None, "lots", 0):
            with self.subTest(limit=limit):
                self.w.settings["build_cache_keep_gb"] = limit
                with patch.object(worker, "trim", side_effect=REAL_TRIM), \
                     patch.object(worker.subprocess, "run") as run:
                    self.w.trim_build_caches()
                run.assert_not_called()
                self.w.log.flush()
                self.assertIn("build caches: {\"error\"", (self.w.directory / "private.log").read_text())

    def test_build_caches_are_not_trimmed_while_another_holder_has_the_lock(self):
        import fcntl
        self.w.settings["sweep_lock_wait_seconds"] = 0
        with (self.root / "deployment.lock").open("a") as holder:
            fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with patch.object(worker, "trim",
                              side_effect=AssertionError("prune without the lock")):
                self.w.execute()
        self.assertEqual("failed", self.w.data["state"])

    # The same name is pinned against Kamal itself in house/stone_deploy_test.rb.
    def test_kamal_builder_is_named_after_the_registry_account(self):
        with tempfile.TemporaryDirectory() as config, patch.object(worker, "CONFIG", Path(config)):
            env = Path(config) / "house.env"
            for line in ("HOUSE_REGISTRY_USER=yourregistry", 'HOUSE_REGISTRY_USER="yourregistry"',
                         "HOUSE_REGISTRY_USER=oldname\nHOUSE_REGISTRY_USER=yourregistry"):
                env.write_text(f"# HOUSE_REGISTRY_USER=other\nHOUSE_IMAGE=x/y\n{line}\n")
                self.assertEqual("buildx_buildkit_kamal-local-docker-container-6d794cc2b5580",
                                 REAL_KAMAL_BUILDER())
            env.write_text("HOUSE_REGISTRY_USER=oldname\nHOUSE_REGISTRY_USER=\n")
            done = subprocess.CompletedProcess([], 0, "", "")
            with patch.object(worker, "kamal_builder", REAL_KAMAL_BUILDER), \
                 patch.object(worker, "build_cache_bytes", return_value=None), \
                 patch.object(worker.subprocess, "run", return_value=done):
                self.assertEqual("failed", REAL_PRUNE_BUILD_CACHES(30)["kamal"])

    @patch.object(worker, "kamal_builder", return_value="kamal-builder")
    def test_prune_build_caches_limits_both_builders(self, _builder):
        done = subprocess.CompletedProcess([], 0, "", "")
        running = subprocess.CompletedProcess([], 0, "true\n", "")
        default_du = subprocess.CompletedProcess([], 0, b'{"BuildCache":[{"Size":32000000001},'
                                                       b'{"Size":17810000000,"Shared":true}]}')
        before = subprocess.CompletedProcess([], 0, b'[{"size":12},{"size":5}]')
        after = subprocess.CompletedProcess([], 0, b'[]')
        answers = [default_du, done, default_du, running, before, done, after]
        with patch.object(worker.subprocess, "run", side_effect=answers) as run:
            self.assertEqual({"default": "ran", "kamal": "ran",
                              "default_bytes": {"before": 49810000001, "after": 49810000001},
                              "kamal_bytes": {"before": 17, "after": 0}}, REAL_PRUNE_BUILD_CACHES(30))
        first, default, second, inspect, third, kamal, fourth = (c.args[0] for c in run.call_args_list)
        self.assertEqual(first, second)
        self.assertIn("/var/run/docker.sock", first)
        self.assertTrue(first[-1].endswith("/system/df?type=build-cache"))
        self.assertEqual(third, fourth)
        self.assertEqual(["docker", "exec", "kamal-builder", "buildctl", "du",
                          "--format", "{{json .}}"], third)
        self.assertEqual(["docker", "builder", "prune", "--force", "--max-used-space", "30g"], default)
        self.assertNotIn("--all", default)
        self.assertEqual("kamal-builder", inspect[-1])
        self.assertEqual(["docker", "exec", "kamal-builder", "buildctl", "prune",
                          "--keep-storage", "30000"], kamal)
        for c in run.call_args_list:
            self.assertLessEqual(c.kwargs["timeout"], worker.PRUNE_TIMEOUT)

    @patch.object(worker, "kamal_builder", return_value="kamal-builder")
    def test_cache_read_failures_neither_skip_prunes_nor_turn_into_zero(self, _builder):
        done = subprocess.CompletedProcess([], 0, "", "")
        running = subprocess.CompletedProcess([], 0, "true\n", "")
        bad = subprocess.CompletedProcess([], 0, b'{"BuildCache":[{"Size":7},{"Size":true}]}')
        good = subprocess.CompletedProcess([], 0, b'[{"size":8}]')
        answers = [bad, done, subprocess.TimeoutExpired("curl", 15), running,
                   subprocess.CalledProcessError(1, "docker"), done, good]
        with patch.object(worker.subprocess, "run", side_effect=answers) as run:
            self.assertEqual({"default": "ran", "kamal": "ran",
                              "default_bytes": {"before": None, "after": None},
                              "kamal_bytes": {"before": None, "after": 8}}, REAL_PRUNE_BUILD_CACHES())
        self.assertEqual(2, sum("prune" in c.args[0] for c in run.call_args_list))

    @patch.object(worker, "kamal_builder", return_value="kamal-builder")
    def test_unreadable_or_incomplete_cache_totals_are_unknown(self, _builder):
        for data in (b"", b"\xff", b"{}", b'{"BuildCache":null}', b'{"BuildCache":[{}]}',
                     b'{"BuildCache":[{"Size":-1}]}', b'{"BuildCache":[{"Size":"12GB"}]}'):
            with self.subTest(data=data), patch.object(worker.subprocess, "run",
                                                       return_value=subprocess.CompletedProcess([], 0, data)):
                self.assertIsNone(worker.build_cache_bytes("default"))

    @patch.object(worker, "kamal_builder", return_value="kamal-builder")
    def test_prune_build_caches_reports_a_missing_stopped_or_failing_builder(self, _builder):
        done = subprocess.CompletedProcess([], 0, "", "")
        failed = subprocess.CompletedProcess([], 1, "", "boom")
        missing = subprocess.CompletedProcess([], 1, "", "Error: No such container: x")
        stopped = subprocess.CompletedProcess([], 0, "false\n", "")
        running = subprocess.CompletedProcess([], 0, "true\n", "")
        cases = (([done, missing], {"default": "ran", "kamal": "absent"}),
                 ([failed, stopped], {"default": "failed", "kamal": "stopped"}),
                 ([done, failed], {"default": "ran", "kamal": "failed"}),
                 ([subprocess.TimeoutExpired("docker", 600), running, failed],
                  {"default": "failed", "kamal": "failed"}))
        for answers, expected in cases:
            with self.subTest(expected=expected), \
                 patch.object(worker, "build_cache_bytes", return_value=None) as read, \
                 patch.object(worker.subprocess, "run", side_effect=answers):
                expected["default_bytes"] = {"before": None, "after": None}
                if running in answers:
                    expected["kamal_bytes"] = {"before": None, "after": None}
                self.assertEqual(expected, REAL_PRUNE_BUILD_CACHES(30))
                self.assertEqual(4 if running in answers else 2, read.call_count)
        with self.assertRaises(ValueError), patch.object(worker.subprocess, "run") as run:
            REAL_PRUNE_BUILD_CACHES(0)
        run.assert_not_called()

    # #1352: a fake Docker for the image trim. Each tag maps to (image id,
    # created); containers lists the image ids containers were made from.
    def fake_docker(self, tags, containers, fail=()):
        calls = []
        def run(args, **kwargs):
            calls.append(list(args))
            def answer(out, code=0):
                return subprocess.CompletedProcess(args, code, out, "")
            for prefix in fail:
                if args[:len(prefix)] == list(prefix):
                    return answer("", 1)
            if args[:3] == ["docker", "image", "ls"]:
                return answer("".join(f"{t} {i}\n" for t, (i, _) in tags.items()))
            if args[:3] == ["docker", "ps", "-aq"]:
                return answer("".join(f"c{n}\n" for n in range(len(containers))))
            if args[:3] == ["docker", "container", "inspect"]:
                return answer("".join(f"{i}\n" for i in containers))
            if args[:3] == ["docker", "image", "inspect"]:
                created = {i: c for i, c in tags.values()}
                return answer("".join(f"{i} {created[i]}\n" for i in args[5:]))
            if args[:3] == ["docker", "image", "rm"]:
                return answer("Untagged\n")
            return answer("")
        return calls, run

    def image(self, n):
        return "sha256:" + f"{n:x}".rjust(64, "0")

    def run_tag(self, repo, n):
        return f"{repo}:deploy-" + f"{n:x}".rjust(32, "0")

    def test_runtime_tags_nothing_names_are_retired_and_the_rest_kept(self):
        settings = {"stock_repository": "rt", "development_repository": "dev",
                    "stock_aliases": ["rt:latest"]}
        tags = {self.run_tag("rt", n): (self.image(n), f"2026-12-{n:02d}T00:00:00Z") for n in range(1, 11)}
        tags["rt:latest"] = (self.image(10), "2026-12-10T00:00:00Z")
        tags[self.run_tag("dev", 1)] = (self.image(101), "2026-12-01T00:00:00Z")
        tags["other:deploy-" + "0" * 32] = (self.image(200), "2026-01-01T00:00:00Z")
        tags["rt:not-a-run"] = (self.image(201), "2026-01-01T00:00:00Z")
        gate.atomic(self.root / "pending-rolls.json",
                    {"stock_image": self.run_tag("rt", 4), "residents": [{"image": self.run_tag("rt", 4)}],
                     "vm_approved_images": {"45": self.image(3)}})
        named = {"tags": [self.run_tag("rt", 2)], "image_ids": [self.image(1)]}
        calls, run = self.fake_docker(tags, containers=[self.image(5)])
        with patch.object(worker.subprocess, "run", side_effect=run):
            retired = worker.retired_runtime_tags(settings, named)
        # 1: a VM runner confirmed it. 2: a resident row names it. 3: the
        # queue's VM approval. 4: the queue. 5: a container. 8-10: newest
        # three. dev:1 is its repository's newest. Other repositories and
        # non-run tags are never candidates.
        self.assertEqual([self.run_tag("rt", 6), self.run_tag("rt", 7)], retired)

    def write_run(self, run, operation, state, mtime):
        directory = self.root / "runs" / run
        directory.mkdir(parents=True, exist_ok=True)
        gate.atomic(directory / "status.json", dict(id=run, operation=operation, state=state))
        os.utime(directory / "status.json", (mtime, mtime))

    def test_the_last_working_runtime_image_stays_however_many_builds_failed_after_it(self):
        # Mira on #1373: A then B succeed, C D E build but fail. A goes; B
        # (now running) and A's successor stay whatever the cushion says.
        settings = {"stock_repository": "rt", "development_repository": "dev"}
        runs = {n: f"{n:x}".rjust(32, "0") for n in range(1, 6)}
        tags = {}
        for n in range(1, 6):
            tags[self.run_tag("rt", n)] = (self.image(n), f"2026-12-{n:02d}T00:00:00Z")
            tags[self.run_tag("dev", n)] = (self.image(100 + n), f"2026-12-{n:02d}T00:00:00Z")
        self.write_run(runs[1], "runtime", "success", 1000)
        self.write_run(runs[2], "chaos", "success", 2000)
        for n in (3, 4, 5):
            self.write_run(runs[n], "runtime", "failed", 2000 + n)
        self.write_run("f" * 32, "rails", "success", 9000)
        _, run = self.fake_docker(tags, containers=[])
        with patch.object(worker.subprocess, "run", side_effect=run):
            retired = worker.retired_runtime_tags(settings, {"tags": [], "image_ids": []}, kept=1)
        # Cushion of one keeps 5; the two newest successful runs pin 1 and 2.
        self.assertEqual(sorted([self.run_tag("rt", 3), self.run_tag("rt", 4),
                                 self.run_tag("dev", 3), self.run_tag("dev", 4)]), retired)

    def test_a_queue_of_an_unexpected_shape_keeps_every_image(self):
        for queue in ([], "x", {"residents": ["missing"]}, {"residents": [{"id": 1}]},
                      {"vm_approved_images": ["sha"]}, {"vm_approved_images": []}, {"stock_image": 7},
                      {"stock_image": ""}, {"residents": [{"image": ""}]}, {"vm_approved_images": {"45": ""}}):
            with self.subTest(queue=queue):
                gate.atomic(self.root / "pending-rolls.json", queue)
                self.assertIsNone(worker.queued_images())

    def test_bare_references_are_read_as_latest(self):
        settings = {"stock_repository": "rt", "development_repository": "dev", "stock_aliases": ["dtenner/rt"]}
        tags = {self.run_tag("rt", n): (self.image(n), f"2026-12-{n:02d}T00:00:00Z") for n in range(1, 6)}
        tags["dtenner/rt:latest"] = (self.image(1), "2026-12-01T00:00:00Z")
        _, run = self.fake_docker(tags, containers=[])
        with patch.object(worker.subprocess, "run", side_effect=run):
            retired = worker.retired_runtime_tags(settings, {"tags": ["rt"], "image_ids": []}, kept=1)
        self.assertEqual([self.run_tag("rt", n) for n in (2, 3, 4)], retired)
        self.assertEqual("registry:5000/rt:latest", worker.image_ref("registry:5000/rt"))
        self.assertEqual(self.image(1), worker.image_ref(self.image(1)))

    def test_a_trim_bug_is_logged_and_never_fails_a_verified_deploy(self):
        with patch.object(worker, "trim", side_effect=AttributeError("SECRET")), \
             patch.object(self.w, "checkout", side_effect=self.clone), \
             patch.object(self.w, "deploy_rails"), patch.object(self.w, "update_chaos"):
            self.w.execute()
        self.assertEqual("success", self.w.data["state"])
        log = (self.w.directory / "private.log").read_text()
        self.assertIn('build caches: {"error": "AttributeError"}', log)
        self.assertNotIn("SECRET", log)

    def test_runtime_tags_are_all_kept_when_any_answer_is_missing(self):
        settings = {"stock_repository": "rt", "development_repository": "dev"}
        tags = {self.run_tag("rt", n): (self.image(n), f"2026-12-{n:02d}T00:00:00Z") for n in range(1, 8)}
        named = {"tags": [], "image_ids": []}
        self.assertIsNone(worker.retired_runtime_tags(settings, None))
        for prefix in (("docker", "image", "ls"), ("docker", "ps"), ("docker", "container", "inspect"),
                       ("docker", "image", "inspect")):
            with self.subTest(prefix=prefix):
                _, run = self.fake_docker(tags, containers=[self.image(1)], fail=[prefix])
                with patch.object(worker.subprocess, "run", side_effect=run):
                    self.assertIsNone(worker.retired_runtime_tags(settings, named))
        (self.root / "pending-rolls.json").write_text("{not json")
        _, run = self.fake_docker(tags, containers=[])
        with patch.object(worker.subprocess, "run", side_effect=run):
            self.assertIsNone(worker.retired_runtime_tags(settings, named))

    def test_named_runtime_images_fails_closed(self):
        web = subprocess.CompletedProcess([], 0, "souls-house-web-1\n", "")
        good = '{"tags":["rt:x"],"image_ids":["' + self.image(1) + '"]}'
        cases = ((["", "x"], None), ([web, subprocess.CompletedProcess([], 1, "", "boom")], None),
                 ([web, subprocess.CompletedProcess([], 0, "noise\n", "")], None),
                 ([web, subprocess.CompletedProcess([], 0, '{"tags":[],"image_ids":["latest"]}', "")], None),
                 ([web, subprocess.CompletedProcess([], 0, "warning\n" + good + "\n", "")],
                  {"tags": ["rt:x"], "image_ids": [self.image(1)]}))
        code = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, code)
        (code / "runtime-images.rb").write_text("puts 1")
        for answers, expected in cases:
            answers = [subprocess.CompletedProcess([], 0, a, "") if isinstance(a, str) else a for a in answers]
            with self.subTest(expected=expected), patch.object(worker, "CODE", code), \
                 patch.object(worker.subprocess, "run", side_effect=answers):
                self.assertEqual(expected, worker.named_runtime_images())

    def test_trim_reports_the_bytes_the_disk_freed_and_untags_before_pruning(self):
        order = []
        usage = iter([shutil._ntuple_diskusage(900, 700, 200), shutil._ntuple_diskusage(900, 400, 500)])
        def rm(args, **kwargs):
            order.append(args[:3])
            if args[:3] == ["docker", "info", "--format"]:
                return subprocess.CompletedProcess(args, 0, "/var/lib/docker\n", "")
            return subprocess.CompletedProcess(args, 1 if args[-1] == "rt:refused" else 0, "", "")
        def prune(limit):
            order.append(["prune", limit])
            return {"default": "ran", "kamal": "absent"}
        with patch.object(worker, "named_runtime_images", return_value={"tags": [], "image_ids": []}), \
             patch.object(worker, "retired_runtime_tags", return_value=["rt:a", "rt:refused"]), \
             patch.object(worker, "prune_build_caches", side_effect=prune), \
             patch.object(worker.shutil, "disk_usage", side_effect=lambda path: next(usage)) as disk, \
             patch.object(worker.subprocess, "run", side_effect=rm):
            outcome = REAL_TRIM({"build_cache_keep_gb": 12})
        self.assertEqual({"images": {"untagged": 1, "refused": 1},
                          "caches": {"default": "ran", "kamal": "absent"}, "freed_bytes": 300}, outcome)
        self.assertEqual("/var/lib/docker", disk.call_args.args[0])
        rms = [i for i, step in enumerate(order) if step == ["docker", "image", "rm"]]
        self.assertEqual(2, len(rms))
        self.assertLess(max(rms), order.index(["prune", 12]))

    def test_trim_keeps_every_image_when_it_cannot_tell_what_is_named(self):
        with patch.object(worker, "named_runtime_images", return_value=None), \
             patch.object(worker, "prune_build_caches", return_value={"default": "ran", "kamal": "ran"}), \
             patch.object(worker, "docker_free_bytes", side_effect=[100, 100]), \
             patch.object(worker.subprocess, "run", side_effect=AssertionError("no docker call")):
            outcome = REAL_TRIM({})
        self.assertEqual({"images": {"kept": "unknown"}, "caches": {"default": "ran", "kamal": "ran"},
                          "freed_bytes": 0}, outcome)
        failed = subprocess.CompletedProcess([], 1, "", "boom")
        with patch.object(worker.subprocess, "run", return_value=failed), \
             patch.object(worker.shutil, "disk_usage", side_effect=AssertionError("guessed a filesystem")):
            self.assertIsNone(worker.docker_free_bytes())
        with patch.object(worker, "docker_free_bytes", side_effect=[None, 5]), \
             patch.object(worker, "named_runtime_images", return_value=None), \
             patch.object(worker, "prune_build_caches", return_value={}):
            self.assertIsNone(REAL_TRIM({})["freed_bytes"])

    def test_mounted_sources_reads_every_container_and_fails_closed(self):
        listed = subprocess.CompletedProcess([], 0, "c1\nc2\n", "")
        inspected = subprocess.CompletedProcess([], 0, "/var/lib/x/repo\n\n/etc/y\n", "")
        failed = subprocess.CompletedProcess([], 1, "", "boom")
        with patch.object(worker.subprocess, "run", side_effect=[listed, inspected]) as run:
            self.assertEqual({"/var/lib/x/repo", "/etc/y"}, REAL_MOUNTED_SOURCES())
        self.assertIn("-aq", run.call_args_list[0].args[0])
        self.assertEqual(["c1", "c2"], run.call_args_list[1].args[0][-2:])
        for answers in ([failed], [listed, failed], [subprocess.TimeoutExpired("docker", 60)],
                        [FileNotFoundError()]):
            with patch.object(worker.subprocess, "run", side_effect=answers):
                self.assertIsNone(REAL_MOUNTED_SOURCES())
        with patch.object(worker.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "", "")):
            self.assertEqual(set(), REAL_MOUNTED_SOURCES())

    def test_in_use_matches_the_clone_and_below_but_not_a_sibling(self):
        repo = Path("/r/runs/a/repo")
        self.assertTrue(worker.in_use(repo, {"/r/runs/a/repo"}))
        self.assertTrue(worker.in_use(repo, {"/r/runs/a/repo/agent-runtime"}))
        self.assertFalse(worker.in_use(repo, {"/r/runs/a/repo2", "/r/runs/a"}))

    def test_a_latched_run_whose_unit_has_not_exited_keeps_its_checkout(self):
        # The gate writes interrupted for a deactivating worker too.
        run = "b" * 32
        directory = self.make_run(run, "interrupted")
        gate.atomic(self.root / "runtime-latch.json", dict(id=run, operation="runtime", state="interrupted"))
        with patch.object(worker, "unit_exited", return_value=False) as unit:
            self.assertEqual([], worker.prune_checkouts(set()))
        unit.assert_called_with("runtime")
        self.assertTrue((directory / "repo").exists())
        self.assertEqual([run], worker.prune_checkouts(set()))

    def test_a_symlinked_checkout_is_unlinked_not_followed(self):
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "keep").write_text("x")
        directory = self.make_run("b" * 32, "success", repo=False)
        (directory / "repo").symlink_to(outside)
        self.assertEqual(["b" * 32], worker.prune_checkouts(set()))
        self.assertFalse((directory / "repo").is_symlink())
        self.assertTrue((outside / "keep").exists())

    def test_worker_lock_rejects_overlap(self):
        import fcntl
        self.w.settings["sweep_lock_wait_seconds"] = 0
        with (self.root / "deployment.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with patch.object(self.w, "checkout") as checkout:
                self.w.execute()
            checkout.assert_not_called()
        self.assertEqual("failed", self.w.data["state"])

    def test_deploy_starting_during_a_sweep_waits_instead_of_failing(self):
        import fcntl
        lock = (self.root / "deployment.lock").open("w")
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        # The sweep's pass ends while the deploy is waiting.
        with patch.object(worker.time, "sleep", side_effect=lambda _s: lock.close()), \
             patch.object(self.w, "checkout") as checkout, \
             patch.object(self.w, "deploy_rails"), patch.object(self.w, "update_chaos"):
            self.w.execute()
        checkout.assert_called_once()
        self.assertEqual("success", self.w.data["state"])

    def test_rebuild_admitted_on_busy_only_queue_rechecks_hold_under_the_lock(self):
        # Gate admits a rebuild while the queue is busy-only; before the
        # worker gets the deployment lock, a sweep holds a roll. The worker
        # must not replace that queue.
        run = "b" * 32
        (self.root / "runs" / run).mkdir()
        gate.atomic(self.root / "runs" / run / "status.json",
                    dict(id=run, operation="runtime", state="partial", step="busy"))
        queue = {"run": run, "chaos_version": "chaos 1", "held": [],
                 "residents": [{"id": 9, "image": "stock:deploy-x"}]}
        gate.atomic(self.root / "pending-rolls.json", queue)
        (self.root / "roll-resident.rb").write_text("")
        with patch.object(gate, "ROOT", self.root), patch.object(gate, "active", return_value=False), \
             patch.object(gate.subprocess, "run"):
            gate.atomic(self.root / "current.json", json.loads(
                (self.root / "runs" / run / "status.json").read_text()))
            admitted = gate.request("runtime", "c" * 40)
        s = worker.Sweeper()
        with patch.object(worker, "CODE", self.root), \
             patch.object(s, "rails", side_effect=RuntimeError("roll broke")):
            self.assertEqual("0 waiting, 1 held", s.sweep())
        held = (self.root / "pending-rolls.json").read_text()
        w = worker.Worker("runtime")
        self.addCleanup(lambda: w.log.close())
        self.assertEqual(admitted["id"], w.data["id"])
        with patch.object(w, "checkout") as checkout, patch.object(w, "rebuild_residents") as rebuild:
            w.execute()
        checkout.assert_not_called()
        rebuild.assert_not_called()
        self.assertEqual("failed", w.data["state"])
        self.assertEqual(held, (self.root / "pending-rolls.json").read_text())

    def test_rails_still_deploys_past_a_held_queue(self):
        gate.atomic(self.root / "pending-rolls.json", {"run": "b" * 32, "held": [9], "residents": []})
        self.w.data["operation"] = "rails"
        with patch.object(self.w, "checkout"), patch.object(self.w, "deploy_rails") as rails, \
             patch.object(self.w, "check_runtime_change"):
            self.w.execute()
        rails.assert_called_once()
        self.assertEqual("success", self.w.data["state"])

    def test_success_only_after_both_phases(self):
        calls = []
        with patch.object(self.w, "checkout", side_effect=lambda: calls.append("checkout")), \
             patch.object(self.w, "deploy_rails", side_effect=lambda: calls.append("rails")), \
             patch.object(self.w, "update_chaos", side_effect=lambda: calls.append("chaos")):
            self.w.execute()
        self.assertEqual(["checkout", "rails", "chaos"], calls)
        self.assertEqual("success", self.w.data["state"])

    def test_subprocess_error_is_private(self):
        with patch.object(worker.subprocess, "run",
                          return_value=subprocess.CompletedProcess([], 1, "SECRET", "OTHER SECRET")):
            with self.assertRaises(RuntimeError) as error:
                self.w.run(["fixture"])
        self.assertNotIn("SECRET", str(error.exception))

    def test_manual_service_restart_cannot_replay_completed_job(self):
        self.w.report("verified", state="success")
        with self.assertRaises(RuntimeError):
            worker.Worker("both")

    def test_kamal_timeout_removes_only_its_named_container(self):
        self.w.settings["tools_image"] = "fixture"
        with patch.object(self.w, "run",
                          side_effect=[subprocess.TimeoutExpired("docker", 7200), None]) as run:
            with self.assertRaises(subprocess.TimeoutExpired):
                self.w.kamal("deploy")
        name = "house-deploy-kamal-" + self.w.data["id"]
        self.assertIn(name, run.call_args_list[0].args[0])
        self.assertEqual(["docker", "rm", "-f", name], run.call_args_list[1].args[0])

    def backup_waiter(self, answers, fence="raised", **settings):
        (self.root / "backup-in-flight.rb").write_text("")
        self.w.settings.update(settings)
        self.w.data["rails_revision"] = "d" * 40
        calls = []

        def rails(code, env=None):
            if "DeployFence" in code:
                calls.append("fence " + ("up" if "raise!" in code else "down"))
                if fence == "fails":
                    raise RuntimeError("could not raise")
                return {"fenced": fence == "raised", "lowered": True}
            calls.append("ask")
            answer = answers.pop(0) if len(answers) > 1 else answers[0]
            if isinstance(answer, Exception):
                raise answer
            return answer

        return calls, rails

    def deploy_with(self, answers, kamal=None, jobs=True, **options):
        calls, rails = self.backup_waiter(answers, **options)

        def recorded(*args):
            calls.append(args[:2])
            if kamal:
                kamal(*args)

        with patch.object(worker, "CODE", self.root), patch.object(self.w, "rails", side_effect=rails), \
             patch.object(self.w, "kamal", side_effect=recorded), \
             patch.object(self.w, "jobs_absent", return_value=not jobs), \
             patch.object(self.w, "run", return_value=""), patch.object(worker.time, "sleep"):
            with self.assertRaises(RuntimeError):  # deferred, or no live containers to verify
                self.w.deploy_rails()
        return calls

    def test_release_switch_waits_for_a_running_thinning_after_the_build(self):
        busy = dict(thinning=[44], backing_up=[])
        calls = self.deploy_with([busy, busy, dict(thinning=[], backing_up=[])])
        self.assertEqual([("build", "push"), "fence up", "ask", "ask", "ask", ("deploy", "--skip-push"), "fence down"],
                         calls)
        self.assertEqual([44], self.w.data["waiting_for_backups"])
        self.assertEqual("waited", self.w.data["backup_wait"])
        self.assertEqual("lowered", self.w.data["backup_fence"])

    def test_the_backup_fence_is_lowered_even_when_the_release_switch_fails(self):
        def switch(*args):
            if args[0] == "deploy":
                raise RuntimeError("kamal deploy failed")

        calls = self.deploy_with([dict(thinning=[], backing_up=[])], kamal=switch)
        self.assertEqual([("build", "push"), "fence up", "ask", ("deploy", "--skip-push"), "fence down"], calls)
        self.assertEqual("lowered", self.w.data["backup_fence"])

    def test_a_deferred_deploy_lowers_its_fence_and_never_switches(self):
        calls = self.deploy_with([dict(thinning=[], backing_up=[45], stale_claims=[45])], backup_wait_seconds=0)
        self.assertEqual([("build", "push"), "fence up", "ask", "fence down"], calls)
        self.assertEqual("deferred", self.w.data["backup_wait"])
        self.assertEqual([45], self.w.data["waiting_for_backups"])
        self.assertEqual([45], self.w.data["stale_pause_claims"])
        self.assertNotIn("backups_cut_off", self.w.data)
        self.assertTrue(self.w.data["step"].startswith("deferred: backups still running at the wait limit"))

    def test_a_release_without_the_fence_is_deployed_with_the_claim_wait_alone(self):
        calls = self.deploy_with([dict(thinning=[], backing_up=[])], fence="absent")
        self.assertEqual([("build", "push"), "fence up", "ask", ("deploy", "--skip-push")], calls)
        self.assertEqual("absent", self.w.data["backup_fence"])

    def test_a_fence_that_fails_to_go_up_defers_while_a_job_worker_runs(self):
        calls = self.deploy_with([dict(thinning=[], backing_up=[])], fence="fails")
        self.assertEqual([("build", "push"), "fence up"], calls)
        self.assertEqual("unraised", self.w.data["backup_fence"])
        self.assertEqual("deferred", self.w.data["backup_wait"])

    def test_a_fence_that_fails_to_go_up_with_no_job_worker_deploys(self):
        calls = self.deploy_with([dict(thinning=[], backing_up=[])], fence="fails", jobs=False)
        self.assertEqual([("build", "push"), "fence up", "ask", ("deploy", "--skip-push")], calls)
        self.assertEqual("unraised", self.w.data["backup_fence"])

    def test_the_fence_outlasts_the_wait_a_probe_overrun_and_the_whole_switch(self):
        self.w.settings["backup_wait_seconds"] = 600
        envs = []
        self.backup_waiter([dict(thinning=[], backing_up=[])])
        with patch.object(self.w, "rails", side_effect=lambda code, env=None: envs.append(env) or {"fenced": True}):
            self.assertTrue(self.w.raise_backup_fence())
        ttl = int(envs[0]["FENCE_TTL"])
        self.assertGreater(ttl, 600 + worker.LOOKUP_TIMEOUT + worker.PROBE_TIMEOUT + worker.PROBE_INTERVAL
                           + worker.KAMAL_TIMEOUT)
        self.assertEqual(self.w.data["id"], envs[0]["DEPLOY_ID"])

    def wait_with(self, answers, jobs=True, **settings):
        calls, rails = self.backup_waiter(answers, **settings)
        with patch.object(worker, "CODE", self.root), patch.object(self.w, "rails", side_effect=rails), \
             patch.object(self.w, "jobs_absent", return_value=not jobs), \
             patch.object(worker.time, "sleep") as sleep:
            self.w.wait_for_backups()
        return calls, sleep

    def test_at_the_wait_limit_a_routine_deploy_defers(self):
        with self.assertRaises(worker.BackupsDeferred):
            self.wait_with([dict(thinning=[], backing_up=[45])], backup_wait_seconds=0)
        self.assertEqual("deferred", self.w.data["backup_wait"])
        self.assertEqual([45], self.w.data["waiting_for_backups"])

    def test_an_unread_answer_after_a_running_backup_keeps_waiting(self):
        busy, idle = dict(thinning=[44], backing_up=[]), dict(thinning=[], backing_up=[])
        failure = RuntimeError("transient")
        calls, sleep = self.wait_with([busy, failure, failure, failure, failure, idle])
        self.assertEqual(6, len(calls))
        self.assertEqual(5, sleep.call_count)
        self.assertEqual("waited", self.w.data["backup_wait"])
        self.assertNotIn("backups_cut_off", self.w.data)

    def test_unread_answers_after_a_running_backup_defer_at_the_limit_and_say_who(self):
        busy = dict(thinning=[44], backing_up=[])
        clock = iter([0, 0, 99999])
        with patch.object(worker.time, "monotonic", side_effect=lambda: next(clock)):
            with self.assertRaises(worker.BackupsDeferred):
                self.wait_with([busy, RuntimeError("down")], backup_wait_seconds=60)
        self.assertEqual("deferred", self.w.data["backup_wait"])
        self.assertEqual([44], self.w.data["waiting_for_backups"])

    def test_a_house_that_cannot_be_asked_defers_while_a_job_worker_runs(self):
        with self.assertRaises(worker.BackupsDeferred):
            self.wait_with([RuntimeError("no web container")])
        self.assertEqual("deferred", self.w.data["backup_wait"])

    def test_a_house_that_cannot_be_asked_and_runs_no_job_worker_is_deployed_after_three_tries(self):
        calls, sleep = self.wait_with([RuntimeError("no web container")], jobs=False)
        self.assertEqual(3, len(calls))
        self.assertEqual(2, sleep.call_count)
        self.assertEqual("unread", self.w.data["backup_wait"])

    def test_one_unread_answer_before_any_backup_is_asked_again(self):
        calls, sleep = self.wait_with([RuntimeError("blip"), dict(thinning=[], backing_up=[])])
        self.assertEqual(2, len(calls))
        self.assertEqual("idle", self.w.data["backup_wait"])

    def test_the_wait_outcome_survives_the_steps_that_follow(self):
        self.wait_with([dict(thinning=[44], backing_up=[]), dict(thinning=[], backing_up=[])])
        self.w.report("deploying Rails")
        self.w.report("Rails healthy")
        self.assertEqual("waited", self.w.data["backup_wait"])

    def test_too_little_fence_left_defers_before_the_switch(self):
        clock = iter([0, 0] + [99999] * 20)  # fence raised, wait started, then a long stall
        with patch.object(worker.time, "monotonic", side_effect=lambda: next(clock)):
            calls = self.deploy_with([dict(thinning=[], backing_up=[])], backup_wait_seconds=60)
        self.assertNotIn(("deploy", "--skip-push"), calls)
        self.assertEqual("deferred", self.w.data["backup_wait"])
        self.assertIn("too little backup fence left", self.w.data["step"])
        self.assertEqual("lowered", self.w.data["backup_fence"])

    def test_a_switch_whose_tools_container_could_not_be_removed_keeps_the_fence_up(self):
        def switch(*args):
            if args[0] == "deploy":
                self.w.kamal_uncertain = True
                raise RuntimeError("kamal deploy failed; tools container still there")

        calls = self.deploy_with([dict(thinning=[], backing_up=[])], kamal=switch)
        self.assertEqual([("build", "push"), "fence up", "ask", ("deploy", "--skip-push")], calls)
        self.assertEqual("held", self.w.data["backup_fence"])

    def test_kamal_marks_the_switch_uncertain_when_its_container_survives(self):
        self.w.kamal_uncertain = False
        self.w.settings["tools_image"] = "tools"
        with patch.object(self.w, "run", side_effect=[RuntimeError("timeout"), RuntimeError("rm failed")]):
            with self.assertRaises(RuntimeError):
                self.w.kamal("deploy")
        self.assertTrue(self.w.kamal_uncertain)

    def test_the_web_lookup_inside_a_probe_is_bounded(self):
        with patch.object(self.w, "run", return_value="souls-house-web-x") as run:
            self.w.web()
        self.assertEqual(worker.LOOKUP_TIMEOUT, run.call_args.kwargs["timeout"])

    def test_a_deploy_counts_only_when_both_roles_run_it_and_the_site_answers(self):
        sha, url = "d" * 40, "https://house.example/up"
        self.w.data["rails_revision"] = sha
        self.w.settings["health_url"] = url

        def deploy(web=f"souls-house-web-{sha}", jobs=f"souls-house-jobs-{sha}", site=True):
            asked = []

            def run(args, **kwargs):
                if args[:2] == ["docker", "ps"]:
                    return web if "label=role=web" in args else jobs
                self.assertEqual(("curl", "--fail", url), (args[0], args[1], args[-1]))
                asked.append(url)
                if not site:
                    raise RuntimeError("Subprocess failed; private diagnostics retained")
            self.w.report("deploying")
            with patch.object(self.w, "run", side_effect=run), patch.object(self.w, "kamal"), \
                 patch.object(self.w, "raise_backup_fence", return_value=False), \
                 patch.object(self.w, "wait_for_backups"), patch.object(self.w, "rails") as rails:
                self.w.deploy_rails()
            self.assertIn("RefreshTelegramWebhooksJob", rails.call_args.args[0])
            return asked

        self.assertEqual([url], deploy())
        self.assertEqual("Rails healthy", self.w.data["step"])
        old = "e" * 40
        for broken in [dict(web=f"souls-house-web-{old}"), dict(jobs=f"souls-house-jobs-{old}"), dict(jobs=""),
                       dict(web=f"souls-house-web-{old}\nsouls-house-web-{sha}")]:
            with self.assertRaisesRegex(RuntimeError, "revision mismatch"):
                deploy(**broken)
        with self.assertRaises(RuntimeError):
            deploy(site=False)
        self.assertNotEqual("Rails healthy", self.w.data["step"])

    def test_the_house_is_asked_in_its_one_live_web_container(self):
        def ask(names, answer=""):
            calls = []

            def run(args, **kwargs):
                calls.append((args, kwargs.get("input")))
                return subprocess.CompletedProcess(args, 0, names if args[1] == "ps" else answer, "")
            with patch.object(worker.subprocess, "run", side_effect=run):
                return self.w.rails("puts 1", {"DEPLOY_RESIDENT_ID": "7"}), calls

        answer, calls = ask("web-1\n", 'booting\n{"old": 1}\n{"ok": true}\nbye\n')
        self.assertEqual({"ok": True}, answer)
        self.assertEqual((["docker", "exec", "-i", "-e", "DEPLOY_RESIDENT_ID=7", "web-1",
                           "bin/rails", "runner", "-"], "puts 1"), calls[1])
        for names in ["", "web-1\nweb-2\n"]:
            with self.assertRaisesRegex(RuntimeError, "exactly one live web container"):
                ask(names, '{"ok": true}')

    def test_master_moved_on_deploys_nothing(self):
        self.w.data["expected_revision"] = "c" * 40
        self.w.settings["repository"] = "https://example.test/public.git"
        with patch.object(self.w, "run", side_effect=[None, "d" * 40]), \
             patch.object(self.w, "deploy_rails") as rails, patch.object(self.w, "update_chaos") as chaos:
            self.w.execute()
        rails.assert_not_called()
        chaos.assert_not_called()
        self.assertEqual("superseded", self.w.data["state"])
        self.assertEqual("d" * 40, self.w.data["rails_revision"])

    def test_expected_revision_still_at_master_deploys_it(self):
        self.w.data["expected_revision"] = "c" * 40
        self.w.settings["repository"] = "https://example.test/public.git"
        with patch.object(self.w, "run", side_effect=[None, "c" * 40]), \
             patch.object(self.w, "deploy_rails") as rails, patch.object(self.w, "update_chaos"):
            self.w.execute()
        rails.assert_called_once()
        self.assertEqual("success", self.w.data["state"])
        self.assertEqual("c" * 40, self.w.data["rails_revision"])

    def test_only_public_checkout_overrides_private_umask(self):
        self.w.settings["repository"] = "https://example.test/public.git"
        with patch.object(self.w, "run", side_effect=[None, "b" * 40]) as run:
            self.w.checkout()
        self.assertEqual(0o022, run.call_args_list[0].kwargs["umask"])
        self.assertNotIn("umask", run.call_args_list[1].kwargs)

    def test_subprocess_umask_does_not_change_worker_umask(self):
        path = self.root / "public-file"
        previous = os.umask(0o077)
        try:
            self.w.run([sys.executable, "-c",
                        "from pathlib import Path; Path(__import__('sys').argv[1]).touch()", str(path)],
                       umask=0o022)
            private = self.root / "private-file"
            private.touch()
        finally:
            os.umask(previous)
        self.assertEqual(0o644, path.stat().st_mode & 0o777)
        self.assertEqual(0o600, private.stat().st_mode & 0o777)

    def test_every_operation_is_wired_end_to_end(self):
        root = OPS.parents[1]
        transport = (root / ".github/workflows/deploy-house.yml").read_text()
        install = (OPS / "install").read_text()
        for operation in gate.OPERATIONS:
            self.assertIn(f"operation: {operation}", "".join(
                path.read_text() for path in (root / ".github/workflows").glob("deploy-*.yml")))
            self.assertIn(operation, transport.split('case "$OPERATION" in ')[1].split(")")[0])
            self.assertIn(operation, install.split("for operation in ")[1].split(";")[0])

    def test_rails_deploy_answers_whether_residents_need_a_rebuild(self):
        self.w.data["operation"] = "rails"
        calls = []
        with patch.object(self.w, "checkout"), patch.object(self.w, "deploy_rails"), \
             patch.object(self.w, "check_runtime_change", side_effect=lambda: calls.append("check")), \
             patch.object(self.w, "rebuild_residents") as rebuild:
            self.w.execute()
        self.assertEqual(["check"], calls)
        rebuild.assert_not_called()  # the workflow runs it as its own job
        self.assertEqual("success", self.w.data["state"])

    def test_only_rails_asks_the_rebuild_question(self):
        for operation in ["both", "chaos", "runtime"]:
            self.w.data.update(operation=operation, state="starting")
            with patch.object(self.w, "checkout"), patch.object(self.w, "deploy_rails"), \
                 patch.object(self.w, "update_chaos"), patch.object(self.w, "rebuild_residents"), \
                 patch.object(self.w, "check_runtime_change") as check:
                self.w.execute()
                self.w.log = (self.w.directory / "private.log").open("a")
            check.assert_not_called()

    def runtime_change(self, source, diff="", fail=False):
        self.w.data["rails_revision"] = "d" * 40
        if source:
            gate.atomic(self.root / "runtime-source.json", {"rails_revision": source})
        commands = []

        def run(args, **kwargs):
            commands.append(args)
            if fail and args[:2] == ["git", "fetch"]:
                raise RuntimeError("Subprocess failed; private diagnostics retained")
            return diff if kwargs.get("capture") else None
        with patch.object(self.w, "run", side_effect=run):
            self.w.check_runtime_change()
        return commands

    def test_automatic_rebuild_superseded_when_master_moved_builds_nothing(self):
        self.w.data.update(operation="runtime", expected_revision="c" * 40)
        self.w.settings["repository"] = "https://example.test/public.git"
        with patch.object(self.w, "run", side_effect=[None, "d" * 40]), \
             patch.object(self.w, "rebuild_residents") as rebuild:
            self.w.execute()
        rebuild.assert_not_called()
        self.assertEqual("superseded", self.w.data["state"])

    def test_malformed_source_record_rebuilds_without_failing_rails(self):
        self.w.data["rails_revision"] = "d" * 40
        (self.root / "runtime-source.json").write_text("{not json")
        with patch.object(self.w, "run") as run:
            self.w.check_runtime_change()
        run.assert_not_called()
        self.assertIs(True, self.w.data["runtime_rebuild_needed"])
        self.assertIsNone(self.w.data["runtime_source"])

    def test_same_source_needs_no_rebuild_and_runs_nothing(self):
        self.assertEqual([], self.runtime_change("d" * 40))
        self.assertIs(False, self.w.data["runtime_rebuild_needed"])

    def test_change_under_agent_runtime_needs_a_rebuild(self):
        commands = self.runtime_change("c" * 40, diff="agent-runtime/runtime_hooks.py")
        self.assertIn(["git", "fetch", "--quiet", "--depth", "1", "origin", "c" * 40], commands)
        self.assertEqual(["git", "diff", "--name-only", "c" * 40, "HEAD", "--",
                          "agent-runtime", ":(exclude)agent-runtime/chaos-ref"],
                         commands[-1])
        self.assertIs(True, self.w.data["runtime_rebuild_needed"])
        self.assertEqual("c" * 40, self.w.data["runtime_source"])

    def test_chaos_ref_only_change_needs_no_resident_rebuild_in_real_git(self):
        with tempfile.TemporaryDirectory() as directory:
            git_dir = Path(directory)
            (git_dir / "agent-runtime").mkdir()
            (git_dir / "agent-runtime/chaos-ref").write_text("a" * 40 + "\n")
            (git_dir / "agent-runtime/Dockerfile").write_text("FROM scratch\n")
            for cmd in [
                ["git", "init", "-q"],
                ["git", "config", "user.email", "test@example.test"],
                ["git", "config", "user.name", "Test"],
                ["git", "add", "."],
                ["git", "commit", "-qm", "base"],
            ]:
                subprocess.run(cmd, cwd=git_dir, check=True)
            base = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=git_dir, text=True).strip()
            (git_dir / "agent-runtime/chaos-ref").write_text("b" * 40 + "\n")
            subprocess.run(["git", "commit", "-qam", "bump chaos-ref"], cwd=git_dir, check=True)
            diff = subprocess.check_output(
                ["git", "diff", "--name-only", base, "HEAD", "--", *worker.RUNTIME_PATHS],
                cwd=git_dir, text=True
            )
            self.assertEqual("", diff.strip())
            (git_dir / "agent-runtime/Dockerfile").write_text("FROM scratch\nENV X=1\n")
            subprocess.run(["git", "commit", "-qam", "touch dockerfile"], cwd=git_dir, check=True)
            diff2 = subprocess.check_output(
                ["git", "diff", "--name-only", base, "HEAD", "--", *worker.RUNTIME_PATHS],
                cwd=git_dir, text=True
            )
            self.assertEqual("agent-runtime/Dockerfile", diff2.strip())

    def test_rails_only_change_needs_no_rebuild(self):
        self.runtime_change("c" * 40, diff="")
        self.assertIs(False, self.w.data["runtime_rebuild_needed"])

    def test_unknown_source_or_failed_comparison_rebuilds_without_failing_rails(self):
        self.runtime_change(None)
        self.assertIs(True, self.w.data["runtime_rebuild_needed"])
        self.runtime_change("c" * 40, fail=True)
        self.assertIs(True, self.w.data["runtime_rebuild_needed"])
        self.assertNotIn("Subprocess", json.dumps(self.w.data))

    def test_source_falls_back_to_the_newest_run_that_built_an_image(self):
        def run(name, mtime, **data):
            path = self.root / "runs" / name
            path.mkdir()
            gate.atomic(path / "status.json", data)
            os.utime(path / "status.json", (mtime, mtime))
        run("old", 100, operation="runtime", state="success", rails_revision="1" * 40,
            chaos_version="chaos 1")
        run("new", 200, operation="runtime", state="partial", rails_revision="2" * 40,
            chaos_version="chaos 1")
        run("rails", 300, operation="rails", state="success", rails_revision="3" * 40)
        run("unbuilt", 400, operation="runtime", state="failed", rails_revision="4" * 40)
        run("nobuild", 500, operation="runtime", state="success", rails_revision="5" * 40)
        self.assertEqual("2" * 40, worker.runtime_source())
        gate.atomic(self.root / "runtime-source.json", {"rails_revision": "9" * 40})
        self.assertEqual("9" * 40, worker.runtime_source())

    def test_runtime_operation_only_rebuilds_residents(self):
        self.w.data["operation"] = "runtime"
        with patch.object(self.w, "checkout"), patch.object(self.w, "deploy_rails") as rails, \
             patch.object(self.w, "update_chaos") as chaos, \
             patch.object(self.w, "rebuild_residents") as rebuild:
            self.w.execute()
        rails.assert_not_called()
        chaos.assert_not_called()
        rebuild.assert_called_once()
        self.assertEqual("success", self.w.data["state"])

    def pinned_fixture(self, refs, running="chaos 47.11.0.1", missing=(), inactive=(), on_vm=(),
                       vm=None, vm_states=None):
        """vm maps a VM resident's id to the answers its Rails script gives:
        "image" (what its runner last confirmed, None when unreachable), and
        lists of "start" and "status" results consumed in order."""
        self.w.settings.update(custom_residents={}, stock_repositories=["stock"],
                               stock_repository="stock", stock_aliases=["stock:latest"],
                               development_repository="dev", idle_wait_seconds=0)
        vm_states = vm_states or {}
        residents = [dict(id=i, container_name=f"r{i}", container_image=f"stock:{i}",
                          active=i not in inactive, on_vm=i in on_vm,
                          vm_placement_state=vm_states.get(i, "ready" if i in on_vm else None))
                     for i in range(len(refs))]
        labels = {f"stock:{i}": ref for i, ref in enumerate(refs)}
        vm = {i: dict(answers) for i, answers in (vm or {}).items()}
        for i, answers in vm.items():
            if answers.get("image"):
                labels[answers["image"]] = answers.pop("ref", refs[i])
        self.vm_calls = []
        commands = []

        def run(args, **kwargs):
            commands.append(args)
            if args[:2] == ["docker", "exec"]:
                return running
            if "--version" in args:
                return "chaos 47.11.0.1"
            if args[:4] == ["docker", "image", "inspect", "--format"]:
                return self.BUILT
            return None

        def rails(code, env=None):
            if env is None:
                return {"residents": residents}
            if "DEPLOY_VM_MODE" not in env:
                return {"result": "healthy"}
            self.vm_calls.append(env)
            answers = vm[int(env["DEPLOY_RESIDENT_ID"])]
            if env["DEPLOY_VM_MODE"] == "inspect":
                return {"result": "inspected", "running": bool(answers.get("image")),
                        "image": answers.get("image")}
            return answers[env["DEPLOY_VM_MODE"]].pop(0)
        patches = [
            patch.object(worker, "github", side_effect=AssertionError("pinned must not ask upstream")),
            patch.object(self.w, "rails", side_effect=rails),
            patch.object(self.w, "inspect_image", side_effect=lambda image:
                         {"Config": {"Labels": {"house.souls.chaos-ref": labels[image]}}}),
            patch.object(self.w, "run", side_effect=run),
            patch.object(self.w, "check_runtime_permissions"),
            patch.object(self.w, "container_exists",
                         side_effect=lambda name: int(name[1:]) not in missing),
            patch.object(worker, "CODE", self.root),
            patch.object(worker.time, "sleep"),
        ]
        (self.root / "roll-resident.rb").write_text("")
        (self.root / "roll-vm-resident.rb").write_text("")
        for p in patches:
            p.start()
            self.addCleanup(p.stop)
        return commands

    RUNNING = "sha256:" + "1" * 64
    BUILT = "sha256:" + "2" * 64

    def update_fixture(self, accepted=None, history="ahead"):
        """Update Chaos from c... to n..., where upstream deleted one applied migration."""
        self.pinned_fixture(["c" * 40])
        old, new = "c" * 40, "e" * 40
        gone = "srv/daemon/migrations/001_init.sql"
        trees = {old: {"truncated": False, "tree": [{"path": gone, "sha": "1" * 40, "type": "blob"}]},
                 new: {"truncated": False, "tree": []}}

        def github(path):
            if path == "commits/master":
                return {"sha": new}
            if path.startswith("releases"):
                name = f"chaos-linux-x86_64-{new}.tar.gz"
                return [dict(tag_name="build-" + new, draft=False, published_at="2026-10-14",
                             assets=[{"name": name}, {"name": name + ".sha256"}])]
            if path.startswith("compare/"):
                return {"status": history if path.startswith(f"compare/{old}") else "ahead"}
            return trees[path.split("/")[2].split("?")[0]]
        p = patch.object(worker, "github", side_effect=github)
        p.start()
        self.addCleanup(p.stop)
        if accepted:
            self.w.data["accepted_migrations"] = accepted
        return f"{gone}@{'1' * 40}"

    def test_refused_update_publishes_the_exact_changes_to_accept(self):
        change = self.update_fixture()
        with self.assertRaisesRegex(RuntimeError, "migrations changed"):
            self.w.update_chaos()
        self.assertEqual([change], self.w.data["migration_changes"])
        self.assertIn("migration_changes", gate.FIELDS)
        self.assertNotIn("docker", " ".join(" ".join(c) for c in self.w.run.call_args_list
                                             for c in [c.args[0]]))

    def test_update_with_the_accepted_change_rolls_out(self):
        change = self.update_fixture()
        self.w.data["accepted_migrations"] = [change]
        self.w.update_chaos()
        self.assertEqual("e" * 40, self.w.data["chaos_revision"])
        self.assertEqual("all residents healthy", self.w.data["step"])

    def test_roll_runtime_records_fallback_chaos_ref_only_when_it_differs(self):
        change = self.update_fixture()
        self.w.data["accepted_migrations"] = [change]
        (self.w.repo / "agent-runtime").mkdir(parents=True, exist_ok=True)
        (self.w.repo / "agent-runtime/chaos-ref").write_text("a" * 40 + "\n")
        self.w.update_chaos()
        self.assertEqual("a" * 40, self.w.data["fallback_chaos_ref"])

        self.w.data.pop("fallback_chaos_ref", None)
        self.pinned_fixture(["c" * 40])
        (self.w.repo / "agent-runtime/chaos-ref").write_text("c" * 40 + "\n")
        self.w.rebuild_residents()
        self.assertNotIn("fallback_chaos_ref", self.w.data)

    def test_rebuild_keeps_the_running_chaos_revision(self):
        commands = self.pinned_fixture(["c" * 40, "c" * 40])
        self.w.rebuild_residents()
        build = next(c for c in commands if c[:2] == ["docker", "build"])
        self.assertIn("CHAOS_HEAD=" + "c" * 40, build)
        self.assertEqual("c" * 40, self.w.data["chaos_revision"])
        self.assertEqual("all residents healthy", self.w.data["step"])

    def test_rebuild_records_the_source_it_built_from(self):
        self.pinned_fixture(["c" * 40])
        self.w.data["rails_revision"] = "f" * 40
        self.w.rebuild_residents()
        self.assertEqual("f" * 40, worker.runtime_source())

    def test_rebuild_refused_before_building_records_no_source(self):
        self.pinned_fixture(["c" * 40, "d" * 40])
        self.w.data["rails_revision"] = "f" * 40
        with self.assertRaises(RuntimeError):
            self.w.rebuild_residents()
        self.assertFalse((self.root / "runtime-source.json").exists())

    def test_rebuild_refuses_mixed_revisions(self):
        commands = self.pinned_fixture(["c" * 40, "d" * 40])
        with self.assertRaisesRegex(RuntimeError, "different Chaos revisions"):
            self.w.rebuild_residents()
        self.assertFalse(any(c[:2] == ["docker", "build"] for c in commands))

    def refuses_before_building(self, commands, reason, start=None):
        with self.assertRaisesRegex(RuntimeError, reason):
            (start or self.w.rebuild_residents)()
        self.assertFalse(any(c[:2] == ["docker", "build"] for c in commands), reason)
        self.assertEqual([], self.rolled(), reason)

    def test_a_house_it_does_not_recognise_stops_before_building(self):
        self.refuses_before_building(self.pinned_fixture([]), "No resident containers")
        self.refuses_before_building(self.pinned_fixture([""]), "no source label")
        self.refuses_before_building(
            self.pinned_fixture(["c" * 40], missing=(0,), on_vm=(0,), vm={0: dict(image=None)}),
            "No reachable residents")
        commands = self.pinned_fixture(["c" * 40])
        self.w.settings["stock_repositories"] = ["elsewhere"]
        self.refuses_before_building(commands, "Unrecognised custom image")

    def test_chaos_is_never_moved_back_or_onto_another_line(self):
        for history in ["behind", "diverged"]:
            self.update_fixture(history=history)
            with self.assertRaisesRegex(RuntimeError, "downgrade or divergent"):
                self.w.update_chaos()
            self.assertEqual([], self.rolled())

    def test_a_vm_on_another_binary_is_never_restarted(self):
        def on_the_vm(version):
            run = self.w.run.side_effect
            self.w.run.side_effect = lambda args, **kw: version if self.RUNNING in args else run(args, **kw)
        # A rebuild keeps the Chaos residents run, so any other binary stops it.
        self.vm_fixture(start=[])
        on_the_vm("chaos 47.10.0.1")
        with self.assertRaisesRegex(RuntimeError, "differs from the running one"):
            self.w.rebuild_residents()
        self.assertEqual([], self.rolled())
        # An update may move it forward, never back.
        with self.assertRaisesRegex(RuntimeError, "version downgrade"), \
             patch.object(self.w, "image_version", return_value="chaos 47.12.0.1"):
            self.w.roll_vm_residents([{"id": 1, "running_image": self.RUNNING}], "stock:x",
                                     "chaos 47.11.0.1", [], [])
        self.assertEqual(["inspect"], [env["DEPLOY_VM_MODE"] for env in self.vm_calls])

    def test_a_custom_resident_gets_the_development_image_and_stock_ones_do_not(self):
        commands = self.pinned_fixture(["c" * 40, "c" * 40])
        self.w.settings["custom_residents"] = {"0": "development"}
        self.w.rebuild_residents()
        tag = "deploy-" + "a" * 32
        images = {c.args[1]["DEPLOY_RESIDENT_ID"]: c.args[1]["DEPLOY_RESIDENT_IMAGE"]
                  for c in self.w.rails.call_args_list if c.args[1:]}
        self.assertEqual({"0": f"dev:{tag}", "1": f"stock:{tag}"}, images)
        layer = next(c for c in commands if c[:2] == ["docker", "build"] and f"dev:{tag}" in c)
        self.assertIn(f"MIRA_BASE_IMAGE=stock:{tag}", layer)
        # Both are checked, and the stock one runs the tests that need real Chaos.
        self.assertEqual([call(f"stock:{tag}"), call(f"dev:{tag}")],
                         self.w.check_runtime_permissions.call_args_list)
        self.assertTrue(any("CHAOS_TEST_BIN=/usr/local/bin/chaos" in c and f"stock:{tag}" in c for c in commands))

    def test_rebuild_refuses_a_different_binary_before_rolling_anyone(self):
        self.pinned_fixture(["c" * 40], running="chaos 47.10.0.1")
        with self.assertRaisesRegex(RuntimeError, "differs from the running one"):
            self.w.rebuild_residents()
        self.w.rails.assert_called_once()

    def test_inactive_resident_without_container_is_left_alone(self):
        commands = self.pinned_fixture(["c" * 40, "c" * 40], missing=(1,), inactive=(1,))
        self.w.rebuild_residents()
        self.assertEqual("all residents healthy", self.w.data["step"])
        self.assertEqual([1], self.w.data["absent"])
        touched = [c for c in commands if c[:2] == ["docker", "exec"]]
        self.assertTrue(touched)
        self.assertFalse(any("r1" in c for c in touched))
        rolled = [call.args[1]["DEPLOY_RESIDENT_ID"] for call in self.w.rails.call_args_list
                  if call.args[1:]]
        self.assertEqual(["0"], rolled)

    def test_inactive_resident_on_its_own_vm_is_left_alone(self):
        # A retired throwaway: nothing here to probe, and nothing to roll there.
        commands = self.pinned_fixture(["c" * 40, "c" * 40], missing=(1,), on_vm=(1,), inactive=(1,))
        self.w.rebuild_residents()
        self.assertEqual("all residents healthy", self.w.data["step"])
        self.assertEqual([1], self.w.data["on_vm"])
        self.assertNotIn(call("r1"), self.w.container_exists.call_args_list)
        self.assertFalse(any("r1" in c for c in commands if c[:2] == ["docker", "exec"]))
        self.assertEqual([], self.vm_calls)
        rolled = [c.args[1]["DEPLOY_RESIDENT_ID"] for c in self.w.rails.call_args_list if c.args[1:]]
        self.assertEqual(["0"], rolled)

    def test_active_vm_residents_with_no_live_server_are_left_alone(self):
        # #1292: staged, failed, and retired VM placements have no live server
        # to roll even when the resident row is still active.
        commands = self.pinned_fixture(
            ["c" * 40] * 4, missing=(1, 2, 3), on_vm=(1, 2, 3),
            vm_states={1: "staged", 2: "failed", 3: "retired"})
        steps = []
        report = self.w.report
        with patch.object(self.w, "report", side_effect=lambda step, **fields: (steps.append(step), report(step, **fields))):
            self.w.rebuild_residents()
        self.assertEqual("all residents healthy", self.w.data["step"])
        self.assertNotEqual("partial", self.w.data["state"])
        self.assertEqual([1, 2, 3], self.w.data["vm_without_server"])
        self.assertNotIn("on_vm", self.w.data)
        self.assertNotIn("skipped", self.w.data)
        self.assertIn("active VM residents without a live server left alone", steps)
        self.assertEqual([], self.vm_calls)
        for name in ("r1", "r2", "r3"):
            self.assertNotIn(call(name), self.w.container_exists.call_args_list)
        self.assertFalse(any(c[:2] == ["docker", "exec"] and any(f"r{i}" in c for i in (1, 2, 3))
                             for c in commands))
        rolled = [c.args[1]["DEPLOY_RESIDENT_ID"] for c in self.w.rails.call_args_list if c.args[1:]]
        self.assertEqual(["0"], rolled)
        self.assertIsNone(self.queue())

    def test_active_pending_vm_placement_stays_in_scope_and_marks_run_partial(self):
        # An active pending birth can still start on the old stock alias
        # mid-build, so it must remain in scope rather than looking green.
        self.pinned_fixture(["c" * 40, "c" * 40], missing=(1,), on_vm=(1,),
                            vm_states={1: "pending"}, vm={1: dict(image=None)})
        self.w.rebuild_residents()
        self.assertEqual("partial", self.w.data["state"])
        self.assertEqual([1], self.w.data["skipped"])
        self.assertEqual(["inspect"], [env["DEPLOY_VM_MODE"] for env in self.vm_calls])
        self.assertEqual([1], self.queue()["external_skipped"])

    def vm_fixture(self, start, status=(), image=None, ref=None, refs=("c" * 40, "c" * 40)):
        answers = dict(image=image or self.RUNNING, start=list(start), status=list(status))
        if ref:
            answers["ref"] = ref
        return self.pinned_fixture(list(refs), missing=(1,), on_vm=(1,), vm={1: answers})

    def test_active_resident_on_its_own_vm_gets_the_built_image_by_id(self):
        commands = self.vm_fixture(start=[{"result": "started", "command_id": 77}],
                                   status=[{"result": "pending"}, {"result": "healthy"}])
        self.w.rebuild_residents()
        self.assertEqual("all residents healthy", self.w.data["step"])
        # Never probed or exec'd here: its container is on the VM.
        self.assertNotIn(call("r1"), self.w.container_exists.call_args_list)
        self.assertFalse(any("r1" in c for c in commands if c[:2] == ["docker", "exec"]))
        # The binary it runs now is read from the image its runner confirmed.
        self.assertIn(["docker", "run", "--rm", "--network", "none", "--entrypoint", "chaos",
                       self.RUNNING, "--version"], commands)
        modes = [env["DEPLOY_VM_MODE"] for env in self.vm_calls]
        self.assertEqual(["inspect", "start", "status", "status"], modes)
        start = self.vm_calls[1]
        self.assertEqual(self.BUILT, start["DEPLOY_RESIDENT_IMAGE_ID"])
        self.assertEqual("stock:deploy-" + "a" * 32, start["DEPLOY_RESIDENT_IMAGE"])
        self.assertEqual("77", self.vm_calls[2]["DEPLOY_VM_COMMAND_ID"])
        # Host residents first, then the VM; the alias moves only after both.
        self.assertEqual(["docker", "tag", "stock:deploy-" + "a" * 32, "stock:latest"], commands[-1])

    def test_vm_residents_restart_at_the_same_time(self):
        started = [{"result": "started", "command_id": 70}]
        healthy = [{"result": "healthy"}]
        self.pinned_fixture(["c" * 40] * 3, missing=(1, 2), on_vm=(1, 2),
                            vm={i: dict(image=self.RUNNING, start=list(started), status=list(healthy))
                                for i in (1, 2)})
        barrier = threading.Barrier(2, timeout=5)
        rails = self.w.rails.side_effect

        def together(code, env=None):
            if env and env.get("DEPLOY_VM_MODE") == "status":
                barrier.wait()
            return rails(code, env)
        self.w.rails.side_effect = together
        self.w.rebuild_residents()
        self.assertEqual("all residents healthy", self.w.data["step"])

    def test_with_no_host_canary_one_vm_proves_the_image_first(self):
        # Every resident is on a VM: the first must settle healthy before the
        # others are started.
        started = [{"result": "started", "command_id": 70}]
        healthy = [{"result": "healthy"}]
        self.pinned_fixture(["c" * 40] * 3, missing=(0, 1, 2), on_vm=(0, 1, 2),
                            vm={i: dict(image=self.RUNNING, start=list(started), status=list(healthy))
                                for i in (0, 1, 2)})
        self.w.rebuild_residents()
        self.assertEqual("all residents healthy", self.w.data["step"])
        calls = [(env["DEPLOY_VM_MODE"], env["DEPLOY_RESIDENT_ID"]) for env in self.vm_calls
                 if env["DEPLOY_VM_MODE"] != "inspect"]
        self.assertEqual([("start", "0"), ("status", "0")], calls[:2])

    def test_with_no_host_canary_a_failing_first_vm_touches_no_other(self):
        started = [{"result": "started", "command_id": 70}]
        self.pinned_fixture(["c" * 40] * 3, missing=(0, 1, 2), on_vm=(0, 1, 2),
                            vm={i: dict(image=self.RUNNING, start=list(started),
                                        status=[{"result": "failed"}]) for i in (0, 1, 2)})
        with self.assertRaisesRegex(RuntimeError, "VM resident restart failed"):
            self.w.rebuild_residents()
        starts = [env["DEPLOY_RESIDENT_ID"] for env in self.vm_calls if env["DEPLOY_VM_MODE"] == "start"]
        self.assertEqual(["0"], starts)
        pending = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertFalse(pending["births_allowed"])

    def test_an_unreadable_old_version_holds_that_resident_not_the_queue(self):
        # The probe answers, but not with a version we can parse: that
        # resident is held (as an unreachable one is), and the queue keeps a
        # hold, so the sweep can't roll anyone onto the image unseen.
        self.pinned_fixture(["c" * 40, "c" * 40])
        run = self.w.run.side_effect

        probes = []

        def unreadable(args, **kwargs):
            # The first r0 probe is the pinned pre-check; garble the roll's own.
            if args[:3] == ["docker", "exec", "r0"]:
                probes.append(1)
                if len(probes) > 1:
                    return "chaos ???"
            return run(args, **kwargs)
        self.w.run.side_effect = unreadable
        with self.assertRaisesRegex(RuntimeError, "Unexpected restart result"):
            self.w.rebuild_residents()
        pending = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([0], pending["held"])
        self.assertEqual([1], pending["untouched"])
        self.assertFalse(pending["canary_proven"])

    def test_vm_resident_already_on_the_image_is_current(self):
        self.vm_fixture(start=[{"result": "current"}])
        self.w.rebuild_residents()
        self.assertEqual("all residents healthy", self.w.data["step"])
        self.assertEqual(["inspect", "start"], [env["DEPLOY_VM_MODE"] for env in self.vm_calls])

    def test_unreachable_vm_resident_is_skipped_and_the_run_is_partial(self):
        commands = self.pinned_fixture(["c" * 40, "c" * 40], missing=(1,), on_vm=(1,),
                                       vm={1: dict(image=None)})
        self.w.rebuild_residents()
        self.assertEqual("partial", self.w.data["state"])
        self.assertEqual([1], self.w.data["skipped"])
        self.assertEqual(["inspect"], [env["DEPLOY_VM_MODE"] for env in self.vm_calls])
        # Resident 0 proved the image, so births move to it even though the run is partial.
        self.assertEqual(["docker", "tag", "stock:deploy-" + "a" * 32, "stock:latest"], commands[-1])

    def assert_vm_resident_skipped(self, answer):
        commands = self.vm_fixture(start=[{"result": answer}])
        self.w.rebuild_residents()
        self.assertEqual("partial", self.w.data["state"])
        self.assertEqual([1], self.w.data["skipped"])
        self.assertNotIn("status", [env["DEPLOY_VM_MODE"] for env in self.vm_calls])
        self.assertEqual(["docker", "tag", "stock:deploy-" + "a" * 32, "stock:latest"], commands[-1])

    def test_busy_vm_resident_is_skipped(self):
        self.assert_vm_resident_skipped("busy")

    def test_vm_resident_unreachable_at_start_is_skipped(self):
        self.assert_vm_resident_skipped("unavailable")

    def test_busy_host_resident_still_moves_births_to_the_proven_image(self):
        # The stale-birth bug: a run that skips one busy resident used to leave
        # the alias on the previous complete run, so new VMs got old Chaos.
        commands = self.pinned_fixture(["c" * 40, "c" * 40])
        rails = self.w.rails.side_effect
        self.w.rails.side_effect = lambda code, env=None: (
            rails(code, env) if env is None or env["DEPLOY_RESIDENT_ID"] == "0" else {"result": "busy"})
        self.w.rebuild_residents()
        self.assertEqual("partial", self.w.data["state"])
        self.assertEqual([1], self.w.data["skipped"])
        self.assertTrue(self.w.data["births_image_moved"])
        pending = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([1], [r["id"] for r in pending["residents"]])
        self.assertEqual("stock:deploy-" + "a" * 32, pending["residents"][0]["image"])
        self.assertEqual(["docker", "tag", "stock:deploy-" + "a" * 32, "stock:latest"], commands[-1])

    def backup_paused(self, refs, paused, failing_execs=None):
        """Residents in `paused` are paused by their backup (#765): `docker
        exec` into them fails the way Docker reports a paused container,
        `failing_execs` times each (None: every time)."""
        commands = self.pinned_fixture(refs)
        run = self.w.run.side_effect
        left = {name: failing_execs for name in paused}

        def fake(args, **kwargs):
            if args[:2] == ["docker", "exec"] and args[2] in left:
                n = left[args[2]]
                if n is None or n > 0:
                    left[args[2]] = None if n is None else n - 1
                    commands.append(args)
                    raise worker.ContainerPaused("Container is paused; private diagnostics retained")
            return run(args, **kwargs)
        self.w.run.side_effect = fake
        return commands

    def test_the_pause_is_read_from_dockers_own_failure(self):
        # Not from a later inspect, which a backup ending in between would
        # answer "not paused" and so latch the run (Mira, #1068).
        self.assertTrue(worker.PAUSED_EXEC.search(
            "Error response from daemon: Container hk-agent-019f858c is paused, unpause the container before exec"))
        self.assertFalse(worker.PAUSED_EXEC.search("Error response from daemon: No such container: hk-agent-1"))

    def test_run_names_a_paused_exec_from_its_own_failure(self):
        paused = subprocess.CompletedProcess([], 1, "", "Error response from daemon: Container hk-agent-1 "
                                             "is paused, unpause the container before exec\n")
        other = subprocess.CompletedProcess([], 1, "", "Error response from daemon: No such container: hk-agent-1\n")
        with patch.object(worker.subprocess, "run", return_value=paused):
            with self.assertRaises(worker.ContainerPaused):
                self.w.run(["docker", "exec", "hk-agent-1", "chaos", "--version"], capture=True)
        with patch.object(worker.subprocess, "run", return_value=other):
            with self.assertRaises(RuntimeError) as raised:
                self.w.run(["docker", "exec", "hk-agent-1", "chaos", "--version"], capture=True)
            self.assertNotIsInstance(raised.exception, worker.ContainerPaused)

    def test_a_resident_paused_by_its_backup_is_waited_for_not_latched(self):
        # Paused for one exec, then free: the backup ended mid-probe.
        commands = self.backup_paused(["c" * 40, "c" * 40], ["r1"], failing_execs=1)
        self.w.rebuild_residents()
        self.assertEqual("all residents healthy", self.w.data["step"])
        self.assertFalse(any(c[:2] == ["docker", "inspect"] and "r1" in c for c in commands))
        rolled = [c.args[1]["DEPLOY_RESIDENT_ID"] for c in self.w.rails.call_args_list if c.args[1:]]
        self.assertEqual(["0", "1"], sorted(rolled))
        worker.time.sleep.assert_called_with(15)

    def test_a_resident_still_paused_after_the_wait_owes_its_preflight_to_the_sweep(self):
        self.backup_paused(["c" * 40, "c" * 40], ["r1"])
        self.w.settings["backup_wait_seconds"] = 0
        self.w.rebuild_residents()
        self.assertEqual("partial", self.w.data["state"])
        self.assertEqual([1], self.w.data["skipped"])
        self.assertEqual([1], self.w.data["deferred"])
        pending = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([{"id": 1, "stock": True, "image": "stock:deploy-" + "a" * 32,
                           "preflight": {"container_name": "r1", "pinned": True}}], pending["residents"])
        self.assertEqual([], pending["held"])
        rolled = [c.args[1]["DEPLOY_RESIDENT_ID"] for c in self.w.rails.call_args_list if c.args[1:]]
        self.assertEqual(["0"], rolled)

    def test_a_run_interrupted_after_its_first_queue_write_leaves_every_check_owed(self):
        # Mira on 7e3e6a2d: interrupted there, a paused resident was already
        # sweepable without its version check. Now every entry starts owing it.
        self.backup_paused(["c" * 40, "c" * 40], ["r1"])
        self.w.settings["backup_wait_seconds"] = 0
        real = worker.atomic

        class Interrupted(BaseException):
            pass

        def interrupt_after_first_queue_write(path, data):
            real(path, data)
            if path == worker.pending_rolls():
                raise Interrupted
        with patch.object(worker, "atomic", side_effect=interrupt_after_first_queue_write):
            with self.assertRaises(Interrupted):
                self.w.rebuild_residents()
        pending = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([{"container_name": "r0", "pinned": True}, {"container_name": "r1", "pinned": True}],
                         [r["preflight"] for r in pending["residents"]])
        rolled = [c.args[1]["DEPLOY_RESIDENT_ID"] for c in self.w.rails.call_args_list if c.args[1:]]
        self.assertEqual([], rolled)

    def test_only_residents_this_run_checked_are_cleared_of_their_preflight(self):
        self.backup_paused(["c" * 40, "c" * 40], ["r1"])
        self.w.settings["backup_wait_seconds"] = 0
        self.w.rebuild_residents()
        pending = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([1], [r["id"] for r in pending["residents"] if "preflight" in r])

    def test_an_exec_failure_that_is_not_a_pause_still_fails_the_run(self):
        self.pinned_fixture(["c" * 40, "c" * 40])
        run = self.w.run.side_effect

        def broken(args, **kw):
            if args[:3] == ["docker", "exec", "r1"]:
                raise RuntimeError("Subprocess failed; private diagnostics retained")
            return run(args, **kw)
        self.w.run.side_effect = broken
        with self.assertRaises(RuntimeError):
            self.w.rebuild_residents()
        worker.time.sleep.assert_not_called()

    def test_when_every_resident_stays_paused_the_run_is_partial_not_latched(self):
        self.backup_paused(["c" * 40], ["r0"])
        self.w.settings["backup_wait_seconds"] = 0
        self.w.rebuild_residents()
        self.assertEqual("partial", self.w.data["state"])
        self.assertEqual([0], self.w.data["deferred"])
        rolled = [c.args[1]["DEPLOY_RESIDENT_ID"] for c in self.w.rails.call_args_list if c.args[1:]]
        self.assertEqual([], rolled)
        pending = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual({"container_name": "r0", "pinned": True}, pending["residents"][0]["preflight"])

    def test_partial_run_where_nothing_ran_the_image_keeps_the_alias(self):
        commands = self.pinned_fixture(["c" * 40])
        rails = self.w.rails.side_effect
        self.w.rails.side_effect = lambda code, env=None: (
            rails(code, env) if env is None else {"result": "busy"})
        self.w.rebuild_residents()
        self.assertEqual("partial", self.w.data["state"])
        self.assertFalse(self.w.data["births_image_moved"])
        self.assertFalse(any(c[:2] == ["docker", "tag"] for c in commands))

    def test_custom_resident_alone_does_not_prove_the_stock_image(self):
        commands = self.pinned_fixture(["c" * 40])
        self.w.settings["custom_residents"] = {"0": "development"}
        self.w.rebuild_residents()
        self.assertFalse(self.w.data["births_image_moved"])
        self.assertFalse(any(c[:2] == ["docker", "tag"] for c in commands))

    def test_host_restart_failing_after_a_healthy_resident_does_not_move_the_alias(self):
        commands = self.pinned_fixture(["c" * 40, "c" * 40])
        rails = self.w.rails.side_effect
        self.w.rails.side_effect = lambda code, env=None: (
            rails(code, env) if env is None or env["DEPLOY_RESIDENT_ID"] == "0" else {"result": "broken"})
        with self.assertRaisesRegex(RuntimeError, "Unexpected restart result"):
            self.w.rebuild_residents()
        self.assertFalse(any(c[:2] == ["docker", "tag"] for c in commands))

    def outcomes(self, outcomes):
        rails = self.w.rails.side_effect
        self.w.rails.side_effect = lambda code, env=None: (
            rails(code, env) if env is None or env["DEPLOY_RESIDENT_ID"] not in outcomes
            else {"result": outcomes[env["DEPLOY_RESIDENT_ID"]]})

    def rolled(self):
        return [c.args[1]["DEPLOY_RESIDENT_ID"] for c in self.w.rails.call_args_list
                if c.args[1:] and "DEPLOY_VM_MODE" not in c.args[1]]

    def test_failed_canary_leaves_everyone_else_untouched(self):
        # 0 is busy, so 1 is the canary; it fails, and 2 is never rolled.
        commands = self.pinned_fixture(["c" * 40, "c" * 40, "c" * 40])
        self.outcomes({"0": "busy", "1": "broken"})
        with self.assertRaisesRegex(RuntimeError, "Unexpected restart result"):
            self.w.rebuild_residents()
        self.assertEqual(["0", "1"], self.rolled())
        pending = json.loads((self.root / "pending-rolls.json").read_text())
        # The busy one is still owed a roll, but the sweep won't give it one
        # until an operator has looked (no canary proved the image).
        self.assertEqual([0], [r["id"] for r in pending["residents"]])
        self.assertEqual([1], pending["held"])
        self.assertEqual([2], pending["untouched"])
        self.assertFalse(pending["canary_proven"])
        self.assertFalse(pending["births_allowed"])
        self.assertFalse((self.w.directory / "resident-2.json").exists())
        self.assertFalse(any(c[:2] == ["docker", "tag"] for c in commands))

    def test_failure_after_the_canary_does_not_stop_the_others(self):
        commands = self.pinned_fixture(["c" * 40] * 4)
        self.outcomes({"0": "busy", "2": "broken"})
        with self.assertRaisesRegex(RuntimeError, "Unexpected restart result"):
            self.w.rebuild_residents()
        self.assertEqual(["0", "1"], self.rolled()[:2])
        self.assertEqual({"2", "3"}, set(self.rolled()[2:]))
        pending = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([0], [r["id"] for r in pending["residents"]])
        self.assertEqual([2], pending["held"])
        self.assertTrue(pending["canary_proven"])
        self.assertTrue((self.w.directory / "resident-3.json").exists())
        self.assertFalse(any(c[:2] == ["docker", "tag"] for c in commands))

    def test_after_the_canary_residents_roll_at_the_same_time(self):
        # Four residents after the canary, four workers: each roll waits until
        # all four are in flight, which only happens if they run at once.
        self.pinned_fixture(["c" * 40] * 5)
        self.w.settings["roll_concurrency"] = 4
        barrier = threading.Barrier(4, timeout=5)
        rails = self.w.rails.side_effect

        def together(code, env=None):
            if env and env.get("DEPLOY_RESIDENT_ID") not in (None, "0") and "DEPLOY_VM_MODE" not in env:
                barrier.wait()
            return rails(code, env)
        self.w.rails.side_effect = together
        self.w.rebuild_residents()
        self.assertEqual("all residents healthy", self.w.data["step"])
        self.assertEqual("0", self.rolled()[0])

    def test_custom_resident_is_never_the_canary_when_a_stock_one_can_be(self):
        self.pinned_fixture(["c" * 40, "c" * 40])
        self.w.settings["custom_residents"] = {"0": "development"}
        self.w.rebuild_residents()
        self.assertEqual(["1", "0"], self.rolled())

    def test_downgrade_is_refused_before_anyone_rolls(self):
        self.pinned_fixture(["c" * 40, "c" * 40])
        # The pinned pre-check reads 47.11 everywhere; then resident 1's own
        # probe reports a newer binary than the one built.
        run = self.w.run.side_effect
        probes = []

        def probe(args, **kw):
            if args[:3] == ["docker", "exec", "r1"]:
                probes.append(1)
                if len(probes) > 1:
                    return "chaos 47.12.0.1"
            return run(args, **kw)
        self.w.run.side_effect = probe
        with self.assertRaisesRegex(RuntimeError, "downgrade"):
            self.w.rebuild_residents()
        self.assertEqual([], self.rolled())
        # Nor does the minute sweep find a queue and roll them onto it.
        self.assertIsNone(self.queue())

    def assert_queue_survives(self, fail):
        self.pinned_fixture(["c" * 40, "c" * 40])
        rails = self.w.rails.side_effect
        self.w.rails.side_effect = lambda code, env=None: (
            rails(code, env) if env is None else
            {"result": "busy"} if env["DEPLOY_RESIDENT_ID"] == "0" else fail("rails"))
        run = self.w.run.side_effect
        probes = []

        def probe(args, **kw):
            # The first r1 probe is the pinned pre-check; fail the roll's own.
            if args[:3] == ["docker", "exec", "r1"]:
                probes.append(1)
                if len(probes) > 1:
                    return fail("probe")
            return run(args, **kw)
        self.w.run.side_effect = probe
        with self.assertRaisesRegex(RuntimeError, "Unexpected restart result"):
            self.w.rebuild_residents()
        queue = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([0], [r["id"] for r in queue["residents"]])
        self.assertEqual([1], queue["held"])

    def test_busy_then_rails_timeout_keeps_the_queue(self):
        def fail(where):
            if where == "rails":
                raise subprocess.TimeoutExpired("rails", 300)
            return "chaos 47.11.0.1"
        self.assert_queue_survives(fail)

    def test_busy_then_version_probe_failure_keeps_the_queue(self):
        def fail(where):
            raise OSError("probe")
        self.assert_queue_survives(fail)

    def test_sweep_never_claims_completion_over_an_unresolved_vm(self):
        self.pinned_fixture(["c" * 40, "c" * 40], missing=(1,), on_vm=(1,),
                            vm={1: dict(image=self.RUNNING, start=[{"result": "busy"}], status=[])})
        rails = self.w.rails.side_effect
        self.w.rails.side_effect = lambda code, env=None: (
            {"result": "busy"} if env and env.get("DEPLOY_RESIDENT_ID") == "0"
            and "DEPLOY_VM_MODE" not in env else rails(code, env))
        self.w.rebuild_residents()
        self.assertEqual("partial", self.w.data["state"])
        queue = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([1], queue["external_skipped"])
        s = worker.Sweeper()
        with patch.object(s, "rails", return_value={"result": "healthy"}), \
             patch.object(s, "run"):
            s.sweep()
        receipt = json.loads((self.w.directory / "status.json").read_text())
        self.assertEqual(("partial", [1]), (receipt["state"], receipt["skipped"]))

    # #1029: a VM resident skipped by a run stays owed until it has the image.

    def vm_sweep(self, host=None, vm=(), confirmed=RUNNING, running_version="chaos 47.11.0.1",
                 active=True, placement_state="ready"):
        """One minute-sweep tick. host: the answer every host resident gives;
        vm: the VM script's start/status answers, consumed in order. An
        inspect answers with confirmed (the image the VM's runner last
        confirmed; None when unreachable), whose Chaos is running_version (an
        exception when unreadable). Returns the VM modes called."""
        answers = list(vm)
        modes = []
        self.tagged = []

        def for_id(value, resident_id):
            return value[resident_id] if isinstance(value, dict) else value

        def rails(code, env=None):
            if "DEPLOY_VM_MODE" in env:
                modes.append(env["DEPLOY_VM_MODE"])
                resident_id = int(env["DEPLOY_RESIDENT_ID"])
                if env["DEPLOY_VM_MODE"] == "inspect":
                    seen_image = for_id(confirmed, resident_id)
                    return {"result": "inspected", "running": seen_image is not None, "image": seen_image,
                            "active": for_id(active, resident_id),
                            "placement_state": for_id(placement_state, resident_id)}
                if env["DEPLOY_VM_MODE"] == "start":
                    # The approved image goes to the start, compared under its locks.
                    self.assertEqual(for_id(confirmed, resident_id), env.get("DEPLOY_RESIDENT_EXPECTED_IMAGE_ID"))
                self.assertEqual(self.BUILT, env["DEPLOY_RESIDENT_IMAGE_ID"])
                answer = answers.pop(0)
                if isinstance(answer, Exception):
                    raise answer
                return answer
            return {"result": host}

        def run(args, **kw):
            if args[:3] == ["docker", "image", "inspect"]:
                return self.BUILT
            if args[:2] == ["docker", "tag"]:
                self.tagged.append(args[2:])
            if "--version" in args:
                self.assertIn(confirmed, args, "the version read is of the image the VM runs")
                if isinstance(running_version, Exception):
                    raise running_version
                return running_version
            return None
        s = worker.Sweeper()
        s.settings.update(stock_aliases=["stock:latest"])
        with patch.object(s, "rails", side_effect=rails), patch.object(s, "run", side_effect=run):
            s.sweep()
        self.assertEqual([], answers, "every scripted VM answer was used")
        return modes

    def queue(self):
        path = self.root / "pending-rolls.json"
        return json.loads(path.read_text()) if path.exists() else None

    def receipt(self):
        return json.loads((self.w.directory / "status.json").read_text())

    def test_vm_only_skip_stays_owed_and_the_sweep_rolls_it(self):
        # The host resident rolls; only the VM is busy. The run used to delete
        # the queue here, because no host resident was waiting.
        self.vm_fixture(start=[{"result": "busy"}])
        self.w.rebuild_residents()
        self.assertEqual(("partial", [1], []), (self.w.data["state"], self.w.data["skipped"],
                                                self.w.data["waiting"]))
        self.assertEqual([1], self.queue()["external_skipped"])
        self.assertEqual([], self.queue()["residents"])

        self.assertEqual(["inspect", "start"], self.vm_sweep(vm=[{"result": "busy"}]))
        self.assertEqual([1], self.queue()["external_skipped"])
        self.assertEqual(["inspect", "start"], self.vm_sweep(vm=[{"result": "started", "command_id": 77}]))
        self.assertEqual({"command_id": 77}, {k: v for k, v in self.queue()["vm_rolling"]["1"].items()
                                              if k == "command_id"})
        self.assertEqual(("partial", [1]), (self.receipt()["state"], self.receipt()["skipped"]))
        self.assertEqual(["status"], self.vm_sweep(vm=[{"result": "pending"}]))
        self.assertEqual(["status"], self.vm_sweep(vm=[{"result": "healthy"}]))
        self.assertIsNone(self.queue())
        self.assertEqual(("success", []), (self.receipt()["state"], self.receipt()["skipped"]))

    def test_mixed_roll_where_the_host_finishes_first_keeps_the_vm_owed(self):
        self.pinned_fixture(["c" * 40, "c" * 40], missing=(1,), on_vm=(1,),
                            vm={1: dict(image=self.RUNNING, start=[{"result": "busy"}], status=[])})
        rails = self.w.rails.side_effect
        self.w.rails.side_effect = lambda code, env=None: (
            {"result": "busy"} if env and env.get("DEPLOY_RESIDENT_ID") == "0"
            and "DEPLOY_VM_MODE" not in env else rails(code, env))
        self.w.rebuild_residents()
        self.assertEqual(([0], [1]), ([r["id"] for r in self.queue()["residents"]],
                                      self.queue()["external_skipped"]))
        # The host resident clears first; the VM is still busy. The sweep used
        # to delete the queue as soon as the last host resident cleared.
        self.vm_sweep(host="healthy", vm=[{"result": "busy"}])
        self.assertEqual(([], [1]), (self.queue()["residents"], self.queue()["external_skipped"]))
        self.assertEqual(("partial", [1], []), (self.receipt()["state"], self.receipt()["skipped"],
                                                self.receipt()["waiting"]))
        self.vm_sweep(vm=[{"result": "started", "command_id": 78}])
        self.vm_sweep(vm=[{"result": "healthy"}])
        self.assertIsNone(self.queue())
        self.assertEqual("success", self.receipt()["state"])

    def test_a_vm_whose_sweep_restart_fails_is_held_and_blocks_rebuilds(self):
        self.vm_fixture(start=[{"result": "busy"}])
        self.w.rebuild_residents()
        self.vm_sweep(vm=[{"result": "started", "command_id": 79}])
        self.vm_sweep(vm=[{"result": "failed"}])
        self.assertEqual(([], [1]), (self.queue()["external_skipped"], self.queue()["held"]))
        with patch.object(gate, "ROOT", self.root):
            self.assertIsNotNone(gate.held_queue())
        # Held is never retried.
        self.assertEqual([], self.vm_sweep())

    def test_a_vm_restart_that_never_settles_is_held(self):
        self.vm_fixture(start=[{"result": "busy"}])
        self.w.rebuild_residents()
        self.vm_sweep(vm=[{"result": "started", "command_id": 80}])
        queue = self.queue()
        queue["vm_rolling"]["1"]["started_at"] -= 3601
        gate.atomic(self.root / "pending-rolls.json", queue)
        self.vm_sweep(vm=[{"result": "pending"}])
        self.assertEqual([1], self.queue()["held"])

    def test_owed_vms_on_an_unproven_image_go_one_at_a_time_then_together(self):
        # Every resident was busy, so nothing has run the image yet.
        self.pinned_fixture(["c" * 40])
        gate.atomic(self.root / "pending-rolls.json", {
            "run": "a" * 32, "chaos_version": "chaos 47.11.0.1", "residents": [], "held": [],
            "stock_image": "stock:deploy-x", "external_skipped": [1, 2, 3],
            "vm_approved_images": {str(i): self.RUNNING for i in (1, 2, 3)},
            "canary_proven": False, "births_image_moved": False, "births_allowed": True})
        self.assertEqual(["inspect", "start"], self.vm_sweep(vm=[{"result": "started", "command_id": 81}]))
        self.assertEqual(["status"], self.vm_sweep(vm=[{"result": "pending"}]))
        self.assertEqual([], self.tagged)
        # Proven: births move to the image, and the others start at once.
        self.assertEqual(["status", "inspect", "start", "inspect", "start"], self.vm_sweep(vm=[
            {"result": "healthy"}, {"result": "started", "command_id": 82},
            {"result": "started", "command_id": 83}]))
        self.assertEqual([["stock:deploy-x", "stock:latest"]], self.tagged)
        self.assertTrue(self.queue()["births_image_moved"])
        self.assertEqual([2, 3], self.queue()["external_skipped"])

    def test_a_vm_already_on_the_image_proves_it_and_moves_births(self):
        self.owe([1], canary_proven=False, births_image_moved=False)
        self.vm_sweep(vm=[{"result": "current"}])
        self.assertEqual([["stock:deploy-x", "stock:latest"]], self.tagged)
        self.assertIsNone(self.queue())

    def test_a_proven_vm_leaves_births_where_a_run_said_so(self):
        for settled in [dict(births_allowed=False, births_image_moved=False), dict(births_image_moved=True),
                        dict(births_image_moved=False, births_alias_failed=True)]:
            self.owe([1], canary_proven=False, **settled)
            self.vm_sweep(vm=[{"result": "current"}])
            self.assertEqual([], self.tagged, settled)

    def test_a_vm_start_with_an_unknown_outcome_is_held_not_retried(self):
        for answer in [{"result": "error"}, {}, RuntimeError("Subprocess failed; private diagnostics retained")]:
            self.owe([1, 2], births_image_moved=False)
            self.assertEqual(["inspect", "start"], self.vm_sweep(vm=[answer]))
            queue = self.queue()
            self.assertEqual(([1], [2], False), (queue["held"], queue["external_skipped"], queue["births_allowed"]))
            self.assertEqual([], self.vm_sweep())

    def owe(self, ids, **extra):
        self.pinned_fixture(["c" * 40])
        gate.atomic(self.root / "pending-rolls.json", dict({
            "run": "a" * 32, "chaos_version": "chaos 47.11.0.1", "residents": [], "held": [],
            "stock_image": "stock:deploy-x", "external_skipped": list(ids),
            "vm_approved_images": {str(i): self.RUNNING for i in ids},
            "canary_proven": True, "births_image_moved": True, "births_allowed": True}, **extra))

    def test_initial_vm_canary_failure_is_held_and_no_other_owed_vm_starts(self):
        # Mira's reproduction (#1036): host resident busy, so VM 1 is the
        # canary; its restart fails. VM 2 was never touched.
        self.pinned_fixture(["c" * 40] * 3, missing=(1, 2), on_vm=(1, 2), vm={
            1: dict(image=self.RUNNING, start=[{"result": "started", "command_id": 77}],
                    status=[{"result": "failed"}]),
            2: dict(image=self.RUNNING, start=[], status=[])})
        rails = self.w.rails.side_effect
        self.w.rails.side_effect = lambda code, env=None: (
            {"result": "busy"} if env and env.get("DEPLOY_RESIDENT_ID") == "0"
            and "DEPLOY_VM_MODE" not in env else rails(code, env))
        with self.assertRaisesRegex(RuntimeError, "turns stay held"):
            self.w.rebuild_residents()
        queue = self.queue()
        self.assertEqual(([1], [2], {"1": 77}, False),
                         (queue["held"], queue["external_skipped"], queue["vm_failed_commands"],
                          queue["births_allowed"]))
        with patch.object(gate, "ROOT", self.root):
            self.assertIsNotNone(gate.held_queue())
        # Until an operator acknowledges it: no start, no status, no alias.
        self.assertEqual([], self.vm_sweep(host="healthy"))
        self.assertFalse(self.queue()["births_image_moved"])
        self.assertEqual([2], self.queue()["external_skipped"])

    def test_a_failure_before_any_vm_start_holds_every_unsettled_vm(self):
        # The VM phase stops before touching anyone (here: no image ID).
        self.pinned_fixture(["c" * 40] * 3, missing=(1, 2), on_vm=(1, 2), vm={
            1: dict(image=self.RUNNING, start=[], status=[]), 2: dict(image=self.RUNNING, start=[], status=[])})
        run = self.w.run.side_effect
        self.w.run.side_effect = lambda args, **kw: (
            "not-an-id" if args[:3] == ["docker", "image", "inspect"] else run(args, **kw))
        with self.assertRaisesRegex(RuntimeError, "no image ID"):
            self.w.rebuild_residents()
        self.assertEqual(([1, 2], []), (self.queue()["held"], self.queue()["external_skipped"]))
        self.assertEqual([], self.vm_sweep())

    def test_a_held_vm_stops_the_other_owed_vms_even_on_a_proven_image(self):
        self.owe([2], held=[1], vm_failed_commands={"1": 77})
        self.assertEqual([], self.vm_sweep())
        self.assertEqual(([1], [2]), (self.queue()["held"], self.queue()["external_skipped"]))

    def test_sweep_still_refuses_a_downgrade_on_an_approved_image(self):
        self.owe([1])
        self.assertEqual(["inspect"], self.vm_sweep(running_version="chaos 48.0.0.1"))
        self.assertEqual(([1], []), (self.queue()["held"], self.queue()["external_skipped"]))
        with patch.object(gate, "ROOT", self.root):
            self.assertIsNotNone(gate.held_queue())

    def test_pinned_rebuild_never_starts_a_vm_that_missed_preflight(self):
        # Mira's reproduction (#1036 round 2): VM 1 is unreachable for the
        # pinned Rebuild, then comes back on older Chaos. The Rebuild's own
        # pinned check would refuse it, so the sweep must not start it.
        self.pinned_fixture(["c" * 40, "c" * 40], missing=(1,), on_vm=(1,),
                            vm={1: dict(image=None)})
        self.w.rebuild_residents()
        self.assertEqual(([1], {}), (self.queue()["external_skipped"],
                                     self.queue()["vm_approved_images"]))
        for _ in range(2):
            self.assertEqual(["inspect"], self.vm_sweep(running_version="chaos 47.10.0.1"))
        # Still visibly owed, not held, nothing in flight.
        self.assertEqual(([1], [], {}), (self.queue()["external_skipped"], self.queue()["held"],
                                         self.queue().get("vm_rolling", {})))
        self.assertEqual(("partial", [1]), (self.receipt()["state"], self.receipt()["skipped"]))

    def test_sweep_leaves_a_vm_whose_image_changed_since_preflight_owed(self):
        self.owe([1], vm_approved_images={"1": "sha256:" + "3" * 64})
        self.assertEqual(["inspect"], self.vm_sweep())
        self.assertEqual(([], [1]), (self.queue()["held"], self.queue()["external_skipped"]))

    def test_an_image_change_between_inspect_and_start_leaves_the_vm_owed(self):
        # The start's locked check answers changed: nothing queued, not held.
        self.owe([1])
        self.assertEqual(["inspect", "start"], self.vm_sweep(vm=[{"result": "changed"}]))
        self.assertEqual(([], [1], {}), (self.queue()["held"], self.queue()["external_skipped"],
                                         self.queue().get("vm_rolling", {})))

    def test_sweep_leaves_a_vm_it_cannot_read_owed_and_untouched(self):
        self.owe([1])
        self.assertEqual(["inspect"], self.vm_sweep(confirmed=None))
        self.assertEqual(["inspect"], self.vm_sweep(running_version=RuntimeError("image not on host")))
        self.assertEqual(["inspect"], self.vm_sweep(running_version="chaos garbled"))
        self.assertEqual(([], [1]), (self.queue()["held"], self.queue()["external_skipped"]))
        # Readable and not newer: it starts.
        self.assertEqual(["inspect", "start"], self.vm_sweep(vm=[{"result": "busy"}]))

    def test_sweep_settles_retired_vm_without_proving_image_or_moving_births(self):
        # #1292: clearing a retired entry removes the rollout debt, but never
        # proves an unproven image or moves the births alias.
        self.owe([1, 2], canary_proven=False, births_image_moved=False, births_allowed=True)
        modes = self.vm_sweep(
            confirmed={1: None, 2: None},
            placement_state={1: "retired", 2: "ready"})
        self.assertEqual(["inspect", "inspect"], modes)
        queue = self.queue()
        self.assertEqual([2], queue["external_skipped"])
        self.assertEqual([], queue["held"])
        self.assertFalse(queue["canary_proven"])
        self.assertFalse(queue["births_image_moved"])

        for case in ({"placement_state": "retired"}, {"placement_state": "failed"},
                     {"placement_state": "staged"}, {"active": False, "placement_state": "ready"}):
            self.owe([1], canary_proven=False, births_image_moved=False, births_allowed=True)
            self.assertEqual(["inspect"], self.vm_sweep(confirmed=None, **case))
            self.assertIsNone(self.queue())
            last = json.loads((self.root / "last-sweep.json").read_text())
            self.assertEqual([], last["external_skipped"])
            self.assertFalse(last["canary_proven"])
            self.assertFalse(last["births_image_moved"])

    def test_failing_vm_blocks_births_and_records_no_phantom_tag(self):
        commands = self.pinned_fixture(
            ["c" * 40, "c" * 40, "c" * 40], missing=(2,), on_vm=(2,),
            vm={2: dict(image=self.RUNNING, start=[{"result": "started", "command_id": 9}],
                        status=[{"result": "failed"}])})
        rails = self.w.rails.side_effect
        self.w.rails.side_effect = lambda code, env=None: (
            {"result": "busy"} if env and env.get("DEPLOY_RESIDENT_ID") == "1"
            and "DEPLOY_VM_MODE" not in env else rails(code, env))
        with self.assertRaises(RuntimeError):
            self.w.rebuild_residents()
        queue = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertFalse(queue["births_image_moved"])
        self.assertFalse(queue["births_allowed"])
        self.assertFalse(any(c[:2] == ["docker", "tag"] for c in commands))

    def test_failed_vm_restart_stops_the_run_without_moving_the_alias(self):
        commands = self.vm_fixture(start=[{"result": "started", "command_id": 77}],
                                   status=[{"result": "failed"}])
        with self.assertRaisesRegex(RuntimeError, "turns stay held"):
            self.w.rebuild_residents()
        self.assertFalse(any(c[:2] == ["docker", "tag"] for c in commands))

    def test_vm_restart_that_never_settles_stops_the_run(self):
        self.w.settings["vm_restart_wait_seconds"] = 0
        commands = self.vm_fixture(start=[{"result": "started", "command_id": 77}],
                                   status=[{"result": "pending"}])
        with self.assertRaisesRegex(RuntimeError, "did not settle"):
            self.w.rebuild_residents()
        self.assertFalse(any(c[:2] == ["docker", "tag"] for c in commands))

    def test_rebuild_reads_the_revision_a_vm_actually_runs(self):
        # Its tag here says c..., but the image its runner confirmed is d...
        commands = self.vm_fixture(start=[], ref="d" * 40)
        with self.assertRaisesRegex(RuntimeError, "different Chaos revisions"):
            self.w.rebuild_residents()
        self.assertFalse(any(c[:2] == ["docker", "build"] for c in commands))

    def test_custom_runtime_is_never_sent_to_a_vm(self):
        commands = self.vm_fixture(start=[])
        self.w.settings["custom_residents"] = {"1": "development"}
        with self.assertRaisesRegex(RuntimeError, "Custom runtime on a VM"):
            self.w.rebuild_residents()
        self.assertEqual([], self.vm_calls)
        self.assertFalse(any(c[:2] == ["docker", "build"] for c in commands))

    def test_install_ships_every_script_the_worker_reads(self):
        import re
        scripts = set(re.findall(r'''CODE / ["']([^"']+)''', (OPS / "worker.py").read_text()))
        self.assertIn("backup-in-flight.rb", scripts)
        for script in scripts:
            self.assertTrue((OPS / script).exists(), script)
            self.assertIn(script, (OPS / "install").read_text())

    def test_rails_query_marks_residents_on_their_own_vm(self):
        source = (OPS / "worker.py").read_text()
        self.assertIn("'on_vm'=>a.placement&.backend=='hetzner_cloud'", source)
        self.assertIn("'vm_placement_state'=>a.placement&.state", source)

    def test_active_resident_without_container_stops_before_building(self):
        commands = self.pinned_fixture(["c" * 40, "c" * 40], missing=(1,))
        with self.assertRaisesRegex(RuntimeError, "Active resident has no container"):
            self.w.rebuild_residents()
        self.assertFalse(any(c[:2] == ["docker", "build"] for c in commands))

    def test_container_probe_distinguishes_absent_from_docker_failure(self):
        def fake(stderr, code):
            return patch.object(worker.subprocess, "run", return_value=subprocess.CompletedProcess(
                [], code, stdout="", stderr=stderr))
        with fake("", 0):
            self.assertTrue(self.w.container_exists("r0"))
        with fake("Error response from daemon: No such container: r0", 1):
            self.assertFalse(self.w.container_exists("r0"))
        with fake("Cannot connect to the Docker daemon", 1):
            with self.assertRaisesRegex(RuntimeError, "private diagnostics"):
                self.w.container_exists("r0")

    def test_permission_preflight_uses_resident_user_without_network(self):
        with patch.object(self.w, "run") as run:
            self.w.check_runtime_permissions("fixture:image")
        args = run.call_args.args[0]
        self.assertEqual("agent", args[args.index("--user") + 1])
        self.assertEqual("none", args[args.index("--network") + 1])
        self.assertIn("p.read_bytes()", args[-1])


class SweepTest(unittest.TestCase):
    """Busy residents left by a Rebuild roll in the first idle minute."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        config = self.root / "config"
        config.mkdir()
        (config / "settings.json").write_text("{}")
        (self.root / "roll-resident.rb").write_text("")
        for p in (patch.object(worker, "ROOT", self.root), patch.object(worker, "CONFIG", config),
                  patch.object(worker, "CODE", self.root)):
            p.start()
            self.addCleanup(p.stop)

    def pending(self, ids):
        gate.atomic(self.root / "pending-rolls.json", {
            "run": "a" * 32, "chaos_version": "chaos 47.11.0.1", "failed": [],
            "residents": [{"id": i, "image": "stock:deploy-x"} for i in ids]})

    def sweep(self, results):
        s = worker.Sweeper()
        calls = []

        def rails(code, env=None):
            calls.append(int(env["DEPLOY_RESIDENT_ID"]))
            outcome = results[int(env["DEPLOY_RESIDENT_ID"])]
            if isinstance(outcome, Exception):
                raise outcome
            return {"result": outcome}
        with patch.object(s, "rails", side_effect=rails):
            return s.sweep(), calls

    def test_idle_rolls_busy_waits_failure_is_held_not_dropped(self):
        self.pending([1, 2, 3])
        message, calls = self.sweep({1: "healthy", 2: "busy", 3: RuntimeError("transport")})
        # 1 is the canary; 2 and 3 roll together after it.
        self.assertEqual(1, calls[0])
        self.assertEqual([1, 2, 3], sorted(calls))
        self.assertEqual("1 waiting, 1 held", message)
        state = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([2], [r["id"] for r in state["residents"]])
        self.assertEqual([3], state["held"])
        # Held is never retried automatically.
        self.assertEqual([2], self.sweep({2: "busy"})[1])

    def test_a_healthy_roll_whose_dispatch_failed_is_settled_and_logged(self):
        # roll-resident.rb answers healthy with dispatch_error when only the
        # wake for waiting turns failed: settled, not held, and said in the log.
        self.pending([1])
        s = worker.Sweeper()
        with patch.object(s, "rails", return_value={"result": "healthy", "dispatch_error": "not enqueued"}):
            self.assertEqual("0 waiting, 0 held", s.sweep())
        log = (self.root / "sweep.log").read_text()
        self.assertIn("resident 1: healthy\n", log)
        self.assertIn("resident 1: dispatch failed (not enqueued)", log)

    def owed(self, pinned=True, ids=(1,)):
        gate.atomic(self.root / "pending-rolls.json", {
            "run": "a" * 32, "chaos_version": "chaos 47.11.0.1", "failed": [], "held": [],
            "canary_proven": True,
            "residents": [{"id": i, "image": "stock:deploy-x",
                           "preflight": {"container_name": f"r{i}", "pinned": pinned}} for i in ids]})

    def sweep_probing(self, results, versions):
        """`versions` maps a container to what `chaos --version` answers in
        it, or to an exception (worker.ContainerPaused while still paused)."""
        s = worker.Sweeper()
        calls = []

        def rails(code, env=None):
            calls.append(int(env["DEPLOY_RESIDENT_ID"]))
            return {"result": results[int(env["DEPLOY_RESIDENT_ID"])]}

        def run(args, **kwargs):
            answer = versions[args[2]]
            if isinstance(answer, Exception):
                raise answer
            return answer
        with patch.object(s, "rails", side_effect=rails), patch.object(s, "run", side_effect=run):
            return s.sweep(), calls

    def state(self):
        return json.loads((self.root / "pending-rolls.json").read_text())

    def test_an_owed_preflight_on_a_still_paused_resident_waits_and_rolls_nothing(self):
        self.owed()
        message, calls = self.sweep_probing({}, {"r1": worker.ContainerPaused("paused")})
        self.assertEqual([], calls)
        self.assertEqual("1 waiting, 0 held", message)
        self.assertIn("preflight", self.state()["residents"][0])

    def test_an_owed_preflight_that_passes_lets_the_resident_roll(self):
        self.owed()
        message, calls = self.sweep_probing({1: "healthy"}, {"r1": "chaos 47.11.0.1"})
        self.assertEqual([1], calls)
        self.assertEqual("0 waiting, 0 held", message)

    def test_an_owed_pinned_preflight_that_finds_another_binary_holds_without_recreating(self):
        self.owed(pinned=True)
        message, calls = self.sweep_probing({}, {"r1": "chaos 47.10.0.9"})
        self.assertEqual([], calls)
        self.assertEqual([1], self.state()["held"])

    def test_an_owed_preflight_that_finds_a_newer_binary_holds_without_recreating(self):
        self.owed(pinned=False)
        message, calls = self.sweep_probing({}, {"r1": "chaos 47.12.0.0"})
        self.assertEqual([], calls)
        self.assertEqual([1], self.state()["held"])

    def test_an_owed_preflight_on_an_older_binary_rolls_when_not_pinned(self):
        self.owed(pinned=False)
        message, calls = self.sweep_probing({1: "healthy"}, {"r1": "chaos 47.10.0.9"})
        self.assertEqual([1], calls)

    def test_held_queue_without_a_proven_canary_rolls_nobody(self):
        self.pending([2, 3])
        state = json.loads((self.root / "pending-rolls.json").read_text())
        state.update(held=[1], canary_proven=False)
        gate.atomic(self.root / "pending-rolls.json", state)
        message, calls = self.sweep({2: "healthy", 3: "healthy"})
        self.assertEqual([], calls)
        self.assertEqual("2 waiting, 1 held", message)

    def test_sweep_proves_a_canary_before_rolling_the_rest(self):
        self.pending([2, 3, 4])
        message, calls = self.sweep({2: "broken", 3: "healthy", 4: "healthy"})
        self.assertEqual([2], calls)
        state = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([3, 4], [r["id"] for r in state["residents"]])
        self.assertEqual([2], state["held"])

    def test_last_resident_rolled_clears_the_list_and_completes_the_receipt(self):
        run = self.root / "runs" / ("a" * 32)
        run.mkdir(parents=True)
        gate.atomic(run / "status.json", {"id": "a" * 32, "state": "partial", "skipped": [2]})
        self.pending([2])
        self.assertEqual("0 waiting, 0 held", self.sweep({2: "healthy"})[0])
        self.assertFalse((self.root / "pending-rolls.json").exists())
        self.assertTrue((self.root / "last-sweep.json").exists())
        receipt = json.loads((run / "status.json").read_text())
        self.assertEqual(("success", []), (receipt["state"], receipt["skipped"]))

    def test_first_stock_resident_the_sweep_proves_moves_births(self):
        self.pending([2, 3])
        state = json.loads((self.root / "pending-rolls.json").read_text())
        for r in state["residents"]:
            r["stock"] = True
        state.update(births_image_moved=False, births_allowed=True)
        gate.atomic(self.root / "pending-rolls.json", state)
        s = worker.Sweeper()
        s.settings["stock_aliases"] = ["stock:latest"]
        commands = []
        with patch.object(s, "rails", return_value={"result": "healthy"}), \
             patch.object(s, "run", side_effect=lambda args, **kw: commands.append(args)):
            s.sweep()
        self.assertEqual([["docker", "tag", "stock:deploy-x", "stock:latest"]], commands)

    def test_births_stay_put_unless_a_stock_resident_proves_an_untroubled_run(self):
        def tags(stock=True, **queue):
            self.pending([2])
            state = self.state()
            state["residents"][0]["stock"] = stock
            state.update(dict(births_image_moved=False, births_allowed=True, canary_proven=True), **queue)
            gate.atomic(self.root / "pending-rolls.json", state)
            s = worker.Sweeper()
            s.settings["stock_aliases"] = ["stock:latest"]
            with patch.object(s, "rails", return_value={"result": "healthy"}), patch.object(s, "run") as run:
                s.sweep()
            return run.call_count
        self.assertEqual(1, tags())
        for trouble in [dict(stock=False), dict(births_allowed=False), dict(held=[9]),
                        dict(births_image_moved=True), dict(births_alias_failed=True)]:
            self.assertEqual(0, tags(**trouble), trouble)

    def test_a_queue_replaced_during_a_pass_is_not_overwritten(self):
        self.pending([2])
        newer = {"run": "b" * 32, "residents": [{"id": 5, "image": "stock:newer"}], "held": []}
        s = worker.Sweeper()

        def rails(code, env=None):
            gate.atomic(self.root / "pending-rolls.json", newer)
            return {"result": "healthy"}
        with patch.object(s, "rails", side_effect=rails):
            s.sweep()
        self.assertEqual(newer, self.state())

    def test_failed_births_alias_tag_is_held_not_swallowed(self):
        run = self.root / "runs" / ("a" * 32)
        run.mkdir(parents=True)
        gate.atomic(run / "status.json", {"id": "a" * 32, "state": "partial", "skipped": [2]})
        self.pending([2])
        state = json.loads((self.root / "pending-rolls.json").read_text())
        state["residents"][0]["stock"] = True
        state.update(births_image_moved=False, births_allowed=True)
        gate.atomic(self.root / "pending-rolls.json", state)
        s = worker.Sweeper()
        s.settings["stock_aliases"] = ["stock:latest"]

        def run_cmd(args, **kw):
            raise subprocess.CalledProcessError(1, args)
        with patch.object(s, "rails", return_value={"result": "healthy"}), \
             patch.object(s, "run", side_effect=run_cmd):
            s.sweep()
        queue = json.loads((self.root / "pending-rolls.json").read_text())
        self.assertEqual([], queue["residents"])
        self.assertTrue(queue["births_alias_failed"])
        self.assertFalse(queue["births_image_moved"])
        receipt = json.loads((run / "status.json").read_text())
        self.assertEqual("partial", receipt["state"])
        self.assertTrue(receipt["births_alias_failed"])
        self.assertIn("births alias tag failed", receipt["step"])
        # The next tick neither rerolls the healthy resident nor retries the tag.
        s = worker.Sweeper()
        s.settings["stock_aliases"] = ["stock:latest"]
        with patch.object(s, "rails") as rails, patch.object(s, "run") as tag:
            s.sweep()
        rails.assert_not_called()
        tag.assert_not_called()
        self.assertTrue((self.root / "pending-rolls.json").exists())

    def test_nothing_pending_does_nothing(self):
        self.assertEqual(("nothing pending", []), self.sweep({}))

    def test_acknowledgement_during_a_pass_is_not_undone(self):
        # The sweep reads a held queue, the owner's run is acknowledged while
        # the pass is still rolling, and the pass must not write it back.
        run = self.root / "runs" / ("a" * 32)
        run.mkdir(parents=True)
        gate.atomic(run / "status.json", {"id": "a" * 32, "operation": "runtime",
                                          "state": "partial", "skipped": [2], "held": [9]})
        self.pending([2])
        state = json.loads((self.root / "pending-rolls.json").read_text())
        state["held"] = [9]
        # Held after the canary proved the image, so the tick still rolls.
        state["canary_proven"] = True
        gate.atomic(self.root / "pending-rolls.json", state)
        s = worker.Sweeper()

        def rails(code, env=None):
            with patch.object(gate, "ROOT", self.root), patch.object(gate, "active", return_value=False):
                self.assertTrue(gate.acknowledge("a" * 32)["acknowledged"])
            return {"result": "busy"}
        with patch.object(s, "rails", side_effect=rails):
            self.assertEqual("acknowledged during pass", s.sweep())
        self.assertFalse((self.root / "pending-rolls.json").exists())
        self.assertTrue((run / "acknowledged-pending-rolls.json").exists())
        receipt = json.loads((run / "status.json").read_text())
        self.assertTrue(receipt["acknowledged"])
        self.assertEqual("partial", receipt["state"])
        # And nothing is left for the next tick to roll.
        self.assertEqual(("nothing pending", []), self.sweep({}))

    def test_a_running_deploy_holds_the_tick(self):
        self.pending([1])
        with (self.root / "deployment.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertEqual(("deploy running", []), self.sweep({1: "healthy"}))
        self.assertTrue((self.root / "pending-rolls.json").exists())


if __name__ == "__main__":
    unittest.main()
