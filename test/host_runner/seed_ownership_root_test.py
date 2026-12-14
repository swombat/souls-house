"""#716 / #1279 at the point of use: a checkout the runner seeds is one git
will work in as the agent user (uid 1000), the way github-import-trust-setup
runs `git remote set-url` before the entrypoint's own chown ever has.

Needs root, as the runner on a resident's server is: ownership can only be
given away by root. CI runs this file under sudo; elsewhere it skips.
"""
import hashlib
import io
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "host-runner"))

import souls_house_runner as runner  # noqa: E402

AGENT = 1000
IS_ROOT = hasattr(os, "geteuid") and os.geteuid() == 0
# CI's sudo run sets this, so a run that lost root fails instead of skipping.
if os.environ.get("SEED_OWNERSHIP_REQUIRE_ROOT") == "1" and not IS_ROOT:
    raise RuntimeError("seed_ownership_root_test must run as root here")


def checkout_archive(scratch):
    """A gzipped tar of a fresh git checkout with one commit, as an identity
    seed carries one."""
    repo = os.path.join(scratch, "repo")
    os.makedirs(repo)
    env = {**os.environ, "GIT_CONFIG_NOSYSTEM": "1", "HOME": scratch}
    for args in (["init", "-q", "-b", "main"], ["config", "user.email", "seed@example.invalid"],
                 ["config", "user.name", "seed"]):
        subprocess.run(["git", *args], cwd=repo, check=True, env=env)
    with open(os.path.join(repo, "soul.md"), "w") as handle:
        handle.write("# soul\n")
    subprocess.run(["git", "add", "soul.md"], cwd=repo, check=True, env=env)
    subprocess.run(["git", "commit", "-q", "-m", "seed"], cwd=repo, check=True, env=env)
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w:gz") as tar:
        for directory, subdirectories, files in os.walk(repo):
            for name in sorted(subdirectories) + sorted(files):
                path = os.path.join(directory, name)
                if os.path.islink(path):
                    continue
                tar.add(path, arcname=os.path.relpath(path, repo), recursive=False)
    return raw.getvalue()


@unittest.skipUnless(IS_ROOT, "needs root, as the runner has")
class SeededCheckoutIsTheAgentsTest(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        # The agent must be able to reach the volume and have a home of its own.
        os.chmod(self.tmp.name, 0o755)
        self.agent_home = os.path.join(self.tmp.name, "agent-home")
        os.makedirs(self.agent_home)
        os.chown(self.agent_home, AGENT, AGENT)
        self.data = checkout_archive(os.path.join(self.tmp.name, "build"))

    def tearDown(self):
        self.tmp.cleanup()

    def seed(self, name, chown=None):
        volume = os.path.join(self.tmp.name, "volumes", name)

        def docker(argv, timeout=120):
            if argv[1:3] == ["volume", "create"]:
                os.makedirs(volume, exist_ok=True)
                os.chmod(os.path.dirname(volume), 0o755)
                return True, argv[-1]
            if argv[1:3] == ["volume", "inspect"]:
                return True, volume
            return False, f"unexpected {argv}"

        def fetch(digest, write):
            write(self.data)
            return True, ""

        state = os.path.join(self.tmp.name, "state-" + name)
        os.makedirs(state)
        host = runner.ResidentHost(state, docker=docker, fetch_seed=fetch, chown=chown)
        payload = {"container_name": "agent-1", "sha256": hashlib.sha256(self.data).hexdigest(),
                   "bytes": len(self.data)}
        command = {"id": "a" * 32, "kind": "seed_home", "generation": 1, "payload": payload}
        result = runner.execute_command(command, runner.CommandState(state), host)[1]
        self.assertEqual("done", result["outcome"], result)
        return volume

    def git_as_agent(self, volume):
        env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": self.agent_home, "GIT_CONFIG_NOSYSTEM": "1"}
        return subprocess.run(
            ["git", "-c", "core.hooksPath=/dev/null", "remote", "add", "origin", "https://github.com/example/home.git"],
            cwd=volume, env=env, user=AGENT, group=AGENT, extra_groups=[], capture_output=True, text=True, timeout=30)

    def test_git_runs_as_the_agent_in_a_seeded_checkout(self):
        volume = self.seed("owned")
        result = self.git_as_agent(volume)
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertEqual(AGENT, os.lstat(volume).st_uid)
        self.assertEqual(AGENT, os.lstat(os.path.join(volume, ".git", "config")).st_uid)

    def test_without_the_seed_owning_it_git_refuses_the_agent(self):
        # The control: the same seed left as root is what #716 saw.
        volume = self.seed("root-owned", chown=lambda path, uid, gid: None)
        result = self.git_as_agent(volume)
        self.assertNotEqual(0, result.returncode)
        self.assertIn("dubious ownership", result.stderr)


if __name__ == "__main__":
    unittest.main()
