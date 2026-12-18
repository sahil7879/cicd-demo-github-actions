import unittest

from app import get_response, load_config


class InventoryTests(unittest.TestCase):
    def test_configuration_types(self):
        config = load_config()
        self.assertIsInstance(config["message"], str)
        self.assertIsInstance(config["inventory_enabled"], bool)

    def test_readiness_contract(self):
        config = load_config()
        status, payload = get_response("/readyz", config)
        self.assertEqual(status, 200)
        self.assertEqual(payload["status"], "ready")

    def test_unknown_route(self):
        status, _ = get_response("/unknown", load_config())
        self.assertEqual(status, 404)
