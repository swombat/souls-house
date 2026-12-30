"""The shim classifies out-of-credit / billing refusals from BYO provider keys (#736).

Anthropic ("Your credit balance is too low"), OpenAI ("insufficient_quota" /
"exceeded your current quota, please check your plan and billing"), and
OpenRouter (HTTP 402 / "Insufficient credits") must classify as
provider_credit_exhausted ahead of subscription_limit (429), read only from
runtime_failure and stderr, never from stdout.
"""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

RUNTIME = Path(__file__).resolve().parents[2] / "agent-runtime"
sys.path.insert(0, str(RUNTIME))
os.environ.setdefault("TRIGGER_BEARER_TOKEN", "test-token")
spec = importlib.util.spec_from_file_location("provider_credit_shim", RUNTIME / "trigger_shim.py")
shim = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = shim
spec.loader.exec_module(shim)

ANTHROPIC_CREDIT = (
    "invalid_request_error: Your credit balance is too low to access the Anthropic API. "
    "Please go to Plans & Billing to upgrade or purchase credits."
)
OPENAI_QUOTA = (
    "API Error: 429 {\"error\":{\"type\":\"insufficient_quota\",\"message\":"
    "\"You exceeded your current quota, please check your plan and billing details.\"}}"
)
OPENROUTER_402 = 'API Error: 402 {"error":{"message":"Insufficient credits. Add more at openrouter.ai"}}'


def failed(**fields):
    return {"status": "error", **fields}


class ProviderCreditClassificationTest(unittest.TestCase):
    def test_anthropic_credit_balance_too_low(self):
        failure = shim.runtime_failure(['{"type":"error","message":"%s"}' % ANTHROPIC_CREDIT], "")
        self.assertEqual(
            shim.classify_provider_error(failed(runtime_failure=failure), "anthropic"),
            "provider_credit_exhausted",
        )
        self.assertEqual(
            shim.classify_provider_error(failed(stderr=ANTHROPIC_CREDIT), "anthropic"),
            "provider_credit_exhausted",
        )

    def test_openai_insufficient_quota_beats_subscription_limit(self):
        failure = shim.runtime_failure([], OPENAI_QUOTA)
        self.assertEqual(
            shim.classify_provider_error(failed(runtime_failure=failure), "openai"),
            "provider_credit_exhausted",
        )
        # runtime_failure splits a leading "insufficient_quota:" into code.
        split_failure = shim.runtime_failure(
            ['{"type":"error","message":"insufficient_quota: billing limit reached"}'], ""
        )
        self.assertEqual(split_failure["code"], "insufficient_quota")
        self.assertEqual(
            shim.classify_provider_error(failed(runtime_failure=split_failure), "openai"),
            "provider_credit_exhausted",
        )
        # A plain 429 rate limit stays subscription_limit.
        self.assertEqual(
            shim.classify_provider_error(failed(stderr="API Error: 429 Rate limit reached for gpt-5"), "openai"),
            "subscription_limit",
        )

    def test_each_billing_refusal_is_enough_alone(self):
        for text in (
            OPENROUTER_402,
            # One phrase each, so losing any one pattern shows.
            "HTTP 402",
            "API Error: 402",
            "402 Payment Required",
            "Insufficient credits to complete request",
            "You exceeded your current quota, please check your plan and billing details.",
        ):
            self.assertEqual(
                shim.classify_provider_error(failed(stderr=text), "openrouter"),
                "provider_credit_exhausted",
                text,
            )
        # A bare 402 without HTTP/API Error context is not a billing refusal.
        for text in ("exit status 402 from script", "line 402 syntax error", "port 402 refused"):
            self.assertFalse(shim.classify_provider_credit(failed(stderr=text)), text)

    def test_stdout_never_classifies_provider_credit(self):
        for text in (ANTHROPIC_CREDIT, OPENAI_QUOTA, OPENROUTER_402):
            self.assertNotEqual(
                shim.classify_provider_error(failed(stdout=text), "anthropic"),
                "provider_credit_exhausted",
                text,
            )
            self.assertFalse(shim.classify_provider_credit(failed(stdout=text)), text)

    def test_successful_run_is_never_classified(self):
        self.assertIsNone(shim.classify_provider_error({"status": "ok", "stderr": ANTHROPIC_CREDIT}, "anthropic"))

    def test_oauth_and_non_byo_runs_do_not_emit_provider_credit_exhausted(self):
        failure = shim.runtime_failure([], OPENAI_QUOTA)
        self.assertEqual(
            shim.classify_provider_error(
                failed(stderr=OPENAI_QUOTA, runtime_failure=failure), "openai", auth_mode="oauth_account"
            ),
            "subscription_limit",
        )
        self.assertNotEqual(
            shim.classify_provider_error(failed(stderr=OPENROUTER_402), "house", auth_mode="api_key"),
            "provider_credit_exhausted",
        )
        self.assertNotEqual(
            shim.classify_provider_error(failed(stderr=ANTHROPIC_CREDIT), "kimi", auth_mode="api_key"),
            "provider_credit_exhausted",
        )

    def _instrumented(self, events, stderr="", *, provider="openai", auth_mode="api_key"):
        stdout = "\n".join(json.dumps(event) for event in events)
        result = subprocess.CompletedProcess(["synthetic-chaos"], 1, stdout, stderr)
        with patch.object(shim, "jsonify", side_effect=lambda body: body):
            response, _status = shim.instrumented_response(
                session_id="synthetic-session",
                result=result,
                events=shim.parse_events(stdout),
                invocation_text="synthetic prompt",
                usage={},
                runtime={"provider": provider, "model": "gpt-5"},
                session={"outcome": "legacy_fresh"},
                prompt={"mode": "full"},
                resumed=False,
                fresh_fallback=False,
                roll=None,
                auth_mode=auth_mode,
            )
        return response

    def test_generic_turn_failed_event_preserves_redacted_stderr_billing_evidence(self):
        stderr = f"Authorization: Bearer sk-proj-SECRET1234567890 {OPENAI_QUOTA}\n"
        generic = [{"type": "turn.failed", "error": {"message": "turn failed"}}]

        api_key_resp = self._instrumented(generic, stderr, provider="openai", auth_mode="api_key")
        self.assertEqual(api_key_resp.get("error_kind"), "provider_credit_exhausted")
        failure = api_key_resp["runtime_failure"]
        self.assertTrue(failure["message"].startswith("turn failed; "), failure["message"])
        self.assertIn("insufficient_quota", failure["message"])
        self.assertNotIn("sk-proj-SECRET1234567890", failure["message"])
        self.assertIn("[redacted]", failure["message"])
        self.assertLessEqual(len(failure["message"]), shim.RUNTIME_FAILURE_LIMIT)

        # Even an oversize generic event message preserves the stderr billing evidence within the cap.
        long_generic = [{"type": "turn.failed", "error": {"message": "turn failed " + ("x " * 400)}}]
        long_resp = self._instrumented(long_generic, stderr, provider="openai", auth_mode="api_key")
        self.assertEqual(long_resp.get("error_kind"), "provider_credit_exhausted")
        self.assertTrue(long_resp["runtime_failure"]["message"].startswith("turn failed x"))
        self.assertIn("insufficient_quota", long_resp["runtime_failure"]["message"])
        self.assertLessEqual(len(long_resp["runtime_failure"]["message"]), shim.RUNTIME_FAILURE_LIMIT)

        # Evidence late in a stderr line longer than the cap is what is kept.
        late = "request log " * 80 + OPENAI_QUOTA
        late_resp = self._instrumented(generic, late, provider="openai", auth_mode="api_key")
        self.assertEqual(late_resp.get("error_kind"), "provider_credit_exhausted")
        self.assertIn("insufficient_quota", late_resp["runtime_failure"]["message"])
        self.assertLessEqual(len(late_resp["runtime_failure"]["message"]), shim.RUNTIME_FAILURE_LIMIT)

        # OAuth subscription runs still classify as subscription_limit.
        oauth_resp = self._instrumented(generic, stderr, provider="openai", auth_mode="oauth_account")
        self.assertEqual(oauth_resp.get("error_kind"), "subscription_limit")

        # Stdout-only billing text with a generic turn.failed event never leaks into runtime_failure.
        stdout_only = [
            {"type": "item.completed", "item": {"type": "agent_message", "text": OPENAI_QUOTA}},
            {"type": "turn.failed", "error": {"message": "turn failed"}},
        ]
        stdout_resp = self._instrumented(stdout_only, "", provider="openai", auth_mode="api_key")
        self.assertNotEqual(stdout_resp.get("error_kind"), "provider_credit_exhausted")
        self.assertNotIn("insufficient_quota", stdout_resp["runtime_failure"]["message"])


if __name__ == "__main__":
    unittest.main()
