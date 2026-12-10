"""Launchpad sample API.

A deliberately small FastAPI app. The point of this repo is not the app, it is
the platform around it: Terraform, CI/CD with OIDC, canary releases, alarms
and automatic rollback. Any API could sit here.

Runs locally with `uvicorn launchpad.main:app --reload` and on AWS Lambda
through Mangum, which translates API Gateway events into ASGI requests.
"""

import os
from pathlib import Path

from fastapi import FastAPI, HTTPException
from mangum import Mangum

APP_ENV = os.getenv("APP_ENV", "local")
_BUILD_FILE = Path(__file__).resolve().parent.parent / "BUILD_VERSION"  # written by scripts/build.sh
APP_VERSION = os.getenv("APP_VERSION") or (_BUILD_FILE.read_text().strip() if _BUILD_FILE.exists() else "dev")
CHAOS_ENABLED = os.getenv("CHAOS_ENABLED", "false").lower() == "true"

app = FastAPI(title="Launchpad API", version=APP_VERSION)


@app.get("/health")
def health() -> dict:
    """Used by the deploy script's smoke test and canary traffic."""
    return {"status": "ok"}


@app.get("/version")
def version() -> dict:
    """Shows which build is serving, so you can watch a canary shift."""
    return {"version": APP_VERSION, "env": APP_ENV}


@app.get("/hello")
def hello(name: str = "Ycotek") -> dict:
    return {"message": f"Hello, {name}! Deployed by Launchpad."}


@app.get("/chaos")
def chaos() -> dict:
    """Fails on purpose so alarms (and On-Call Buddy) have something to catch.

    Only enabled in dev. In prod it returns 404 like any unknown route.
    """
    if not CHAOS_ENABLED:
        raise HTTPException(status_code=404, detail="Not Found")
    raise RuntimeError("Chaos endpoint called: simulated failure for alarm demo")


# Lambda entry point. lifespan="off" because Lambda has no long-lived startup.
handler = Mangum(app, lifespan="off")
