"""FastAPI application factory.

Routers are auto-discovered: every module in `app.api` that exposes `router` (an APIRouter) is included, and an
optional `setup_app(app, settings)` hook can add middleware. Add new endpoints by adding a new module — never by
editing this file.
"""

from __future__ import annotations

import importlib
import logging
import mimetypes
import pkgutil
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles

from app import api as api_pkg
from app.config import Settings, get_settings
from app.services import Services, build_services

_RESERVED_PREFIXES = ("api/", "auth/", ".auth/", "docs", "openapi.json", "redoc", "healthz")

mimetypes.add_type("application/manifest+json", ".webmanifest")


def _iter_api_modules():
    for info in sorted(pkgutil.iter_modules(api_pkg.__path__), key=lambda i: i.name):
        if not info.name.startswith("_"):
            yield importlib.import_module(f"{api_pkg.__name__}.{info.name}")


def _mount_frontend(app: FastAPI, settings: Settings) -> None:
    static = Path(settings.static_dir)
    index = static / "index.html"
    if not index.exists():
        return
    if (static / "assets").is_dir():
        app.mount("/assets", StaticFiles(directory=static / "assets"), name="assets")

    @app.get("/{full_path:path}", include_in_schema=False)
    def spa(full_path: str):  # sync: FastAPI runs it in the threadpool, so blocking path checks are fine
        if full_path.startswith(_RESERVED_PREFIXES):
            raise HTTPException(status_code=404)
        candidate = (static / full_path).resolve()
        if full_path and candidate.is_file() and static.resolve() in candidate.parents:
            return FileResponse(candidate)
        return FileResponse(index, headers={"Cache-Control": "no-cache"})


def create_app(settings: Settings | None = None, services: Services | None = None) -> FastAPI:
    settings = settings or get_settings()
    logging.basicConfig(level=settings.log_level)

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        try:
            yield
        finally:
            await app.state.services.aclose()

    app = FastAPI(
        title="APP_NAME API",
        version="0.1.0",
        lifespan=lifespan,
        docs_url="/api/docs",
        openapi_url="/api/openapi.json",
    )
    app.state.settings = settings
    app.state.services = services or build_services(settings)

    for module in _iter_api_modules():
        router = getattr(module, "router", None)
        if router is not None:
            app.include_router(router)
        setup = getattr(module, "setup_app", None)
        if setup is not None:
            setup(app, settings)

    _mount_frontend(app, settings)
    return app


def _lazy_app() -> FastAPI:
    return create_app()


app = None if get_settings().is_test else _lazy_app()
