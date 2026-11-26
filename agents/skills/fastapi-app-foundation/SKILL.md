---
name: fastapi-app-foundation
description: House backend foundation for a small, single-container product (FastAPI + Python 3.12 + Pydantic v2) as built in RoadTrip Copilot - app factory with auto-included routers, a Services container with lazy subsystems, a DocumentStore protocol with an in-memory twin and Cosmos (serverless) implementation, etag optimistic concurrency, Google sign-in (web PKCE + session cookie, native ID-token -> app JWT + rotating refresh tokens), CSRF middleware, owner > editor > viewer RBAC dependencies, request-derived public URLs, the human error contract {detail, code, retryAfter}, queue/realtime abstractions, OpenAPI -> TypeScript contract check, and the one-image Dockerfile that also serves the SPA and runs worker/cron jobs. USE FOR starting a new backend, API structure, auth/RBAC, error handling, storage layer, local-without-cloud mode, multi-tenant scoping. DO NOT USE FOR enterprise Entra-only APIs that already follow another template, or microservice architectures.
---

# FastAPI app foundation (house pattern)

One container image runs the web app (API + built SPA), the queue worker and the cron scheduler. Everything runs
**locally with zero cloud dependencies** (memory store/queue/realtime, dev login) and switches to Azure by env vars.
Reference code (adapt `app.*` imports): [`assets/backend/`](assets/backend), [`assets/Dockerfile`](assets/Dockerfile).
Error contract to copy: [`references/api-errors.md`](references/api-errors.md).

## Layout

```
backend/
  app/config.py        Settings (pydantic-settings; env / .env; Key Vault secrets injected as env in Azure)
  app/main.py          create_app(): auto-includes every app.api.* module exposing `router`; optional setup_app hook
  app/services.py      Services(settings, store, queue, realtime, http) + get_or_create(name, factory) + override()
  app/db/              store.py (DocumentStore protocol + MemoryStore), cosmos.py (CosmosStore), errors.py
  app/core/            errors.py (ApiError family), error_mapping.py, urls.py, tasks.py, queue.py, realtime.py, azure.py
  app/models/          Pydantic models; base.py: Doc/ScopedDoc, Role, new_id("prefix"), utc_now()
  app/api/             thin routers (one module per area) - never edit main.py to add one
  app/<domain>/        domain logic packages (auth, commands, agents, jobs, notify, ...)
  scripts/dump_openapi.py   writes/checks backend/openapi.json (CI fails if stale)
  tests/               pytest; fixtures settings/services/app/client in conftest.py
```

## Rules

- **Config**: only via `Settings`; `storage_mode memory|cosmos`, `queue_mode memory|azure`,
  `realtime_mode memory|webpubsub`; fail fast in Azure if dev-default secrets are configured.
- **Services**: routes take `services: Services = Depends(get_services)`; jobs call `build_services(settings)`.
  Subsystems (llm, maps, notifier, blobs) register lazily with `services.get_or_create("llm", factory)` and tests
  swap them with `services.override(...)`. One shared `httpx.AsyncClient` (`services.http`); mock with `respx`.
- **Storage**: `services.store.<container>` only - never the Cosmos SDK outside `app/db`. Few containers with clear
  partition keys (e.g. `users /id`, `<scope>s /<scope>Id` for every scoped doc discriminated by `type`,
  `cache /key` for snapshots/hashes/usage). `list(pk, where={...}, order_by=, desc=, limit=)` supports only
  equality and IN so memory and Cosmos behave identically. Writes return the doc with `_etag`; pass `if_match=` for
  OCC; errors `NotFound | Conflict | PreconditionFailed`; validate ids from URLs with `is_valid_id` before point
  reads. Cosmos **serverless**, managed identity (`DefaultAzureCredential`), TTL on ephemeral docs.
- **Ids and time**: `new_id("cmd")` style prefixed ids; timezone-aware UTC (`utc_now()`), ISO-8601 on the wire;
  validate IANA zones with a safe loader.
- **Auth (consumer/group apps)**: Google OIDC via Authlib (PKCE) -> Starlette `SessionMiddleware` cookie
  (30 d, `SameSite=Lax`, `https_only` in Azure); native apps exchange a Google ID token for an app HS256 access JWT
  (15 min) + opaque rotating refresh token (stored hashed; reuse revokes the family). `current_user` accepts the
  bearer JWT or the cookie. Expired/invalid -> **401** with `WWW-Authenticate` (clients refresh); too-low role ->
  403. Local: a dev-login endpoint only when not in Azure. (Enterprise apps: Entra ID per the Backend Engineer
  agent instead.)
- **CSRF**: cookie-authenticated POST/PUT/PATCH/DELETE must be same-origin (Origin/Referer) or send
  `X-Requested-With: fetch`; bearer requests exempt; webhooks exempt by path with their own secret.
- **RBAC**: every `/api/<scope>s/{id}/...` route uses `require_role(Role.viewer|editor|owner)` (owner > editor >
  viewer) which returns an access object; non-members get 404 (don't leak existence). Admins (by configured email
  list) get an admin console: all users, their memberships, add/remove/change role.
- **URLs/domains**: never hardcode hosts; redirects are relative; absolute links a client needs come from
  `public_url(request, path)` (honours `X-Forwarded-Host`/proto, so custom domains just work); `settings.base_url`
  only for out-of-request links (push, email, webhooks). Run uvicorn with `--proxy-headers`.
- **Errors**: raise `ApiError` subclasses with a human `detail` + stable snake_case `code` (+ `retryAfter` when
  waiting helps, also as the header). Central handlers map validation (no input echo), library/infra failures
  (`to_api_error`) and unknown errors (500 `internal_error` + `requestId`). Same mapping for SSE and task results.
  Clients branch on `code`, show `detail` verbatim.
- **Background work**: enqueue `TaskMessage` on `services.queue` (Azure Storage Queue in prod; KEDA-triggered
  Container Apps Job runs `python -m app.jobs.worker`; a cron job runs the scheduler). Never long work in a request.
- **Realtime**: `await services.realtime.publish(scope_id, event, data)` (Azure Web PubSub groups; events also
  persisted 24 h for `GET .../events?since=`); `GET /api/realtime/negotiate` returns a client URL or `null` (poll).
- **Secrets**: only from Settings/env (Key Vault references on the Container App); never log secrets, tokens,
  emails or precise location history (`redact()`).
- **Contract sync**: `python scripts/dump_openapi.py` -> `backend/openapi.json` ->
  `npm run gen:api:file` (openapi-typescript) -> `frontend/src/api/schema.d.ts`; CI runs `--check` and diffs the
  generated types. Avoid duplicate Pydantic model names (they cause prefixed schema names).
- **Serving the SPA**: built frontend copied to `app/static`; `/assets` via `StaticFiles`, catch-all returns
  `index.html` with `Cache-Control: no-cache`; `/api`, `/auth`, `/docs`, `/healthz` excluded.
- **Health**: `/healthz` for probes (cheap, no dependency wake-ups); if a readiness probe checks dependencies it must
  answer non-2xx until the app can actually serve.

## Testing

`pytest -q` with fixtures `settings` (memory modes), `services`, `app`, `client` (httpx AsyncClient/TestClient);
helpers to make users/scopes and mint tokens (`tests/authutil.py`); `respx` for every outbound call; no real
network; one behaviour-level test file per area (`tests/test_<area>.py`). Lint: `ruff check app tests`.

## New endpoint checklist

- [ ] New module in `app/api/` exposing `router`; thin route -> domain function.
- [ ] RBAC dependency on every scoped route; viewer can read, editor writes, owner manages members.
- [ ] Request/response Pydantic models (no `_etag`/`_ts` leakage); bounded lists (`limit` clamped).
- [ ] Writes use `If-Match`/etag where concurrent edits are possible; 409/412 return the latest version.
- [ ] Errors are `ApiError`s with human sentences + codes (added to `docs/api-errors.md`).
- [ ] Realtime event published after commits that other clients must see.
- [ ] OpenAPI + TS types regenerated; tests for 200/4xx/role checks.
