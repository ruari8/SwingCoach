import json
import unittest
from types import SimpleNamespace
from unittest.mock import Mock
import bridge


class BridgeTests(unittest.TestCase):
    def test_request_is_bounded_and_uses_subscription(self):
        words = {"why": "Compare the mark.", "voice": "Check your turn."}
        run = Mock(return_value=SimpleNamespace(stdout=json.dumps({"status": "completed", "output": words})))
        self.assertEqual(bridge.generate("handDepthTop", run), words)
        args = run.call_args.args[0]
        self.assertIn("antigravity", args)
        self.assertIn("gemini-4-neon", args)
        self.assertIn("thought_level=low", args)
        self.assertIn("--output-schema", args)
        self.assertNotIn("shell", run.call_args.kwargs)
        self.assertIn('t3_thread_organize once with action "settle"', run.call_args.kwargs["input"])

    def test_unknown_input_never_reaches_t3(self):
        run = Mock()
        with self.assertRaises(KeyError):
            bridge.generate("../anything", run)
        run.assert_not_called()

    def test_rejects_bad_turns(self):
        for output in ({}, {"why": "ok", "voice": "x" * 91}, {"why": " ", "voice": "ok"}):
            run = Mock(return_value=SimpleNamespace(stdout=json.dumps({"status": "completed", "output": output})))
            with self.assertRaises(ValueError):
                bridge.generate("transition", run)

    def test_sources_exist(self):
        for source, fact in bridge.LESSONS.values():
            self.assertTrue((bridge.ROOT / f"docs/coaching-knowledge/sources/{source}.json").exists())
            self.assertTrue(fact)
