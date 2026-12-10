import importlib

import pytest
from fastapi.testclient import TestClient


def make_client(monkeypatch, **env):
    for key, value in env.items():
        monkeypatch.setenv(key, value)
    import launchpad.main as main

    importlib.reload(main)  # re-read env vars
    return TestClient(main.app, raise_server_exceptions=False)


def test_health(monkeypatch):
    client = make_client(monkeypatch)
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_version_reports_build(monkeypatch):
    client = make_client(monkeypatch, APP_VERSION="abc123", APP_ENV="dev")
    assert client.get("/version").json() == {"version": "abc123", "env": "dev"}


def test_hello_default_and_custom(monkeypatch):
    client = make_client(monkeypatch)
    assert "Ycotek" in client.get("/hello").json()["message"]
    assert "Bikash" in client.get("/hello", params={"name": "Bikash"}).json()["message"]


def test_chaos_hidden_when_disabled(monkeypatch):
    client = make_client(monkeypatch, CHAOS_ENABLED="false")
    assert client.get("/chaos").status_code == 404


def test_chaos_fails_when_enabled(monkeypatch):
    client = make_client(monkeypatch, CHAOS_ENABLED="true")
    assert client.get("/chaos").status_code == 500


@pytest.mark.parametrize("path", ["/health", "/version"])
def test_lambda_handler_with_api_gateway_event(monkeypatch, path):
    """The same app must work behind API Gateway (HTTP API, payload v2)."""
    make_client(monkeypatch)
    import launchpad.main as main

    event = {
        "version": "2.0",
        "routeKey": "$default",
        "rawPath": path,
        "rawQueryString": "",
        "headers": {"host": "example.com"},
        "requestContext": {
            "http": {"method": "GET", "path": path, "sourceIp": "1.2.3.4", "protocol": "HTTP/1.1"},
            "stage": "$default",
        },
        "isBase64Encoded": False,
    }
    result = main.handler(event, None)
    assert result["statusCode"] == 200
