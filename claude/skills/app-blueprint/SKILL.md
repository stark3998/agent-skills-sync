---
name: app-blueprint
description: Start or restructure a full-stack product the way Jatin builds apps (RoadTrip Copilot blueprint) - FastAPI + React PWA in one container on Azure Container Apps, Cosmos DB serverless, Microsoft Foundry agents (chat copilot + background fleet as Container Apps Jobs), Google sign-in with owner/editor/viewer sharing, light Apple/Material design system, installable PWA, optional native SwiftUI app, Terraform + GitHub Actions OIDC deploy on push to main, cost guardrails. Orchestrates the light-ui-design-system, installable-pwa, fastapi-app-foundation and agentic-copilot skills. USE FOR "new app", "scaffold a project", "bootstrap", "start a new product", "use my usual stack/design", copilot-instructions for a new repo. DO NOT USE FOR single-file scripts, libraries, or changes inside an existing app (use the specific skill).
---

# App blueprint (house stack)

The default way to build a new product so it looks, behaves and deploys like RoadTrip Copilot
(`stark3998/roadtrip-copilot`). Monolith first: one repo, one image, three entrypoints (web, worker, scheduler).

## Decisions already made (don't re-litigate unless the product needs it)

| Area | Choice |
|---|---|
| Backend | Python 3.12, FastAPI, Pydantic v2, pydantic-settings, httpx, tenacity, Authlib -> `fastapi-app-foundation` |
| Data | Cosmos DB NoSQL **serverless** (few containers, clear partition keys, TTLs); in-memory twin for local/tests |
| AI | Microsoft Foundry Responses API (reasoning model + web search), typed outputs, human-approved commands, agent fleet -> `agentic-copilot` |
| Background | Azure Storage Queue + Container Apps Jobs (KEDA queue worker + 5-min cron scheduler) from the same image |
| Realtime | Azure Web PubSub (free tier) with persisted events + polling fallback |
| Frontend | React 18, Vite 5, TS strict, Tailwind 3, TanStack Query, Zustand, react-router 6, motion, lucide -> `light-ui-design-system` |
| PWA | vite-plugin-pwa injectManifest, offline-critical reads, web push (VAPID), iOS install banner -> `installable-pwa` |
| Native | Optional SwiftUI iOS 17 app (Observation, XcodeGen, `<App>Kit` Swift package) on the same API + error contract |
| Auth | Google sign-in (web cookie session; native ID-token -> app JWT + refresh), owner > editor > viewer, invite links, admin console |
| Infra | Terraform azurerm (Container Apps env + web app + 2 jobs, ACR, Cosmos, Key Vault, Storage, Web PubSub, Log Analytics, budgets), managed identity everywhere |
| CI/CD | GitHub Actions: CI (ruff, pytest, OpenAPI check, eslint, tsc, vitest, generated-types check, build, terraform fmt/validate, docker build, actionlint); deploy on push to main via OIDC (build once per SHA -> ACR -> terraform apply -> smoke) |
| Cost | Cosmos serverless, scale-to-zero jobs, LLM token caps (per run + per day), Google Maps quota caps + $ budget alerts |
| Maps | Google Maps deep links (Maps URLs API; max 3 waypoints per mobile directions link), Places API (New) server-side with photo proxy |

## Build order for a new app

1. **Repo + conventions**: create `backend/`, `frontend/`, `infra/`, `docs/`, `.github/`. Copy
   [`assets/copilot-instructions.template.md`](assets/copilot-instructions.template.md) to
   `.github/copilot-instructions.md` and fill in the product, scope name (trip/project/workspace...) and glossary.
2. **Backend skeleton** (`fastapi-app-foundation`): config, services, memory store, error contract, auth + RBAC,
   health, OpenAPI dump; tests green locally with zero cloud.
3. **Frontend skeleton** (`light-ui-design-system`): tokens, primitives, AppShell + tabs, API client, login page,
   home with skeleton/empty/error states; copy `DESIGN.md` into `docs/`.
4. **PWA** (`installable-pwa`): manifest, icons, service worker, update toast, offline reads, install banner.
5. **Domain**: scope document + members + invites; commands (typed ops -> preview -> apply with If-Match) for the
   core object; realtime events.
6. **AI** (`agentic-copilot`): LLM wrapper + FakeLLM, chat SSE with tools and cards, then fleet agents for the
   background work; budgets; Agents-working pill + inbox.
7. **Infra + deploy**: adapt [`assets/infra/`](assets/infra) (Terraform + bootstrap scripts:
   state storage, GitHub OIDC, Key Vault secrets from `.env`) and
   [`assets/.github/workflows/`](assets/.github/workflows); push to main deploys.
8. **Native iOS** (optional, Mac only): SwiftUI app on the same API (see `light-ui-design-system/references/ios-swiftui.md`).

## Local development

- Backend: `cd backend; python -m venv .venv; .\.venv\Scripts\pip install -e .[dev]; .\.venv\Scripts\python -m uvicorn app.main:app --reload`
  (memory modes + dev login; no Azure needed).
- Frontend: `cd frontend; npm ci; npm run dev` (Vite proxies `/api`, `/auth`, `/healthz` to :8000).
- Smoke against prod data only through scripts that create throwaway scopes and clean them up.

## Definition of done (every feature)

Backend tests + ruff; OpenAPI and generated TS types updated; frontend typecheck/lint/tests/build; UI checked at
390 x 844 and 1280 x 800 against the design checklist; errors have human sentences + codes; RBAC on new routes;
docs (DESIGN.md / api-errors.md / agent-contracts.md) updated; deployed via main and smoke-tested.
