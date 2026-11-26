> Reference contract from RoadTrip Copilot. Copy to a new repo as `docs/api-errors.md` and keep only the codes it uses.

# API error contract

Every non-2xx response from `/api/...` is JSON with a user-facing sentence and a stable code:

```json
{ "detail": "The trip assistant is unavailable right now. Please try again in 60 seconds.",
  "code": "ai_unavailable",
  "retryAfter": 60 }
```

| Field | Always | Meaning |
|---|---|---|
| `detail` | yes | One or two complete sentences a traveller can act on. No exception names, library messages, ids, field paths or API recipes ("use PATCH…", "omit ?apply=true"). It is complete: when waiting helps it already says how long ("Try again in 12 seconds.", "…which resets in about 5 hours."), so display it as-is and never add a wait hint of your own. |
| `code` | yes | Stable snake_case reason. Clients branch on `code`, never on `detail` text. |
| `retryAfter` | when waiting helps | Seconds; also sent as the `Retry-After` header. For a countdown on Retry and for disabling Retry until it passes, not for wording (`detail` already states the wait). |
| `errors` | 422 `validation_error` | `[{field, message, type}]`, one per invalid field. The submitted input is never echoed: a validator's own message is shown only when it is a known sentence, otherwise the message is `<Field> isn't valid.` |
| `requestId` | 500 `internal_error` | Also the `X-Request-ID` header; logged with the traceback. |
| endpoint extras | sometimes | e.g. `latestVersion`, `preview` (409 conflicts), `index`/`op`/`field` (invalid ops), `status` (command state), `reason`/`index` (rejected location samples). An `error` extra holds technical text for API clients and agents; never show it. |

Browser navigations (`/auth/login`, `/auth/callback`) never answer JSON: failures redirect to
`/login?error=<code>&next=<path>`.

## Backend

- Raise `app.core.errors.ApiError` (or a subclass such as `Forbidden`, `NotFoundError`, `RateLimited`,
  `AssistantUnavailable`, or a feature subclass next to the feature) with a human `detail` and a `code`.
  `CommandError`s are `ApiError`s.
- `app/api/errors.py` registers the central handlers: `ApiError`, `HTTPException` (adds a `code` derived from the
  status when none is given; a `detail` dict may carry `code` and extras), request validation (readable sentences,
  no input echo, malformed JSON is 400 `invalid_json`), and every library or infrastructure failure known to
  `app/core/error_mapping.py` (`to_api_error`: LLM, AI budget, store, Google Maps, shared links, Azure SDK, httpx).
  Anything else becomes 500 `internal_error` with a `requestId`. Nothing leaves as plain-text `Internal Server Error`.
- Errors reported in-band (chat SSE, extraction results, fleet tasks, notification delivery) use `to_api_error` /
  `app.jobs.errors.task_error` so they say the same thing as the HTTP path, never `str(exc)` or a class name.
- Translate library errors close to their source (e.g. `app.db.cosmos` raises `StoreUnavailable` for throttling or
  outages; `LLMError.code` says why an AI call failed). Log the technical cause server-side, redacted.
- Ids from URLs (`{tripId}`, `{attachmentId}`, `{commandId}`, `{runId}`, `{userId}`, …) and request bodies (chat
  `attachmentIds`) are checked with `app.db.store.is_valid_id` before a point read: Cosmos answers an id with
  `/ \ ? #` or control characters with 400/401, which would otherwise surface as a 500 or a "database is busy" 503.
  A mangled id gets the route's normal not-found code.
- Pydantic validator messages never contain the submitted value. They are shown only when listed in
  `app.core.errors.VALIDATOR_SENTENCES` (message start → sentence, shared with the itinerary-op descriptions in
  `app/commands/humanize.py`); any other validator failure reads `<Field> isn't valid.`
- Time zone names from requests, the AI or outside services are checked with `app.models.base.load_zone` (the
  `Stop` and quiet-hours validators use it): besides unknown names it rejects tzdata folders ("US", "Europe", which
  make `ZoneInfo` raise `IsADirectoryError`) and names too long for the file system (`OSError`), so an invalid time
  zone is the normal 422, never a 500.
- A 429 (and any other wait) states the wait in `detail` with `app.core.errors.wait_phrase`, the same wait as
  `retryAfter`, so the two never disagree (an upstream Retry-After of 10 minutes or a day is said as such). An
  `ApiError` whose default sentence asks people to wait also has a `wait_detail` (`{wait}` filled in from
  `retry_after`), used whenever it is raised with a `retry_after` and no sentence of its own; without a known wait the
  sentence promises no particular time ("Please try again in a moment."), never "in a minute". Extraction warnings
  follow the same rule (`app.bookings.extract.failure_warning`). Daily caps (AI budget, Maps quota) reset at UTC
  midnight, which is late afternoon or evening in the US: their details say how long until the reset
  (`daily_cap_detail`), never "tomorrow".
- New codes go in the tables below.

## Codes

### General

| Code | Status | When |
|---|---|---|
| `internal_error` | 500 | Unexpected bug (has `requestId`) |
| `bad_request` / `invalid_json` | 400 | Malformed request / body isn't JSON |
| `validation_error` | 422 | Request fields invalid (has `errors`) |
| `not_found` | 404 | Unknown route or resource |
| `method_not_allowed` | 405 | Wrong method for a route |
| `conflict` / `concurrent_modification` | 409 | Changed elsewhere at the same time; refresh and retry |
| `rate_limited` | 429 | Too many requests (has `retryAfter`) |
| `service_unavailable` | 503 | A dependency (credential, queue, …) is down |
| `storage_unavailable` | 503 | Database / blob storage throttling or down (has `retryAfter`) |
| `queue_unavailable` | 503 | Background job queue down |
| `upstream_unavailable` | 502 | An outside HTTP service failed |

### Sign-in and access

| Code | Status | When |
|---|---|---|
| `not_authenticated` | 401 | No credentials |
| `invalid_token` / `token_expired` | 401 | Access token invalid / expired (clients refresh once, then sign in) |
| `invalid_refresh_token` | 401 | Refresh token revoked or unknown: sign in again |
| `invalid_google_token` | 401 | Google ID token rejected |
| `google_email_unverified` | 403 | Google account email not verified |
| `account_linked_elsewhere` | 403 | The Google account is linked to another user |
| `google_unavailable` | 503 | Google sign-in or its signing keys unreachable |
| `google_signin_not_configured` | 503 | Google sign-in isn't set up on this server |
| `google_signin_failed` / `access_denied` | 303 (`/login?error=`) | Web OAuth flow failed / was cancelled |
| `csrf_failed` | 403 | Cookie-authenticated write without a valid CSRF token |
| `forbidden` | 403 | Signed in, but the role doesn't allow it |
| `trip_not_found` | 404 | Trip missing, or the caller is not (or no longer) a member |

### Itinerary, commands and chat

| Code | Status | When |
|---|---|---|
| `itinerary_not_initialised` | 404 / 409 | The trip has no itinerary yet (409 on fleet refresh) |
| `already_initialised` | 409 | Seeding a trip that already has an itinerary |
| `version_conflict` | 409 | The plan moved on (has `latestVersion`; `preview` is the change re-run on the latest plan) |
| `rebase_conflict` | 409 | The change no longer applies to the latest plan, also after a stale `expectedVersion`. The command is now `conflicted`: stop offering Apply. A change that is already in the plan (a concurrent Apply of it won, or a retry after a failed write) is never this: Apply answers 200 with `replayed: true`, as for any repeated Apply |
| `invalid_command_state` | 409 | The change was already applied / withdrawn / replaced (has `status`) |
| `command_not_found` | 404 | The change doesn't exist (expired or removed) |
| `version_not_found` | 404 | Unknown itinerary version |
| `item_not_found` | 404 | The stop/item named in the URL is no longer in the plan |
| `invalid_ops` | 422 | The change isn't valid (has `index`, `op`, maybe `field`) |
| `invalid_if_match` | 400 | `If-Match` isn't a plan version |
| `invalid_status` | 422 | Unknown command status filter |
| `empty_request` | 422 | A preview without ops, text or link |
| `needs_chat_orchestrator` | 422 | No AI involved: the text needs Chat to work out |
| `needs_clarification` | 422 | The assistant needs more detail (its complete question is in `detail`; an answer cut off mid-sentence is `ai_output_invalid` / `ai_input_rejected` instead) |
| `empty_message` | SSE | An empty chat message |

### AI assistant (Microsoft Foundry)

| Code | Status | When |
|---|---|---|
| `ai_unavailable` | 503 | AI service down / unknown AI failure (`retryAfter` when waiting helps; `detail` then states that wait) |
| `ai_auth_failed` | 503 | The server can't authenticate to the AI service (ops: `az login`, role, key) |
| `ai_rate_limited` | 503 | AI service throttling (has `retryAfter`, the AI service's own back-off; `detail` states that wait) |
| `ai_timeout` | 504 | AI took too long (text-to-change has a 120 s deadline) |
| `ai_output_invalid` | 502 | AI answer unusable, or cut off by the output limit before any change: in chat before any text, in text-to-change before a complete answer (a change proposed before the cut is kept) |
| `ai_input_rejected` | 422 | AI refused the input (content filter, also when it cuts the answer off the same way) |
| `ai_budget_exceeded` | 429 | Daily AI budget used up (`retryAfter` until UTC midnight; `detail` says how long until the reset) |

### Google Maps and shared links

| Code | Status | When |
|---|---|---|
| `maps_not_configured` | 503 | No Google Maps key on this server |
| `maps_quota_exceeded` | 503 | Daily Maps soft cap reached (`retryAfter` until UTC midnight; `detail` says how long until the reset) |
| `maps_unavailable` | 502 / 503 | Google Maps failed (502), or is throttling / its quota counter is unavailable (503, `retryAfter`) |
| `unsupported_link` | 422 | Not a Google/Apple Maps link, or it redirects outside Google |
| `unresolvable_link` | 422 | The link can't be read (no place, dead short link, invalid URL) |
| `link_expansion_failed` | 502 | The short-link host didn't answer (network, 429, 5xx) |

### Uploads, insights and fleet

| Code | Status | When |
|---|---|---|
| `file_too_large` / `unsupported_file_type` | 413 / 415 | Upload rejected |
| `empty_file` / `empty_text` | 422 | Nothing to read |
| `attachment_file_missing` | 404 | The attachment record exists but its file is gone |
| `attachment_busy` | 409 | The attachment is being updated; retry |
| `no_briefing` | 404 | No daily briefing yet (distinct from `trip_not_found`) |
| `refresh_cooldown` | 429 | Agents were refreshed moments ago (has `retryAfter`) |

### Members, location, realtime, Telegram

| Code | Status | When |
|---|---|---|
| `member_not_found` / `user_not_found` | 404 | No such member / no signed-up user with that email |
| `invite_invalid` | 404 | Invite link expired, used up or malformed (any length: a truncated or over-long token is never a length error) |
| `already_member` / `membership_not_pending` / `last_owner` | 409 | Member changes that don't apply |
| `invite_busy` | 409 | Invite being redeemed concurrently (has `retryAfter`) |
| `location_sharing_disabled` | 409 | Location sharing is off for this trip (clients stop uploading) |
| `sample_rejected` | 422 | A location sample was rejected (has `reason`: `too_old`, `in_future`, `unknown_stop`, …, and `index`) |
| `invalid_ingest_token` | 401 | OwnTracks/Shortcut token invalid or revoked |
| `realtime_unavailable` | 503 | Realtime negotiate failed: poll `/events` instead (has `retryAfter`) |
| `telegram_not_configured` | 503 | Telegram isn't set up on this server |
| `invalid_webhook_secret` | 401 | Telegram webhook secret mismatch |

## In-band errors (2xx responses)

- **Chat stream** (`POST /api/trips/{tripId}/chat`): `event: error` with
  `data: {"detail", "code", "retryable": bool, "retryAfter"?, "requestId"?}`. A turn that ends with no reply and no
  change card is `error` `ai_output_invalid` (retryable; `ai_input_rejected` when the content filter cut it off),
  never an empty `done`. A reply cut off after the change card was proposed still ends in `done` (the card is the
  answer, with a short "review the card" text). A stream that ends without `done` or `error` was cut off; clients say
  so and offer Retry.
- **Extraction** (`POST /extract`, `/uploads`, `/uploads/{id}/extract`): the stored file is kept even when reading it
  fails; `extraction.code` / `extraction.detail` / `extraction.retryAfter` say why (`ai_*`, `unsupported_image`,
  `storage_unavailable`, `internal_error`; a detail that asks people to wait states the wait of `retryAfter`). Clients
  show the detail and offer "read again".
- **Fleet runs and agent runs**: `tasks[].error` is a short human summary and `errorCode` a stable code
  (`app/jobs/errors.py`); the raw exception text is never stored or broadcast. A step stopped by the worker's time
  limit is `timeout` in the fleet task, the `agent_run` doc and their `fleet.progress` events alike.
- **Notification delivery report**: `results[].code` (e.g. `delivery_error`) plus a human `reason`.

## Clients

Both the PWA (`frontend/src/api/client.ts`, `frontend/src/lib/errors.ts`) and iOS
(`RoadTripKit/APIError.swift`) parse every error once into `{status, code, detail, retryAfter, requestId}`, and:

- show `detail` only when the body is JSON with a non-empty string `detail`; otherwise (HTML/plain-text proxy pages,
  empty bodies) a sentence for the status class, never the raw text;
- show `detail` as-is: it is complete and already states any wait. Never append a wait hint built from
  `retryAfter` (that would say it twice); use `retryAfter` for the Retry countdown and to keep Retry disabled until
  it passes;
- tell offline (no network) apart from "can't reach the server" and timeouts;
- use `code` where the next step differs: sign in again, retry later (`retryAfter`, countdown on Retry), the plan
  changed (refresh), ask in Chat for `needs_chat_orchestrator`, and for `needs_clarification` to continue the
  conversation (answer the assistant's question there); never for `ai_*` failures (Chat runs the same assistant);
- offer Retry for status 0, 408, 429 and 5xx (except 501) and for `concurrent_modification` / `conflict` /
  `invite_busy` / `attachment_busy`; not for `ai_auth_failed`, `ai_budget_exceeded`, `ai_input_rejected`,
  `maps_not_configured`, `maps_quota_exceeded`, `itinerary_not_initialised`, `trip_not_found`, or a `retryAfter`
  over 15 minutes;
- keep already-loaded data on screen when a refresh fails, with a slim "Couldn't refresh · Retry" notice;
- never show an empty state ("Inbox zero", "Nobody is sharing") when the load failed;
- treat a coded 404 as an error; only an uncoded 404/405/501 from a route that may not be deployed means "not
  available yet".
