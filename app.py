from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import json

SETTINGS_PATH = Path(__file__).with_name("release.json")


def load_config(path=SETTINGS_PATH):
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data.get("message"), str):
        raise ValueError("message must be a string")
    if type(data.get("inventory_enabled")) is not bool:
        raise ValueError("inventory_enabled must be a boolean")
    return data


def get_response(path, config):
    if path == "/readyz":
        return 200, {"status": "ready", "release": config["message"]}
    if path == "/items":
        if not config["inventory_enabled"]:
            return 503, {"error": "inventory feature unavailable"}
        return 200, {"items": [{"sku": "adapter", "quantity": 12}]}
    return 404, {"error": "not_found"}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        status, payload = get_response(self.path, self.server.release_config)
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    with HTTPServer(("0.0.0.0", 8080), Handler) as server:
        server.release_config = load_config()
        server.serve_forever()
