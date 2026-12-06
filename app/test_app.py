import pytest

from app import app


@pytest.fixture()
def client():
    return app.test_client()


def test_index_reports_config(client, monkeypatch):
    monkeypatch.setenv("APP_ENV", "test")
    monkeypatch.setenv("APP_VERSION", "abc123")
    body = client.get("/").get_json()
    assert body["environment"] == "test"
    assert body["version"] == "abc123"


def test_health_endpoints(client):
    assert client.get("/healthz").status_code == 200
    assert client.get("/readyz").status_code == 200


def test_burn_disabled_by_default(client, monkeypatch):
    monkeypatch.delenv("ENABLE_LOAD_ENDPOINT", raising=False)
    assert client.get("/burn").status_code == 404


def test_burn_enabled(client, monkeypatch):
    monkeypatch.setenv("ENABLE_LOAD_ENDPOINT", "true")
    assert client.get("/burn?ms=5").status_code == 200


def test_security_headers(client):
    headers = client.get("/").headers
    assert headers["X-Content-Type-Options"] == "nosniff"
    assert "frame-ancestors" in headers["Content-Security-Policy"]
