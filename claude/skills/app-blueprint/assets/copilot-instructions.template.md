# APP_NAME - engineering conventions

<One line: what the app does and for whom.> FastAPI backend + React PWA in one container image, background AI
agents on Azure Container Apps Jobs, Cosmos DB serverless, Microsoft Foundry (`<model>`), optional native iOS app
(SwiftUI) on the same API.

## Layout
```
backend/            Python 3.12 FastAPI app (package `app`), tests in backend/tests
  app/config.py     Settings (pydantic-settings, env vars / .env). Add new settings here only if truly new.
  app/services.py   Services container: store, queue, realtime, http (+ lazy registry `get_or_create`)
  app/db/           DocumentStore protocol (store.py), MemoryStore (tests/local), CosmosStore (cosmos.py)
  app/core/         tasks.py (TaskMessage contract), queue.py, realtime.py, errors.py, urls.py
  app/models/       Pydantic models; base.py has Doc/ScopedDoc/Role/new_id/utc_now
  app/api/          HTTP routers - every module exposing `router` is AUTO-INCLUDED (do not edit main.py)
  app/<domain>/     Domain logic packages (auth, commands, agents, jobs, notify, ...)
frontend/           React 18 + Vite + TS + Tailwind PWA (built into backend/app/static by the Dockerfile)
infra/              Terraform (azurerm) + GitHub Actions in .github/workflows
ios/                SwiftUI app (optional; built on a Mac)
docs/               DESIGN.md (design system), api-errors.md, agent-contracts.md
```

## Backend rules
- **Storage:** use `services.store.<container>` only - never the Cosmos SDK directly outside `app/db`.
  Partition keys: users=`/id`, <scope>s=`/<scope>Id`, cache=`/key`. `list(pk, where={...})` supports only equality
  and IN. Writes return the doc with `_etag`; use `if_match=` for OCC. Errors: `NotFound | Conflict | PreconditionFailed`.
- **Scoped docs** go in `<scope>s` with a `type` discriminator. Ids via `new_id("<prefix>")`. Timestamps are
  timezone-aware UTC (`utc_now()`), serialized ISO-8601.
- **Services access:** routes `services: Services = Depends(get_services)`; jobs `build_services(settings)`.
  Subsystems register lazily: `services.get_or_create("llm", factory)`; tests swap with `services.override(...)`.
- **Background work:** enqueue `TaskMessage` on `services.queue`. Never run long work in a request.
- **Realtime:** `await services.realtime.publish(scope_id, event, data)`.
- **Outbound HTTP:** `services.http` (httpx.AsyncClient). Mock with `respx` in tests. No real network in tests.
- **URLs/domains:** never hardcode a hostname; redirects are relative; absolute links a client needs use
  `public_url(request, path)`. `settings.base_url` only for out-of-request links.
- **Errors:** `ApiError` subclasses with a human `detail` + stable `code` (+ `retryAfter`); see docs/api-errors.md.
- **Secrets** only from Settings/env. Never log secrets, tokens, or personal data.
- **AuthZ:** every `/api/<scope>s/{id}/...` route uses the RBAC dependency (owner > editor > viewer).
- **LLM output is untrusted:** agents emit typed Pydantic ops/proposals; deterministic code validates & applies
  after a human preview (If-Match on the current version).
- Run tests: `cd backend; .\.venv\Scripts\python.exe -m pytest -q`; lint: `.\.venv\Scripts\python.exe -m ruff check app tests`.
- Tests: focused, behaviour-level, in `backend/tests/test_<area>.py` using fixtures from `tests/conftest.py`.

## Frontend rules
- React 18 + Vite + TypeScript + Tailwind + TanStack Query + react-router + motion; mobile-first, works at 360px.
- API calls go through `frontend/src/api/` (types generated from `/api/openapi.json` via openapi-typescript plus a
  thin fetch wrapper with `credentials: "include"` and `X-Requested-With: fetch`).
- UI follows `docs/DESIGN.md` (light only, white page, hairline bars, soft-shadow object cards, no borders, no
  `dark:` classes). Use the primitives in `frontend/src/components/ui/` and motion presets in
  `frontend/src/lib/motion.ts` instead of ad-hoc styles.
- Every data view has loading (skeleton), empty, error (+Retry) and offline states.

## Domain glossary
- **<Scope>**: the tenant document everything hangs off (members with roles).
- **Command**: typed ops previewed then applied with `If-Match`; **Proposal**: an agent/viewer-suggested command
  awaiting editor/owner Apply.
- **Fleet run**: DAG of specialist agent tasks triggered by `<scope>.changed`, schedule, or manual refresh.
