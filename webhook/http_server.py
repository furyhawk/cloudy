"""Minimal webhook receiver used by the Swarm services stack."""

from __future__ import annotations

import logging

from flask import Flask, jsonify, request

logger = logging.getLogger(__name__)


def create_app() -> Flask:
    app = Flask(__name__)

    @app.get("/healthz")
    def healthz():
        return jsonify({"status": "ok"}), 200

    @app.post("/")
    def print_messages():
        payload = request.get_data(cache=False)
        logger.info("got post request (%d bytes): %r", len(payload), payload[:1000])
        return jsonify({"result": "ok", "message": "success"}), 200

    return app


api = create_app()


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO)
    api.run(host="0.0.0.0")
