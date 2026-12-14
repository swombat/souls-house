"""A plan that gates a model behind paid usage credits is a model refusal, not a
limit (JdWvaj, 14 Dec 2026). Claude Code on Pro answered Miriam's Fable 5.2
runs with "API error: 429 Usage credits are required for this model · model
not changed"; the 429 sent it to subscription_limit and the room was told to
try again later while 62% of the weekly window was left.
"""
import importlib.util
import os
from pathlib import Path
import sys
import unittest

RUNTIME = Path(__file__).resolve().parents[2] / "agent-runtime"
sys.path.insert(0, str(RUNTIME))
os.environ.setdefault("TRIGGER_BEARER_TOKEN", "test-token")
spec = importlib.util.spec_from_file_location("model_refusal_shim", RUNTIME / "trigger_shim.py")
shim = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = shim
spec.loader.exec_module(shim)

CREDITS = "control request failed: API error: 429 Usage credits are required for this model · model not changed"


def failed(**fields):
    return {"status": "error", **fields}


class ModelRefusalClassificationTest(unittest.TestCase):
    def test_usage_credits_refusal_is_model_unavailable_not_a_limit(self):
        for auth_mode in ("oauth_account", "api_key"):
            # As recorded on the interaction: the error event in stdout, and
            # the shim's runtime_failure from it.
            body = failed(
                stdout='{"type":"error","message":"clamp_runtime_failed: %s"}' % CREDITS,
                runtime_failure={"code": "clamp_runtime_failed", "message": CREDITS},
            )
            self.assertEqual(
                shim.classify_provider_error(body, "anthropic", auth_mode=auth_mode, failure_from_event=True),
                "model_unavailable",
            )

    def test_a_plain_429_is_still_a_subscription_limit(self):
        body = failed(stdout='{"type":"error","message":"API error: 429 rate limit reached"}')
        self.assertEqual(
            shim.classify_provider_error(body, "anthropic", auth_mode="oauth_account", failure_from_event=True),
            "subscription_limit",
        )

    def test_fable_scoped_windows_block_only_fable(self):
        self.assertTrue(shim._window_blocks_model("anthropic", "claude-fable-5-2", "Fable weekly"))
        self.assertFalse(shim._window_blocks_model("anthropic", "claude-opus-5-5", "Fable weekly"))
        self.assertFalse(shim._window_blocks_model("anthropic", "claude-fable-5-2", "Opus weekly"))
        self.assertTrue(shim._window_blocks_model("anthropic", "claude-fable-5-2", "Weekly"))


if __name__ == "__main__":
    unittest.main()
