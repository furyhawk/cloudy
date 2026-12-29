from __future__ import annotations

import pytest

from webhook.http_server import create_app


@pytest.fixture()
def client():
    app = create_app()
    app.config.update(TESTING=True)
    return app.test_client()


def test_healthz(client) -> None:
    response = client.get("/healthz")
    assert response.status_code == 200
    assert response.get_json() == {"status": "ok"}


def test_post_webhook_accepts_payload(client) -> None:
    response = client.post("/", data=b'{"event": "test"}')
    assert response.status_code == 200
    assert response.get_json() == {"result": "ok", "message": "success"}


def test_post_webhook_accepts_empty_body(client) -> None:
    response = client.post("/")
    assert response.status_code == 200
