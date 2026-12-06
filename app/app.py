"""Tiny demo service used to exercise a Kubernetes CI/CD pipeline."""
import os
import socket
import time

from flask import Flask, abort, jsonify, request

app = Flask(__name__)


@app.after_request
def security_headers(resp):
    # Keeps the OWASP ZAP baseline scan quiet and is good practice anyway.
    resp.headers["X-Content-Type-Options"] = "nosniff"
    resp.headers["X-Frame-Options"] = "DENY"
    resp.headers["Referrer-Policy"] = "no-referrer"
    resp.headers["Content-Security-Policy"] = "default-src 'none'; frame-ancestors 'none'"
    resp.headers["Cache-Control"] = "no-store"
    resp.headers["Permissions-Policy"] = "geolocation=(), microphone=(), camera=()"
    resp.headers["Cross-Origin-Resource-Policy"] = "same-origin"
    resp.headers["Cross-Origin-Opener-Policy"] = "same-origin"
    resp.headers["Cross-Origin-Embedder-Policy"] = "require-corp"
    return resp


@app.get("/")
def index():
    # Values come from the ConfigMap (APP_*) and the image tag (APP_VERSION).
    return jsonify(
        message=os.getenv("APP_MESSAGE", "hello"),
        environment=os.getenv("APP_ENV", "local"),
        version=os.getenv("APP_VERSION", "dev"),
        pod=socket.gethostname(),
    )


@app.get("/healthz")
def healthz():
    """Liveness: the process is up."""
    return "ok", 200


@app.get("/readyz")
def readyz():
    """Readiness: safe to receive traffic."""
    return "ready", 200


@app.get("/burn")
def burn():
    """CPU burner for the HPA demo. Only enabled where the ConfigMap says so."""
    if os.getenv("ENABLE_LOAD_ENDPOINT", "false").lower() != "true":
        abort(404)
    ms = min(max(request.args.get("ms", default=200, type=int), 1), 1000)
    end = time.perf_counter() + ms / 1000
    while time.perf_counter() < end:
        pass
    return jsonify(burned_ms=ms, pod=socket.gethostname())
