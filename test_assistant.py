import unittest
from unittest.mock import patch
from assistant import MODELS, ask, eligible, select_model


class RouterTests(unittest.TestCase):
    def setUp(self):
        self.model = dict(id=MODELS[0], supported_parameters=["tools"],
                          architecture={"input_modalities": ["image", "text"]},
                          pricing={"prompt": "0", "completion": 0})

    def test_free_only(self):
        self.assertTrue(eligible(self.model))
        for pricing in ({}, {"prompt": 0}, dict(self.model["pricing"], image="0.01")):
            self.assertFalse(eligible(dict(self.model, pricing=pricing)))
        self.assertFalse(eligible(dict(self.model, id="other:free")))

    def test_preferred_model_stays_within_allowlist(self):
        self.assertEqual(select_model(MODELS[1], set(MODELS)), MODELS[1])
        self.assertEqual(select_model("some/paid:model", set(MODELS)), MODELS[0])
        self.assertIsNone(select_model(MODELS[0], {"other:free"}))

    @patch("assistant.Path.read_text", return_value='{"openrouter":{"key":"test"}}')
    @patch("assistant.httpx.get")
    @patch("assistant.OpenAICompatBrain")
    def test_text_only(self, brain, get, read):
        get.return_value.json.return_value = {"data": [self.model]}
        client = brain.return_value.__enter__.return_value
        client.step.return_value.content = "hello"
        self.assertEqual(ask("hi"), "hello")
        client.step.assert_called_once_with([{"role": "user", "content": "hi"}], [])
        get.return_value.json.return_value = {"data": []}
        with self.assertRaises(SystemExit):
            ask("blocked")
        brain.assert_called_once()
