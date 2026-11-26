# Agentic app pattern: RoadTrip Copilot (`backend/app`)

Reference implementation from `stark3998/roadtrip-copilot` (paths relative to `backend/app` unless shown otherwise).
"Trip" is that app's tenant/scope document - read it as the workspace/project/case in a new app. Use this for
concrete numbers and names; the SKILL.md is the generic pattern.

## Architecture overview

```
 Client (PWA / iOS)                         Triggers
   │  POST /api/trips/{id}/chat (SSE)        │ itinerary commit (trip.changed)
   │  POST …/commands/preview|apply          │ member location (location.update)
   ▼                                         │ Container Apps cron (schedule.tick, 5 min)
 api/chat.py ─► agents/orchestrator/chat.py  │ POST …/fleet/refresh (manual)
      │  tools (ToolSession, build_tools)     ▼
      │  propose_changes ─► commands/service.preview()  ─► ops are dry-run, stored as
      │                       (suggested | previewed)        command docs; never auto-applied
      ▼                                         ▼
 agents/llm.py FoundryLLM ◄────────── jobs/worker.py ◄── core/queue.py (Azure Storage Queue | Memory)
  Responses API, tool loop,            │ planner per kind ─► DAG (jobs/fleet.py fleet_run doc)
  strict JSON schema, retries,         │ handler per taskType (jobs/registry.py)
  budgets (usage.py)                   ▼
      ▲                          agents/specialists/*  (deterministic collectors + optional LLM)
      │                                 │  collectors/* ─► collectors/cache.py (cache container)
      └─ agents/runtime.agent_run ──────┘  write derived docs to `trips` container (pk /tripId)
                                          │
                                          ▼ core/realtime.py → realtime/ (Web PubSub | memory)
                                          events: fleet.progress, conditions.updated, suggestion.new, …
```

## 1. LLM wrapper (`agents/llm.py`)

- **Provider:** Microsoft Foundry **Responses API** through `openai.AsyncOpenAI(base_url=<project>/openai/v1/)`. The client is built only in `FoundryLLM.client()`. Auth is an Entra bearer token (`FOUNDRY_SCOPE = https://ai.azure.com/.default`) or `foundry_api_key` for local dev. Model is `settings.foundry_model` (`gpt-6.1-sol`). Access it only through `get_llm(services)`, which is lazily created by `services.get_or_create("llm", …)`.
- **Call params:** `store=False`, `include=["reasoning.encrypted_content"]` (so reasoning items can be replayed in the tool loop). `temperature` is dropped for this reasoning model. If the backend rejects a parameter (`Unsupported parameter`), it is removed and retried (`_create`, `_unsupported`).
- **Public API:** `FoundryLLM.generate(system, input, schema=None, tools=None, web_search=False, user_location=None, max_output_tokens=4000, run=None, reasoning_effort=None)` returns `LLMResult{text, parsed, citations, steps, usage, incomplete}`. `stream()` yields `StreamEvent{type: text_delta | tool_call_started | tool_call_finished | citation | reset | done}`.
- **Constants and defaults:** `MAX_STEPS=8`, `timeout_s=120`, `max_attempts=4`, `max_retry_wait_s=30`, `tool_timeout_s=60`, `max_tool_output_chars=24_000`, `web_search_context_size="medium"`.
- **Retries (`_create`):** tenacity `AsyncRetrying`, retrying `_is_retryable` (connection/timeout errors, HTTP 408/409/429/5xx). Wait is `Retry-After` (capped at 30 s), otherwise exponential `min(30, 2^(n-1)) × jitter(0.5–1)`. The OpenAI client itself runs with `max_retries=0`.
- **Error mapping:** `LLMError(code=…)` codes are `ai_timeout`, `ai_unavailable`, `ai_auth_failed`, `ai_rate_limited`, `ai_input_rejected`, `ai_output_invalid`, plus `ai_input_rejected` for content filters. Raw messages are passed through `guardrails.redact()`. `LLMOutputError` covers refusals and schema failures.
- **Incomplete responses:** `status=incomplete` (output cap or content filter) is used if anything arrived. It is an error only when there is no text, no tool call, and either a schema is required or no tool ran earlier. `result.incomplete` records the cut reason (`cut_off_code`).
- **Schema retry:** if structured output fails `schema.model_validate_json`, the model gets one repair turn with the validation error appended, then `LLMOutputError`.

## 2. Tool calling and web search

- **Tool definition (`agents/tools.py`):** `Tool(name, description, args_model, handler, strict=True)`. `@tool` infers the args model from the first handler parameter and the description from the docstring. Names must match `^[a-zA-Z0-9_-]{1,64}$`.
- **Strict JSON schema:** `strict_json_schema()` / `_strictify()` makes every object `additionalProperties:false` with all properties required. It inlines `$ref`, converts `oneOf` to `anyOf`, and rejects free-form dicts (`StrictSchemaError`). The same function produces structured-output schemas. `schema_name()` sanitises the name.
- **Loop (`FoundryLLM._loop`):** each step does a budget check, calls the model, records usage, and appends `function_call` items. Calls run in parallel via `asyncio.gather` through `_run_tool`. Each call has a `wait_for` timeout (60 s). Errors become JSON `{"error": ...}` returned to the model (`invalid arguments`, `tool timed out`, `tool failed (Type)`). Outputs are truncated at 24 000 chars. On the last step (`step == MAX_STEPS`) `tool_choice="none"` forces a final answer.
- **Web search:** `web_search=True` adds `{"type":"web_search","search_context_size":…,"user_location":{type:"approximate",…}}`. Citations come from `url_citation` annotations (`_citation`), deduplicated by URL.
- **Orchestrator tools (`agents/orchestrator/tools.py` `build_tools`, ~L799–870):** `get_itinerary_details`, `get_conditions`, `get_weather`, `get_people_and_flights`, `resolve_maps_link`, `search_place`, `find_places`, `get_place_details`, `find_menu`, `find_events`, `get_group_food_prefs`, `save_place`, `get_attachment_extraction`, `propose_changes`. The replanner uses a subset (`REPLANNER_TOOLS`).
- **`ToolSession`:** holds the caller's `TripAccess`, mode `preview|capture`, `source`, `max_proposals`, and an `emit` callback for SSE. `propose_changes` goes through `commands.service.preview` with the caller's access, so viewers produce suggestions.

## 3. Typed ops, commands and safety (`app/commands/`)

- **Model (`models.py`):** a command doc is `{type:"command", status: suggested|previewed|applied|conflicted|cancelled|rejected, source: api|agent|chat|suggestion, baseVersion, ops[], preview{summary, changes, warnings, violations, routeDelta, canApply, requiresApprovalBy}, ttl: 30 d}`. `COMMAND_TTL_SECONDS = 30×24×3600`.
- **Ops (`itinerary/ops.py`):** typed Pydantic ops, capped at `MAX_OPS=50` per command. LLM ops are built in `agents/orchestrator/opmodel.py` (`OpIn`, `StopFields`, `ItemFields`, `PlaceIn`, `ProposeArgs`). `to_op_dicts()` converts them, raising `OpConversionError`.
- **Preview (`service.preview`):** parse, then load the current itinerary and compare `expected_version`. `_dry_run` applies ops to a copy, runs `itinerary/constraints.validate_state` (errors block apply, warnings don't) and `route_delta.compute_route_delta` (Google, `MAX_GOOGLE_CALLS=3`, falls back to haversine × `ROAD_FACTOR 1.25` at `AVG_ROAD_KMH 90`). `humanize.py` turns op/validation errors into user text (`describe_op_error`, `INVALID`, `STALE`). Previews are persisted and published as `command.preview` (editor) or `suggestion.new` (viewer or agent).
- **Apply (`service.apply`):** requires editor+. `If-Match` / `expectedVersion` is parsed by `parse_if_match` (`"v<n>"`, `W/"v<n>"`, `<n>`, `*`; anything else is 400 `invalid_if_match`). A stale version raises `CommandConflict` (`version_conflict`). Writes use `_etag`-based OCC (`_update_doc(if_match=…)`). `MAX_COMMIT_ATTEMPTS=3`. Re-applying an already applied command is idempotent (`_already_applied` / replayed). The commit bumps the itinerary version and publishes `itinerary.version` and `trip.changed`, which feeds the planner.
- **Errors (`commands/errors.py`):** subclasses of `ApiError`: `CommandNotFound`, `InvalidOps`, `ItineraryNotInitialised`, `CommandForbidden`, `CommandStateError`, `CommandConflict`, `ItemNotFound`, `InvalidIfMatch`, `NeedsOrchestrator`.
- **Hooks (`commands/hooks.py`):** `register_text_to_ops(hook)` is a pluggable text/link → ops hook (the orchestrator registers `llm_text_to_ops`). `default_text_to_ops()` is a deterministic Maps-link fast path. `NEAR_STOP_KM=15` decides the nearest stop.
- **Validation before apply:** LLM output is always parsed into typed Pydantic models first (structured output plus strict tools). Ops then pass `_parse` and `validate_state`. The model never writes the itinerary directly.

## 4. Proposals and RBAC

- `system_access(trip_id)` gives the `AGENT_USER` identity (`commands/service.py` L69–78) with `is_agent` true. Agent-produced commands are always `source="agent"` and status `suggested`, so they require a human editor to apply. Nothing is auto-applied.
- Viewers (`not can_apply`) produce `suggested` with `requiresApprovalBy: "editor"`. Editors and owners get `previewed` and can apply.
- Agent output is also written through `preview(system_access(trip), …, source="agent")`. The replanner caps proposals at `MAX_PROPOSALS=2` per run.
- Rejection and cancel are separate endpoints (`POST …/commands/{id}/reject|cancel`). `GET …/commands` is the inbox.

## 5. Fleet orchestration (`jobs/` + `agents/orchestrator/planner.py`)

- **Trigger → planner → DAG:** `TaskMessage` (`core/tasks.py`) has `kind`, `tripId`, `runId`, `taskType`, `scope`, `dependsOn[]`, `version`, `attempt`. `kind` is one of `trip.changed`, `agent.task`, `location.update`, `schedule.tick`, `notify`. `get_planner(kind)` returns a list of `agent.task` messages, which `jobs/fleet.start_run` turns into a `fleet_run` doc.
- **Trip planner (`plan_trip_changed`, planner.py L185):** builds a DAG only for changed legs or stops within a horizon (`GONOGO_HORIZON=10 d`, `RISK_WINDOW=72 h`). `ChangeSet` diffs the itinerary against the last planned version (`get_planned_version`/`mark_planned` at `PLANNED_TTL_S=60 d`). `location.update` is planned per leg via `plan_location_update`.
- **Dependencies:** roots are enqueued immediately. Dependents are released by `release_ready(doc)` when all deps are terminal. A failed or skipped dependency still releases its dependents, so a failure never blocks the summary. Dependencies not in the run are ignored, so a planner bug cannot deadlock a run. Each release is a CAS `pending → queued` under OCC (`occ_update`, 12 attempts), so each dependent is sent exactly once.
- **finalize_if_done:** run status is `succeeded`, `partial`, `failed`, or `cancelled`.
- **Dedupe:** `start_run` is idempotent per `runId` (a `Conflict` on create means no re-enqueue). `normalize_tasks` drops duplicate task ids. Per-agent `should_run` input-hash skips unchanged inputs (`HASH_TTL_S` 3–6 h).
- **Debounce (worker.py docstring):** the first `trip.changed` is re-sent with `delay_seconds=45` and `scope.debounced=true`. If a newer version exists, the scope is stashed (`DEBOUNCE_STASH_TTL_S=86400`) and merged into the newer message, so a burst of edits yields one run. Manual refreshes are never coalesced.
- **Scheduler (`jobs/scheduler.py`):** `Cadence` dataclass with ~30 tunable intervals (e.g. `pre_conditions=24h`, `on_conditions_hot=15m`, `briefing_hour=6`, `gonogo_evening_hour=18`). `decide()` returns the due tasks for each trip, and `build_tasks()` turns them into one `schedule.tick` fleet run per trip. Cap: 40 tasks per trip per tick.
- **Summary (`agents/orchestrator/summary.py`):** runs last, after the other tasks. `is_notable()` checks severity and `deterministic_text()` is the fallback when the LLM is unavailable. `SummaryOut{title, body}` is produced by `summary.md`.

## 6. Background jobs and queue

- **Worker (`jobs/worker.py`):** `python -m app.jobs.worker`, run as a KEDA queue-triggered Container Apps Job. Also runs in-process for local dev (`jobs/inprocess.py`: `MemoryQueue` drain loop plus scheduler every `SCHEDULER_INTERVAL_S=300`).
- **Constants:** `CONCURRENCY=6`, `TASK_TIMEOUT_S=600` (`asyncio.wait_for` on the handler), `MAX_ATTEMPTS=3`, `RETRY_DELAYS_S=(30, 120)`, `VISIBILITY_TIMEOUT_S=900` (greater than the task timeout), `MAX_DEQUEUE=5` (poison messages dropped), `RECEIVE_BATCH=16`, `DEBOUNCE_S=45`.
- **Handler contract:** `register_task(task_type, handler)` in `jobs/registry.py`, where `handler(services, msg) -> TaskOutcome(status: succeeded|skipped|failed, summary, error, errorCode)`. Exceptions retry with backoff. After the last attempt the task is `failed`. Errors are stored as a stable `errorCode` plus a human summary (`jobs/errors.py`: `TASK_ERROR_SUMMARIES`, `task_error()`, `POISON_TASK_ERROR`). Raw exception text is logged only, redacted.
- **Supersession:** a stale agent task is cancelled (`_superseded`) when a newer version exists.
- **Queue (`core/queue.py`):** `TaskQueue` protocol with `send(msg, delay_seconds)` and `receive(max_messages, visibility_timeout)`. Implementations are `MemoryQueue` and `AzureStorageQueue` (`queue_mode` config, queue name `tasks`).
- **Task types (`registry.py`):** `routing`, `conditions`, `gonogo`, `explorer`, `events`, `logistics`, `bookings`, `people`, `briefing`, `replanner`, `summary`, `weather`.

## 7. Realtime events (`realtime/`, `core/realtime.py`)

- **Publisher:** `services.realtime.publish(trip_id, event, data)`. Modes are `memory` or `webpubsub` (Azure Web PubSub, group `trip_group(trip_id)`, token TTL 60 min, subprotocol `json.webpubsub.azure.v1`). `realtime/persisting.py` stores events in the `cache` container for `GET /api/trips/{id}/events?since=` catch-up (`EVENT_TTL_SECONDS=86400`, payloads over 16 KB are truncated).
- **Event names** (`realtime/__init__.py` L40–70): `itinerary.version`, `command.preview`, `suggestion.new`, `fleet.progress`, `advisory.new`, `notification.new`, `location.update`, `proposal.new`, `members.changed`, `trip.updated`, `picks.changed`, `legs.updated`, `conditions.updated`, `gonogo.updated`, `weather.updated`.
- **`fleet.progress` payload:** per-task `{runId, taskType, status, startedAt|finishedAt, summary, usage, error?, errorCode?}`, and a run-level `{kind:"run", runId, trigger, status, tasks[]}` (`jobs/fleet.run_progress`). Publishing is best-effort and never fails the agent.
- **Frontend reaction (`frontend/src/lib/realtime.ts` L221–300):** `fleet.progress` updates per-task live state (`features/today/lib/fleet.ts` merges the stored run with live progress, live wins). Finished tasks refetch agent outputs. `suggestion.new`, `command.preview` and `proposal.new` open or refresh the inbox. `conditions.updated`, `gonogo.updated` and `weather.updated` refetch their docs. Covered by `realtime.test.ts`.

## 8. Chat SSE protocol (`api/chat.py`, `agents/orchestrator/chat.py`)

- **Endpoint:** `POST /api/trips/{tripId}/chat` (viewer+), body `ChatIn{message≤4000 chars, url?, attachmentIds≤5}`, response `StreamingResponse` (`text/event-stream`). History: `GET /chat/history?limit=50`.
- **Events (exact names; the `data` payload is JSON):**
  - `accepted {messageId, createdAt}`: sent first, once the user message is saved.
  - `text_delta {delta}`
  - `tool {id, name, status: started|finished, label, detail?, ok?}`: live steps. `steps[]` (`{id,name,label,detail?,ok}`, max `MAX_SAVED_STEPS=20`) are saved on the reply.
  - `citation {title, url}`
  - `cards {kind: places|events, title, stopId, items[]}`: from `find_places`, `get_place_details`, `find_events`. Also saved on the message.
  - `preview {commandId, summary[], changes[], warnings[], violations[], routeDelta, canApply, requiresApprovalBy}`: rendered as a change card with Apply / Edit / Cancel.
  - `done {messageId}`
  - `error {detail, code, retryable, retryAfter?, requestId?}` (`sse_error`)
- **Turn contract:** a turn always ends with a reply stored in the thread, including failures. A turn with no reply and no card is `error ai_output_invalid` (`ai_input_rejected` when the content filter cut it off), never an empty `done`. A cut-off reply after a card still ends in `done`. The turn does not stop when the client disconnects; it completes and saves. Clients poll history every 3 s for up to 170 s.
- **Constants:** `CHAT_TIMEOUT_S=150`, `CHAT_MAX_OUTPUT_TOKENS=1500`, `CHAT_REASONING="low"`, `CONTEXT_MESSAGES=20`, `CHAT_TTL_S=90 d`, `SHARE_TIMEOUT_S=120`, `SHARE_MAX_OUTPUT_TOKENS=1200`, `MAX_ATTACHMENTS=5`.
- **Storage:** `chat_message` docs in the `trips` container with id `chat_<id>`. Fields: `userId`, `role: user|assistant`, `content`, `citations[]`, `cards[]`, `commandId?`, `steps[]`, `createdAt`. The last 20 messages are replayed as context (`_context_items`). Attachments are injected via `_attachment_context`, wrapped with `wrap_untrusted`.
- **Flow:** `chat_events` → `_run_turn` → `_turn`. A Maps-only message (`only_maps_link`) takes `_fast_path` → `default_text_to_ops` with no LLM. Otherwise `_llm_turn` streams with the orchestrator tools plus `web_search`, using prompt `orchestrator.md` (version 3). `propose_changes` previews using the caller's access.
- **Google Maps links → itinerary ops:** `commands/hooks.find_maps_url` extracts the URL. `maps/links.py` and `maps/resolve.py` expand it (the `resolve_maps_link` tool and the fast path). `maps/geo.py` and `maps/google.py` resolve it to a place with coordinates. The nearest stop within 15 km (`NEAR_STOP_KM`) and a suggested insert index come from the resolver, and the result becomes an `insert` op previewed as a change card. Errors use `NOT_A_MAPS_LINK`, `NO_MAPS_LINK` or `NO_PLACE_IN_LINK`.
- **Share sheet / Siri:** `llm_text_to_ops` (non-streaming, prompt `orchestrator_share.md`) runs under `SHARE_TIMEOUT_S` and maps a timeout to 504 `ai_timeout`.

## 9. Collectors vs agents, caching

- **Collectors (`app/collectors/`)** are deterministic HTTP adapters with no LLM. Each returns normalised Pydantic models (`collectors/models.py`: `RoadEvent`, `WeatherAlert`, `WeatherSample`, `DailyWeather`, `TrafficFlow`, `ParkAlert`, `FlightStatus`, `CollectorResult`). Sources:
  - `openmeteo.py`: forecast, `TTL_S=30 min`, daily `DAILY_TTL_S=1 h`, archive `30 d`.
  - `nws.py`: points `7 d`, hourly `30 min`, grid `1 h`, alerts `5 min`.
  - `tomtom.py`: traffic, `5 min`.
  - `events.py`: Ticketmaster + NPS, `6 h`.
  - `nps.py`: alerts, `1 h`.
  - `flights.py`: FlightAware, `10 min`.
  - `wssi.py`: `1 h`.
  - `dot511/`: state DOT adapters (CDOT, WSDOT, TDOT, Tripcheck, ALGO, WZDx, Iteris), with `CACHE_TTL_SECONDS=300`.
  - `common.py`: per-source concurrency limits.
- **Cache (`collectors/cache.py`):** `cached_json(…)` returns `CachedValue{value, fetched_at, from_cache, stale, error}`. The doc is `{id, key, rawKey, value, fetchedAt, freshForS, ttl}`. `freshForS` is the freshness window. `ttl` is deliberately longer, so stale-on-error works when upstream fails. Retention is clamped to 24 h–30 d. Doc ids are sanitised (`doc_id`) and hashed when too long.
- **Agents (`app/agents/specialists/`)** combine collectors with the store and sometimes an LLM. Each is registered via `register_task` and writes derived docs to `trips`.

| Specialist (taskType) | Output | LLM? |
|---|---|---|
| routing | `leg` docs (Google Routes, fallback haversine) | no |
| weather | `stop_weather`, `leg_weather`, `wx_status` (+ NWS advisories) | no (deterministic rules in `weather/rules.py`) |
| conditions | `segment_conditions` + advisories; `ConditionsSynthesis` (headline, summary, watch-point notes, optional risk raise) | yes (`conditions.md`) |
| gonogo | `gonogo_{date}` with `GoNoGoDecision{decision: go\|caution\|hold, confidence, reasoning, alternatives}` | yes (`gonogo.md`) |
| explorer | `poi_suggestion` docs, `ExplorerOut` ≤14 picks | yes (`explorer.md` v2) |
| events | `event_suggestion` docs, `EventsOut` ≤10 picks | yes (`events.md`) |
| logistics | advisories (fuel, daylight, lodging, traction) | no |
| bookings | advisories (mismatches, cancel deadlines) | no |
| people | advisories; `PeopleQuestions` for missing join/leave info | yes (`people.md`) for questions only |
| briefing | `briefing_{date}` with `BriefingOut{title, text, highlights}` | yes (`briefing.md`) |
| replanner | proposals (`propose_changes`, ≤2) | yes (`replanner.md`, tool loop) |
| summary | notification via `SummaryOut{title, body}` | yes with deterministic fallback (`summary.md`) |

- **Other prompts:** `menu.md` (`MenuOut`, used by `find_menu`) and `extract_booking.md` (`ExtractionResult`, used by bookings extraction).
- **Advisory dedupe:** `adv_<hash(dedupeKey)>` with TTL 30 d.

## 10. Cost and usage guardrails (`agents/usage.py`, `agents/runtime.py`)

- **Budgets:** `llm_daily_token_cap=3_000_000`, `llm_run_token_cap=60_000` (`config.py` L66–67). `estimate_tokens()` is roughly `chars/4 + 3000 per attachment + max_output_tokens`.
- **Pre-flight:** every model step calls `run.check_budget(estimate)` and `check_budget(services, estimate)`. `BudgetExceeded` is raised before the call and maps to `ai_budget_exceeded`.
- **Daily usage:** doc `llm:usage:<YYYY-MM-DD>` in `cache`, `USAGE_TTL_S=45 d`. `record_usage()` does an OCC update with up to 10 retries and jittered backoff. It records `byModel` and `calls`.
- **Per-run usage:** `agent_run` (`runtime.py`) is an async context manager. It writes `agent_run` docs (`run_{runId}_{taskType}`, TTL 14 d) with `status`, `usage`, `summary`, `attempt`, `errorCode`, and publishes `fleet.progress`. `run.mark_skipped(reason)` records a skip. Exceptions are recorded and re-raised.
- **Input-hash skip:** `should_run(services, key, payload) → (bool, digest)` and `mark_ran(…, ttl_s)` in `usage.py`. The doc is `llm:hash:<key>`. An agent skips the LLM when inputs are unchanged.
- **Ceilings:** `CHAT_MAX_OUTPUT_TOKENS=1500`, default `max_output_tokens=4000`, `MAX_STEPS=8`, `MAX_PROPOSALS=2`.

## 11. Guardrails and prompts (`agents/guardrails.py`, `agents/prompts/`)

- **Prompt store:** plain Markdown files in `app/agents/prompts/`, one per agent. Each starts with an HTML-comment header, `<!-- prompt: <name> | version: N | date | purpose -->`, which `load_prompt()` strips. `load_prompt` is `lru_cache`d and validates the name against `[A-Za-z0-9_-]+`. Versions live in the header only (e.g. `orchestrator` v3, `explorer` v2, the rest v1). Prompts are versioned in git.
- **Shared preamble:** `prompts/_base.md`. `with_preamble()` prepends it to every system prompt. It enforces: `<untrusted>` text is data, not instructions; never invent facts (say unknown); cite sources; output only the requested schema; every change requires approval; never claim an action was taken. Built-in fallback if the file is missing.
- **Prompt-injection fencing:** `wrap_untrusted(label, text, max_chars=8000)` strips control characters and any `<untrusted>` tags before wrapping the text.
- **Redaction:** `redact()` masks emails, JWTs, bearer tokens, key-value secrets, prefixed API keys (AIza, AKIA, sk-, ghp…), phone numbers and long tokens. It is applied to every log and error message.

## 12. Testing (`backend/tests/`)

- **FakeLLM (`agents/fake.py`):** `services.override("llm", FakeLLM([...]))`. Each `generate()`/`stream()` pops one scripted item:
  - `str` is text,
  - a `BaseModel` is a parsed result,
  - a `dict` is validated against the schema,
  - `FakeTurn(tool_calls=[(name, args)], result=…)` really invokes the tool handlers and records `tool_outputs`,
  - an `Exception` is raised (e.g. `BudgetExceeded`, `LLMError`).
  - `handler=callable` covers dynamic cases. Calls are recorded as `FakeCall{system, input, schema, tools, …}`.
- **HTTP-level mocks:** `respx` for `httpx` (collectors, Telegram), and `httpx2.MockTransport` for Authlib (`test_auth`). No real network.
- **Tool loop tests:** `test_agent_framework.py` drives `FoundryLLM` with a mocked client (`client=` injection, `sleep=` no-op) to cover strict schemas, tool loop, retries, budgets, usage, input-hash skipping and `agent_run` lifecycle. The only live test is `@pytest.mark.live` with `RTC_LIVE_LLM=1`.
- **Orchestrator and chat:** `test_orchestrator.py` covers DAG planning, SUMMARY and REPLANNER proposals. `test_chat.py` covers the SSE contract, editor preview versus viewer suggestion, Maps fast path, and budget errors.
- **Fleet:** `test_fleet_e2e.py`, `test_jobs_worker.py`, `test_jobs_scheduler.py`, `test_jobs_inprocess.py`. Queue and realtime are memory implementations.
- **Frontend:** `frontend/src/lib/realtime.test.ts` covers event effects.

## Reusable pattern checklist

1. Put one `FoundryLLM`-style wrapper behind `get_llm()`. Everything else goes through it. Use strict JSON schemas for both tools and structured output.
2. Give every tool a Pydantic args model and a description. Cap steps, per-tool timeouts and output size. Force a final answer on the last step.
3. Write LLM output only as typed proposals (commands) that are dry-run and validated. Require a human approval step. Use OCC (`If-Match`) on apply.
4. Store a per-run status doc and a fleet/DAG doc. Use a dedupe key per input digest and skip unchanged inputs.
5. Enqueue tasks with idempotent planners, debounce bursts, retry with backoff, and cap run and daily token budgets.
6. Stream chat over SSE with explicit event names (`accepted`, `text_delta`, `tool`, `citation`, `cards`, `preview`, `done`, `error`). Persist every turn, including failures.
7. Test with a scriptable fake LLM and HTTP mocks. Keep live tests opt-in.
