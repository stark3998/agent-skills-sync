---
name: agentic-copilot
description: House pattern for AI features - a chat copilot plus a background fleet of specialist agents on Microsoft Foundry (Responses API, web search, strict-schema tools) where LLM output is untrusted and only ever becomes typed, validated proposals that a human previews and applies (If-Match OCC). Covers the LLM wrapper, tool loop, prompts-as-files with an untrusted-data preamble, deterministic collectors vs LLM agents, fleet DAG runs via queue + Container Apps Jobs (debounce, dedupe, input-hash skip), token budgets, realtime fleet.progress, the chat SSE protocol (accepted/text_delta/tool/citation/cards/preview/done/error), chat UX (live tool steps, rich cards, inline change cards, late replies, Stop/Retry) and FakeLLM testing. USE FOR adding AI chat, agents, background AI jobs, "AI proposes changes", tool calling, web-search grounded answers, agent orchestration, prompt design, AI cost guardrails. DO NOT USE FOR classic RAG-only Q&A over documents (use AI Engineer guidance) or model fine-tuning.
---

# Agentic copilot (house pattern)

Proven in **RoadTrip Copilot**: people tell the chat what changed ("we're leaving a day late", a pasted Google Maps
link, a booking email), the copilot proposes a typed change, a human applies it, and that commit triggers a fleet
of specialist agents that re-check everything downstream and report back live. Concrete names, constants and file
paths: [`references/reference-implementation.md`](references/reference-implementation.md). Reusable Python:
[`assets/backend/agents/`](assets/backend/agents) (`llm.py`, `tools.py`, `guardrails.py`, `usage.py`,
`runtime.py`, `fake.py`, `prompts/_base.md`) - adapt the `app.*` imports to the new project.

## Non-negotiables

1. **LLM output is untrusted.** Agents emit Pydantic-typed outputs (strict JSON schema) or typed **ops**; deterministic
   code validates, dry-runs and applies. The model never writes to the database directly.
2. **Humans approve changes.** Every change is a *command*: `preview` (dry-run + human diff + warnings + violations)
   then `apply` with `If-Match: v<version>` (optimistic concurrency). Agents and viewers can only create
   `suggested` commands; editors/owners apply. Nothing is auto-applied.
3. **Deterministic first, LLM to synthesise.** Collectors (HTTP adapters for weather, roads, places, events...) are
   plain code with caching and stale-on-error; the LLM only reasons over their normalised output (+ web search),
   so answers are cited and cheap.
4. **Never block a request on long work.** Chat streams (SSE); everything else is a queued task run by a worker.
5. **Bounded cost.** Per-run and daily token caps checked *before* each model call; input-hash skip when nothing
   changed; small `max_output_tokens`; capped tool steps.
6. **Every failure says something useful** - the same `{detail, code, retryAfter}` contract in HTTP, SSE and task
   results (see the `fastapi-app-foundation` skill), never `str(exc)`.

## Architecture

```
Client (PWA / iOS) ── POST /api/<scope>/{id}/chat (SSE) ──► chat orchestrator ── tools ──► collectors / store
        ▲                 POST .../commands/preview|apply           │ propose_changes ─► commands.preview (dry-run)
        │                                                           ▼
        │ realtime events (Web PubSub, persisted for gap-fill)   apply (If-Match) ─► commit ─► "scope.changed"
        │                                                                                  │
        └──── fleet.progress / *.updated / suggestion.new ◄── worker (Container Apps Job, KEDA queue trigger)
                                                              planner(kind) ─► DAG of agent.task messages
                                                              specialists: collectors + optional LLM ─► docs
                                                              cron job: schedule.tick every 5 min
```

## Building blocks

| Block | House rule |
|---|---|
| **LLM wrapper** (`llm.py`) | One class (`FoundryLLM`) behind `get_llm(services)` (lazy `services.get_or_create("llm", ...)`; tests override it). Foundry **Responses API** via `openai.AsyncOpenAI(base_url=<project>/openai/v1/)`, Entra token (`https://ai.azure.com/.default`) or key for local. `generate(system, input, schema=, tools=, web_search=, max_output_tokens=)` -> `{text, parsed, citations, steps, usage, incomplete}`; `stream()` yields text deltas, tool start/finish, citations. `store=False`; tenacity retries on 408/409/429/5xx honouring `Retry-After` (cap 30 s); drop unsupported params and retry; one schema-repair turn; errors mapped to `ai_*` codes. Model name from settings only. |
| **Tools** (`tools.py`) | `@tool` from a typed handler: Pydantic args model + docstring description; `strict_json_schema` (all props required, `additionalProperties:false`, refs inlined). Parallel execution, 60 s per-tool timeout, output truncated (24k chars), errors returned to the model as JSON, max 8 steps, last step forces `tool_choice="none"`. |
| **Web search** | `web_search=True` adds the hosted tool with approximate user location; citations from `url_citation` annotations, de-duplicated, shown as source chips. |
| **Prompts** | One Markdown file per agent in `agents/prompts/`, header `<!-- prompt: name \| version: N \| date \| purpose -->`, `load_prompt()` (lru-cached, name-validated) + shared `_base.md` preamble via `with_preamble()`: untrusted tags are data, never invent facts, cite, schema only, you can't change anything yourself. |
| **Untrusted input** | `wrap_untrusted(label, text, max_chars)` around feeds, web pages, emails, attachments, user-pasted text; `redact()` on every log line and error (emails, JWTs, keys, phones). |
| **Commands / typed ops** | Domain ops are Pydantic models (cap ~50 per command). LLM-facing op models are separate and converted (`to_op_dicts`). Preview = parse -> load current version -> dry-run on a copy -> constraint validation (errors block, warnings don't) -> humanised summary/diff (+ cost/route delta) -> persisted command doc (TTL 30 d) -> realtime `command.preview` / `suggestion.new`. Apply = role check -> If-Match -> etag OCC commit (3 attempts) -> idempotent replay -> version bump -> `scope.changed`. Conflicts return a fresh preview. |
| **Fast paths** | Deterministic shortcuts before the LLM (e.g. a message that is only a Google Maps link -> resolve -> nearest anchor -> `insert` op preview, no model call). Pluggable `text_to_ops` hook for share sheets/Siri. |
| **Fleet** | `TaskMessage{kind, scopeId, runId, taskType, scope, dependsOn[], version, attempt}`. Planner per trigger kind (`scope.changed`, `location.update`, `schedule.tick`, manual refresh) builds a DAG only for what changed (diff vs last planned version). `fleet_run` doc tracks tasks; dependents released by CAS when deps are terminal (failures still release - a failure never blocks the summary). Idempotent per `runId`; first `scope.changed` debounced 45 s so edit bursts make one run; stale tasks superseded by newer versions. |
| **Worker** | `python -m app.jobs.worker` as a KEDA queue-triggered Container Apps Job (in-process loop for local dev). `register_task(type, handler) -> TaskOutcome(succeeded\|skipped\|failed, summary, errorCode)`. Concurrency 6, task timeout 600 s, 3 attempts with 30/120 s backoff, visibility 900 s, poison after 5 dequeues. |
| **Scheduler** | A cron Container Apps Job every 5 min; a `Cadence` dataclass of tunable intervals decides which agents are due per scope (faster when conditions are "hot"); cap tasks per tick. |
| **Specialists** | Each = collectors + store + optional LLM synthesis with a typed output (decision with confidence + reasoning + alternatives; ranked picks <= N; briefing {title, text, highlights}). A final **summary** agent turns notable results into one notification, with a deterministic fallback text when the LLM is unavailable. A **replanner** may propose <= 2 commands per run. |
| **Run tracking** | `async with agent_run(services, scope_id, run_id, task_type) as run:` writes an `agent_run` doc (status, usage, summary, errorCode; TTL 14 d) and publishes `fleet.progress`; `run.mark_skipped(reason)`. |
| **Budgets** (`usage.py`) | `estimate_tokens()` (chars/4 + attachments + max output) -> `check_budget` per run (e.g. 60k) and per day (e.g. 3M, doc `llm:usage:<date>`, OCC increments) -> `BudgetExceeded` -> `ai_budget_exceeded` with time until UTC reset. `should_run(key, payload)` / `mark_ran(ttl)` input-hash skip. |
| **Caching** | `cached_json(key, fetch, fresh_for_s, ttl)` -> `{value, fetched_at, from_cache, stale, error}`; ttl > freshness so stale data is served when upstream fails; TTLs per source (alerts 5 min, forecasts 30 min, places/events hours). |
| **Realtime** | `services.realtime.publish(scope_id, event, data)`; events persisted 24 h for `GET .../events?since=`; names like `fleet.progress`, `command.preview`, `suggestion.new`, `<thing>.updated`, `members.changed`. Best-effort: publishing never fails an agent. |

## Chat SSE protocol (contract between backend, web and iOS)

`POST /api/<scope>/{id}/chat` `{message <= 4000 chars, url?, attachmentIds <= 5}` -> `text/event-stream`:

| Event | Data | Client behaviour |
|---|---|---|
| `accepted` | `{messageId, createdAt}` | user bubble confirmed (saved server-side) |
| `text_delta` | `{delta}` | append to the reply bubble (markdown rendered) |
| `tool` | `{id, name, status: started\|finished, label, detail?, ok?}` | live step chips: "Searching the web...", "Checking road conditions..." -> past tense when finished; saved on the reply (<= 20) |
| `citation` | `{title, url}` | source chips under the reply |
| `cards` | `{kind: places\|events\|..., title, scopeRef, items[]}` | horizontal rich cards (photo, rating, price, open now, actions: Save, Directions, Add to plan); persisted with the message |
| `preview` | `{commandId, summary[], changes[], warnings[], violations[], delta, canApply, requiresApprovalBy}` | inline **change card**: Apply (primary) / Edit / Cancel; viewers see "Suggest"; resolved cards collapse to a receipt |
| `done` | `{messageId}` | end of turn |
| `error` | `{detail, code, retryable, retryAfter?, requestId?}` | error bubble with the server sentence + Retry (countdown, hidden if not retryable) |

Turn contract: **every turn ends with a stored reply**, even failures; an empty answer is `error ai_output_invalid`,
never an empty `done`. The server finishes and saves the turn even if the client disconnects (chat timeout ~150 s),
so clients that come back show "reply on its way" and poll history (every 3 s, up to ~170 s) - the **late reply**
pattern. History (`GET .../chat/history?limit=50`) replays the last ~20 messages as context; cards, steps,
citations and `commandId` are stored on messages so threads re-render identically after relaunch.

## Chat + fleet UX (web and native)

- Capsule composer: auto-grow, Enter sends / Shift+Enter newline, circular send button scales in, **Stop** while
  streaming, attach (limits enforced client-side so they never 422), a banner when a pasted link is recognised
  (e.g. "Add this place to the plan?"), and a notice for viewers that changes become suggestions.
- Thinking bubble before the first token; live tool-step chips; markdown reply; source chips; cards; change card.
- **"Agents working..." pill** floating above the tab bar while a fleet run has running tasks (lists what's in
  flight, slides away when done; live region for screen readers).
- **Inbox** sheet for agent/viewer proposals with Apply / Reject; push/Telegram notification for notable summaries.
- Agent outputs surface as calm cards on the home screen (decision chip go/caution/hold + reasoning + sources),
  each with "Updated 5 min ago" and a manual refresh that queues a fleet run.

## Testing (no network, no real model)

- `FakeLLM([...])` via `services.override("llm", fake)`: scripted items are text, a parsed model, a dict validated
  against the schema, `FakeTurn(tool_calls=[(name, args)], result=...)` (really runs the tool handlers), or an
  exception (`BudgetExceeded`, `LLMError`). Assert on recorded `FakeCall`s (system prompt, schema, tools).
- `respx` for every collector/HTTP call; memory queue/realtime/store implementations.
- Test the SSE contract (event order, error mapping, editor preview vs viewer suggestion, fast path, budget errors),
  the planner DAG (only changed parts re-run, dependents released after failures), worker retries/poison, and the
  wrapper itself with a mocked client (strict schemas, tool loop limits, retries, budgets).
- Live model tests are opt-in only (`@pytest.mark.live`, env flag).

## Checklist for a new AI feature

- [ ] Typed output model / op model; deterministic validation + dry-run; preview -> apply with If-Match.
- [ ] Prompt file with version header; base preamble; untrusted inputs wrapped; cites sources.
- [ ] Tools have arg models, descriptions, timeouts; result size capped.
- [ ] Budget estimate + checks; input-hash skip for scheduled agents; `max_output_tokens` set.
- [ ] Long work queued (never in the request); `agent_run` doc + `fleet.progress` events; UI shows progress.
- [ ] Failure path: `ai_*` codes, human sentence, Retry semantics; deterministic fallback where possible.
- [ ] FakeLLM + respx tests for success, tool use, failure, budget exceeded, viewer vs editor.
