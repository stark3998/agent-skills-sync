// src/api/client.ts
/**
 * Thin fetch wrapper for the APP_NAME API.
 *
 * - Cookie session auth: every request uses `credentials: "include"`.
 * - CSRF: the backend rejects state-changing requests without `X-Requested-With: fetch`; we send it on all requests.
 * - Errors follow docs/api-errors.md: every failure becomes a typed `ApiError` carrying a user-facing `detail` (the
 *   server's JSON `detail`, or a sentence for the status class when the body isn't JSON — never raw text or HTML),
 *   the stable `code`, `retryAfter` (body or `Retry-After` header) and `requestId`. The raw body stays in `body`.
 * - 401 → full-page redirect to `/login?next=<current path>` (opt out with `redirectOn401: false`).
 * - Optimistic concurrency: pass `ifMatch` (ETag / version); a 409/412 throws `ConflictError` carrying the latest
 *   server version so the UI can rebase or show a diff.
 */

export type HttpMethod = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';
export type QueryValue = string | number | boolean | null | undefined;

export interface ApiRequestOptions {
  method?: HttpMethod;
  /** JSON-serialised unless it is FormData/Blob/URLSearchParams/string. */
  body?: unknown;
  query?: Record<string, QueryValue>;
  headers?: Record<string, string>;
  /** Sent as `If-Match`. Numbers are sent as-is (version), strings verbatim (ETag). */
  ifMatch?: string | number;
  signal?: AbortSignal;
  /** Redirect to /login on 401 (default true). Use false for "am I signed in?" probes. */
  redirectOn401?: boolean;
}

export interface ApiResponse<T> {
  data: T;
  status: number;
  /** ETag response header, if any — feed back as `ifMatch` on the next write. */
  etag: string | null;
}

/** One invalid request field (422 `validation_error` → `errors[]`). The submitted value is never included. */
export interface FieldError {
  field: string;
  message: string;
  type?: string;
}

export interface ApiErrorMeta {
  /** Stable snake_case reason (lower-cased); null when the response had none. */
  code?: string | null;
  /** Seconds to wait before trying again. */
  retryAfter?: number | null;
  requestId?: string | null;
  fieldErrors?: FieldError[];
  /** Status 0 only: the browser reports no network at all (vs. "the server can't be reached"). */
  offline?: boolean;
}

// ------------------------------------------------------------------------------------------------ copy

export const OFFLINE_MESSAGE = 'You’re offline. Check your connection and try again.';
export const UNREACHABLE_MESSAGE = 'Couldn’t reach the server. Check your connection and try again.';
export const SERVER_ERROR_MESSAGE =
  'The app’s server ran into a problem. Please try again in a moment.';
export const UNAVAILABLE_MESSAGE =
  'The app is temporarily unavailable. Please try again in a moment.';

const STATUS_MESSAGES: Record<number, string> = {
  400: 'That request isn’t valid.',
  401: 'Please sign in to continue.',
  403: 'You don’t have permission to do that.',
  404: 'That couldn’t be found.',
  405: 'That action isn’t supported here.',
  408: 'The server took too long to respond. Please try again.',
  409: 'That conflicts with a change made elsewhere. Refresh and try again.',
  410: 'That is no longer available.',
  412: 'That changed in the meantime. Refresh and try again.',
  413: 'That’s too large to send.',
  415: 'That file type isn’t supported.',
  422: 'Some of the information sent isn’t valid.',
  429: 'You’re going a bit fast. Please wait a moment and try again.',
};

/**
 * The sentence for a status when the response has no usable JSON `detail` (proxy pages, plain-text 500s, empty
 * bodies) or the request never got an answer (status 0).
 */
export function statusMessage(status: number, offline = false): string {
  if (status === 0) return offline ? OFFLINE_MESSAGE : UNREACHABLE_MESSAGE;
  const known = STATUS_MESSAGES[status];
  if (known) return known;
  if (status === 502 || status === 503 || status === 504) return UNAVAILABLE_MESSAGE;
  if (status >= 500) return SERVER_ERROR_MESSAGE;
  return 'That request couldn’t be completed.';
}

// ------------------------------------------------------------------------------------------------ errors

export class ApiError extends Error {
  readonly status: number;
  /** User-facing sentence: the server's JSON `detail`, else a sentence for the status class. Safe to show. */
  readonly detail: string;
  /**
   * True when `detail` is the generic sentence for the status, written here (the response had no usable JSON
   * `detail`, or the request never got an answer). False for the server's own sentence, which is complete: when
   * waiting helps it already says how long (docs/api-errors.md).
   */
  readonly genericDetail: boolean;
  /** Stable reason from the error body (`code`, lower-cased); null when there was none. Branch on this. */
  readonly code: string | null;
  /** Seconds to wait before retrying (body `retryAfter` or the `Retry-After` header). */
  readonly retryAfter: number | null;
  /** Correlation id of an unexpected server error (body `requestId` / `X-Request-ID`), for support. */
  readonly requestId: string | null;
  /** Per-field problems of a 422 `validation_error`. */
  readonly fieldErrors: FieldError[];
  /** Status 0: true when the browser is offline, false when the server just couldn't be reached. */
  readonly offline: boolean;
  /** Raw parsed response body (JSON or text) — for debugging only, never shown to users. */
  readonly body: unknown;
  /** When the error happened (epoch ms); anchors `retryAfter` countdowns. */
  readonly at: number;

  constructor(
    status: number,
    detail?: string | null,
    body: unknown = null,
    meta: ApiErrorMeta = {},
  ) {
    const fromBody = metaFromBody(body);
    const offline = meta.offline ?? false;
    const own = typeof detail === 'string' ? detail.trim() : '';
    const text = own || statusMessage(status, offline);
    super(text);
    this.name = 'ApiError';
    this.status = status;
    this.detail = text;
    this.genericDetail = !own;
    this.body = body;
    this.code = normaliseCode(meta.code ?? fromBody.code);
    this.retryAfter = meta.retryAfter ?? fromBody.retryAfter;
    this.requestId = meta.requestId ?? fromBody.requestId;
    this.fieldErrors = meta.fieldErrors ?? fromBody.fieldErrors;
    this.offline = offline;
    this.at = Date.now();
  }

  /** Epoch ms from which retrying makes sense (null: right away). */
  get retryAt(): number | null {
    return this.retryAfter ? this.at + this.retryAfter * 1000 : null;
  }
}

/** 409 Conflict / 412 Precondition Failed for `If-Match` writes. `latest` is the server's current version payload. */
export class ConflictError<TLatest = unknown> extends ApiError {
  readonly latest: TLatest | null;
  readonly latestEtag: string | null;

  constructor(
    status: number,
    detail: string | null | undefined,
    body: unknown,
    latest: TLatest | null,
    latestEtag: string | null,
    meta: ApiErrorMeta = {},
  ) {
    super(status, detail, body, meta);
    this.name = 'ConflictError';
    this.latest = latest;
    this.latestEtag = latestEtag;
  }
}

export function isApiError(e: unknown): e is ApiError {
  return e instanceof ApiError;
}

export function isConflictError<T = unknown>(e: unknown): e is ConflictError<T> {
  return e instanceof ConflictError;
}

/** A request cancelled through its AbortSignal (never shown as an error). */
export function isAbortError(e: unknown): boolean {
  return (
    (typeof DOMException !== 'undefined' && e instanceof DOMException && e.name === 'AbortError') ||
    (e instanceof Error && e.name === 'AbortError')
  );
}

// ------------------------------------------------------------------------------------------------ redirects

/** Sanitise a post-login redirect target to a same-origin path. */
export function safeNext(next: string | null | undefined, fallback = '/'): string {
  if (!next || !next.startsWith('/') || next.startsWith('//') || next.startsWith('/\\'))
    return fallback;
  return next;
}

export function loginPath(next?: string): string {
  const target = safeNext(next, '/');
  return target === '/' ? '/login' : `/login?next=${encodeURIComponent(target)}`;
}

type UnauthorizedHandler = () => void;

const defaultUnauthorizedHandler: UnauthorizedHandler = () => {
  const { pathname, search, hash } = window.location;
  if (pathname.startsWith('/login')) return;
  window.location.assign(loginPath(`${pathname}${search}${hash}`));
};

let onUnauthorized: UnauthorizedHandler = defaultUnauthorizedHandler;

/** Override the 401 behaviour (tests, native shells). Returns a restore function. */
export function setUnauthorizedHandler(handler: UnauthorizedHandler): () => void {
  const prev = onUnauthorized;
  onUnauthorized = handler;
  return () => {
    onUnauthorized = prev;
  };
}

/** The shared "session expired" path (sign-in redirect) for requests that bypass `apiRequest` (SSE, XHR). */
export function notifyUnauthorized(): void {
  onUnauthorized();
}

// ------------------------------------------------------------------------------------------------ parsing

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v);
}

function str(v: unknown): string | null {
  return typeof v === 'string' && v.trim() ? v.trim() : null;
}

function normaliseCode(v: unknown): string | null {
  const s = str(v);
  return s ? s.toLowerCase() : null;
}

function positiveSeconds(v: unknown): number | null {
  const n =
    typeof v === 'number' ? v : typeof v === 'string' && /^\d+(\.\d+)?$/.test(v) ? Number(v) : NaN;
  return Number.isFinite(n) && n > 0 ? Math.ceil(n) : null;
}

/** `Retry-After`: delta-seconds or an HTTP date. */
export function parseRetryAfter(value: string | null | undefined, now = Date.now()): number | null {
  if (!value) return null;
  const seconds = positiveSeconds(value.trim());
  if (seconds !== null) return seconds;
  const at = Date.parse(value);
  return Number.isNaN(at) ? null : positiveSeconds((at - now) / 1000);
}

const MAX_DETAIL_CHARS = 300;

function cap(text: string): string {
  return text.length > MAX_DETAIL_CHARS
    ? `${text.slice(0, MAX_DETAIL_CHARS - 1).trimEnd()}…`
    : text;
}

const LOC_ROOTS = new Set(['body', 'query', 'path', 'header', 'cookie']);

/** "attachmentIds" → "Attachment ids"; "start_date" → "Start date". */
function fieldLabel(loc: unknown[]): string {
  const name = [...loc].reverse().find((p): p is string => typeof p === 'string') ?? '';
  if (!name) return 'This value';
  // No lookbehind: older iOS Safari can't parse it.
  const words = name
    .replace(/([a-z0-9])([A-Z])/g, '$1 $2')
    .replace(/_/g, ' ')
    .trim();
  return words.charAt(0).toUpperCase() + words.slice(1).toLowerCase();
}

function sentence(text: string): string {
  const t = text.trim();
  return /[.!?]$/.test(t) ? t : `${t}.`;
}

function count(v: unknown): string {
  return typeof v === 'number' ? v.toLocaleString('en-US') : String(v ?? '');
}

/** One FastAPI/pydantic validation item (`{loc, msg, type, ctx}`) → a readable sentence. Input is never echoed. */
function legacyFieldError(item: unknown): FieldError | null {
  if (!isRecord(item)) return null;
  const loc = Array.isArray(item.loc)
    ? item.loc.filter((p) => !(typeof p === 'string' && LOC_ROOTS.has(p)))
    : [];
  const label = fieldLabel(loc);
  const type = typeof item.type === 'string' ? item.type : '';
  const ctx = isRecord(item.ctx) ? item.ctx : {};
  let msg = typeof item.msg === 'string' ? item.msg.trim() : '';
  if (!msg && !type) return null;
  let message: string;
  if (type === 'missing' || /^field required$/i.test(msg)) message = `${label} is required.`;
  else if (type === 'string_too_long')
    message = `${label} is too long (at most ${count(ctx.max_length)} characters).`;
  else if (type === 'string_too_short')
    message =
      ctx.min_length === undefined || ctx.min_length === 1
        ? `${label} can’t be empty.`
        : `${label} is too short (at least ${count(ctx.min_length)} characters).`;
  else if (type === 'too_long')
    message = `${label} has too many entries (at most ${count(ctx.max_length)}).`;
  else if (type === 'too_short')
    message = `${label} needs at least ${count(ctx.min_length)} entries.`;
  else {
    for (const prefix of ['Value error, ', 'Assertion failed, ']) {
      if (msg.startsWith(prefix)) msg = msg.slice(prefix.length);
    }
    if (msg.startsWith('Input should')) message = sentence(`${label} should${msg.slice(12)}`);
    else if (msg.startsWith('Input ')) message = sentence(`${label} ${msg.slice(6)}`);
    else
      message = sentence(msg ? msg.charAt(0).toUpperCase() + msg.slice(1) : `${label} isn’t valid`);
  }
  return { field: loc.map(String).join('.'), message, type: type || undefined };
}

function fieldErrorsFrom(body: Record<string, unknown>): FieldError[] {
  if (Array.isArray(body.errors)) {
    return body.errors
      .map((e): FieldError | null => {
        if (!isRecord(e) || typeof e.message !== 'string' || !e.message.trim()) return null;
        return {
          field: typeof e.field === 'string' ? e.field : '',
          message: e.message.trim(),
          type: typeof e.type === 'string' ? e.type : undefined,
        };
      })
      .filter((e): e is FieldError => e !== null);
  }
  if (Array.isArray(body.detail)) {
    return body.detail.map(legacyFieldError).filter((e): e is FieldError => e !== null);
  }
  return [];
}

function metaFromBody(
  body: unknown,
): Required<Pick<ApiErrorMeta, 'code' | 'retryAfter' | 'requestId' | 'fieldErrors'>> {
  if (!isRecord(body)) return { code: null, retryAfter: null, requestId: null, fieldErrors: [] };
  const nested = isRecord(body.detail) ? body.detail : {};
  return {
    code: normaliseCode(body.code) ?? normaliseCode(nested.code),
    retryAfter: positiveSeconds(body.retryAfter) ?? positiveSeconds(nested.retryAfter),
    requestId: str(body.requestId),
    fieldErrors: fieldErrorsFrom(body),
  };
}

/**
 * The user-facing sentence of a JSON error body, or null when there is none. Only JSON bodies count: a string body
 * (Starlette's plain-text 500, an Envoy/Container Apps page, HTML) is never shown.
 * Handles `{detail: "…"}`, FastAPI validation lists `{detail: [{loc, msg, type}]}` and `{detail: {message}}`.
 */
export function detailFromBody(body: unknown): string | null {
  if (!isRecord(body)) return null;
  const d = body.detail;
  if (typeof d === 'string') return d.trim() ? cap(d.trim()) : null;
  if (Array.isArray(d)) {
    const errors = d.map(legacyFieldError).filter((e): e is FieldError => e !== null);
    const first = errors[0];
    if (!first) return null;
    const more = errors.length - 1;
    return cap(
      more > 0
        ? `${first.message} (${more} more problem${more > 1 ? 's' : ''} in this request.)`
        : first.message,
    );
  }
  if (isRecord(d)) return str(d.detail) ? cap(str(d.detail) as string) : str(d.message);
  return null;
}

/** Find the "latest version" payload in a conflict body ({latest} | {current} | {detail:{latest|current}}). */
function extractLatest(body: unknown): unknown {
  if (!isRecord(body)) return null;
  for (const key of ['latest', 'current', 'currentVersion'] as const) {
    if (body[key] !== undefined) return body[key];
  }
  if (isRecord(body.detail)) {
    for (const key of ['latest', 'current', 'currentVersion'] as const) {
      if (body.detail[key] !== undefined) return body.detail[key];
    }
  }
  return null;
}

/** Response header lookup (fetch `Headers.get` or XHR `getResponseHeader`). */
export type HeaderGetter = (name: string) => string | null;

/**
 * The typed error for a non-2xx response: `ConflictError` for 409/412, `ApiError` otherwise. Shared by `apiRequest`,
 * the chat stream and the XHR upload so every transport reports failures the same way.
 */
export function errorFromResponse(
  status: number,
  body: unknown,
  header: HeaderGetter = () => null,
): ApiError {
  const fromBody = metaFromBody(body);
  const meta: ApiErrorMeta = {
    ...fromBody,
    retryAfter: fromBody.retryAfter ?? parseRetryAfter(header('retry-after')),
    requestId: fromBody.requestId ?? str(header('x-request-id')),
  };
  const detail = detailFromBody(body);
  if (status === 409 || status === 412) {
    return new ConflictError(status, detail, body, extractLatest(body), header('etag'), meta);
  }
  return new ApiError(status, detail, body, meta);
}

/** A request that never got an answer (fetch rejected): offline vs. "couldn't reach the server". */
export function networkError(): ApiError {
  const offline = typeof navigator !== 'undefined' && navigator.onLine === false;
  return new ApiError(0, null, null, { offline });
}

/** Parse a response body: JSON when it is JSON, else the raw text (kept for debugging), null when empty. */
export function parseBodyText(text: string, contentType: string | null | undefined): unknown {
  if (!text) return null;
  if ((contentType ?? '').includes('json')) {
    try {
      return JSON.parse(text) as unknown;
    } catch {
      return text;
    }
  }
  return text;
}

// ------------------------------------------------------------------------------------------------ requests

function buildUrl(path: string, query?: Record<string, QueryValue>): string {
  if (!query) return path;
  const params = new URLSearchParams();
  for (const [k, v] of Object.entries(query)) {
    if (v !== undefined && v !== null) params.append(k, String(v));
  }
  const qs = params.toString();
  return qs ? `${path}${path.includes('?') ? '&' : '?'}${qs}` : path;
}

function isRawBody(body: unknown): body is BodyInit {
  return (
    typeof body === 'string' ||
    body instanceof FormData ||
    body instanceof Blob ||
    body instanceof URLSearchParams ||
    body instanceof ArrayBuffer
  );
}

async function parseBody(res: Response): Promise<unknown> {
  if (res.status === 204 || res.status === 205) return null;
  let text = '';
  try {
    text = await res.text();
  } catch (err) {
    // The connection dropped mid-body: a success without its data is a network failure; an error response
    // still gets its status sentence.
    if (isAbortError(err)) throw err;
    if (res.ok) throw networkError();
  }
  return parseBodyText(text, res.headers.get('content-type'));
}

/** Perform a request and return data + status + ETag. Throws `ApiError` / `ConflictError`. */
export async function apiRequest<T>(
  path: string,
  opts: ApiRequestOptions = {},
): Promise<ApiResponse<T>> {
  const { method = 'GET', body, query, headers = {}, ifMatch, signal, redirectOn401 = true } = opts;
  const finalHeaders: Record<string, string> = {
    Accept: 'application/json',
    'X-Requested-With': 'fetch',
    ...headers,
  };
  let payload: BodyInit | undefined;
  if (body !== undefined) {
    if (isRawBody(body)) {
      payload = body;
    } else {
      payload = JSON.stringify(body);
      finalHeaders['Content-Type'] = 'application/json';
    }
  }
  if (ifMatch !== undefined) finalHeaders['If-Match'] = String(ifMatch);

  let res: Response;
  try {
    res = await fetch(buildUrl(path, query), {
      method,
      body: payload,
      headers: finalHeaders,
      credentials: 'include',
      signal,
    });
  } catch (err) {
    if (isAbortError(err)) throw err;
    throw networkError();
  }

  const data = await parseBody(res);
  const etag = res.headers.get('etag');

  if (res.ok) return { data: data as T, status: res.status, etag };

  if (res.status === 401 && redirectOn401) onUnauthorized();
  throw errorFromResponse(res.status, data, (name) => res.headers.get(name));
}

/** Convenience: like `apiRequest` but returns only the parsed body. */
export async function api<T>(path: string, opts?: ApiRequestOptions): Promise<T> {
  return (await apiRequest<T>(path, opts)).data;
}

type BodyOpts = Omit<ApiRequestOptions, 'method' | 'body'>;

export const http = {
  get: <T>(path: string, opts?: Omit<ApiRequestOptions, 'method' | 'body'>) => api<T>(path, opts),
  post: <T>(path: string, body?: unknown, opts?: BodyOpts) =>
    api<T>(path, { ...opts, method: 'POST', body }),
  put: <T>(path: string, body?: unknown, opts?: BodyOpts) =>
    api<T>(path, { ...opts, method: 'PUT', body }),
  patch: <T>(path: string, body?: unknown, opts?: BodyOpts) =>
    api<T>(path, { ...opts, method: 'PATCH', body }),
  delete: <T>(path: string, opts?: BodyOpts) => api<T>(path, { ...opts, method: 'DELETE' }),
};
