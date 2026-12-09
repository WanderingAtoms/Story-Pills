// Test double for everything the Edge Functions talk to over the network.
//
// The functions call `Deno.serve(handler)` when imported and reach Supabase and Claude
// through `fetch`. This file stubs both: it captures each handler so a test can call it
// with a plain `Request`, and answers `fetch` from a small in-memory imitation of
// Supabase Auth, PostgREST and the Claude Messages API. No network, no AI cost.

export const SUPABASE_URL = "http://supabase.test";

// ---------- environment (must be set before the functions are imported) ----------
Deno.env.set("SUPABASE_URL", SUPABASE_URL);
Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", "service-role-test-key");
Deno.env.set("ANTHROPIC_API_KEY", "sk-ant-test");
Deno.env.set("STORY_MODEL", "claude-haiku-5-5");

// ---------- users ----------
export interface FakeUser {
  id: string;
  email: string;
  user_metadata: Record<string, unknown>;
}

export const ALICE: FakeUser = {
  id: "11111111-1111-4111-8111-111111111111",
  email: "alice@example.com",
  user_metadata: { name: "Alice  Reader " },
};
export const BOB: FakeUser = {
  id: "22222222-2222-4222-8222-222222222222",
  email: "bob@example.com",
  user_metadata: {},
};

/** Access token the fake Auth server accepts for this user. */
export const tokenFor = (u: FakeUser) => `token-${u.id}`;

// ---------- in-memory database ----------
type Row = Record<string, unknown>;

export const db = {
  users: [ALICE, BOB] as FakeUser[],
  stories: [] as Row[],
  chapters: [] as Row[],
  community_stories: [] as Row[],
  ai_usage: [] as Row[],
};

/** Every outgoing request, for assertions about what the functions sent. */
export const requests: { method: string; url: URL; body: unknown }[] = [];

// ---------- Claude behaviour, adjustable per test ----------
export type ClaudeMode =
  | "ok"
  | "refusal"
  | "max_tokens"
  | "rate_limit"
  | "bad_key"
  | "server_error";

export const claude = {
  mode: "ok" as ClaudeMode,
  /** User prompts Claude received, in order. */
  prompts: [] as string[],
  /** Full request bodies Claude received. */
  bodies: [] as Record<string, unknown>[],
  calls: 0,
  /** Runs while the "AI" is writing, e.g. to simulate a second request finishing first. */
  onCall: null as null | (() => void),
};

/** Make the next matching database request fail with a 500, to test partial failures. */
export const faults: { table: string; method: string }[] = [];

export function reset() {
  db.stories = [];
  db.chapters = [];
  db.community_stories = [];
  db.ai_usage = [];
  requests.length = 0;
  claude.mode = "ok";
  claude.prompts = [];
  claude.bodies = [];
  claude.calls = 0;
  claude.onCall = null;
  faults.length = 0;
}

let nextId = 1;
export function uuid(): string {
  const n = (nextId++).toString(16).padStart(12, "0");
  return `aaaaaaaa-aaaa-4aaa-8aaa-${n}`;
}

// ---------- canned AI output ----------
export const fakeChapter = (n: number) => ({
  title: `Chapter Title ${n}`,
  kicker: "Something stirs",
  paragraphs: [`Paragraph one of chapter ${n}.`, "Paragraph two."],
  summary: `Recap of chapter ${n}.`,
  events: ["A", "B", "C"],
});

export const fakeConcept = (i: number) => ({
  title: `Concept ${i}`,
  description: "A hook.",
  opening: "It began at dusk.",
  motif: "moon",
  tags: ["tag"],
});

// ---------- fetch router ----------
function json(body: unknown, status = 200, headers: Record<string, string> = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...headers },
  });
}

/** PostgREST filters used by the functions: `col=eq.value`. */
function matches(row: Row, params: URLSearchParams): boolean {
  for (const [key, value] of params) {
    if (["select", "order", "on_conflict", "limit", "columns"].includes(key)) continue;
    if (!value.startsWith("eq.")) throw new Error(`Fake PostgREST: unsupported filter ${key}=${value}`);
    if (String(row[key]) !== value.slice(3)) return false;
  }
  return true;
}

function project(row: Row, select: string | null): Row {
  if (!select || select === "*") return { ...row };
  const out: Row = {};
  for (const col of select.split(",").map((c) => c.trim())) out[col] = row[col];
  return out;
}

function postgrest(req: Request, url: URL, body: unknown): Response {
  const table = url.pathname.replace("/rest/v1/", "") as keyof typeof db;
  const rows = db[table] as Row[] | undefined;
  if (!rows) return json({ message: `relation ${table} does not exist` }, 404);
  const fault = faults.findIndex((f) => f.table === table && f.method === req.method);
  if (fault >= 0) {
    faults.splice(fault, 1);
    return json({ code: "XX000", message: "injected failure" }, 500);
  }
  const params = url.searchParams;
  const wantsObject = (req.headers.get("Accept") ?? "").includes("vnd.pgrst.object");
  const prefer = req.headers.get("Prefer") ?? "";
  const returnRows = prefer.includes("return=representation");

  const reply = (result: Row[]) => {
    const shaped = result.map((r) => project(r, params.get("select")));
    if (wantsObject) {
      if (shaped.length !== 1) return json({ code: "PGRST116", message: "not one row" }, 406);
      return json(shaped[0]);
    }
    return returnRows || req.method === "GET" ? json(shaped) : new Response(null, { status: 204 });
  };

  switch (req.method) {
    case "GET": {
      let result = rows.filter((r) => matches(r, params));
      const order = params.get("order");
      if (order) {
        const [col, dir] = order.split(".");
        result = [...result].sort((a, b) => (Number(a[col]) - Number(b[col])) * (dir === "desc" ? -1 : 1));
      }
      return reply(result);
    }
    case "POST": {
      const incoming = (Array.isArray(body) ? body : [body]) as Row[];
      const inserted: Row[] = [];
      for (const raw of incoming) {
        const row: Row = { ...raw };
        if (table === "stories") row.id ??= uuid();
        if (table === "chapters") {
          if (db.chapters.some((c) => c.story_id === row.story_id && c.number === row.number)) {
            return json({ code: "23505", message: "duplicate key value violates unique constraint" }, 409);
          }
        }
        if (table === "community_stories") {
          const exists = db.community_stories.some((c) => c.story_id === row.story_id);
          if (exists && prefer.includes("resolution=ignore-duplicates")) continue;
          if (exists) return json({ code: "23505", message: "duplicate" }, 409);
          row.published_at ??= new Date().toISOString();
        }
        rows.push(row);
        inserted.push(row);
      }
      return reply(inserted);
    }
    case "PATCH": {
      const hit = rows.filter((r) => matches(r, params));
      for (const r of hit) Object.assign(r, body as Row);
      return reply(hit);
    }
    case "DELETE": {
      const keep = rows.filter((r) => !matches(r, params));
      const removed = rows.filter((r) => matches(r, params));
      (db[table] as Row[]) = keep;
      return reply(removed);
    }
  }
  return json({ message: "method not supported" }, 405);
}

function auth(req: Request, url: URL): Response {
  if (url.pathname === "/auth/v1/user") {
    const token = req.headers.get("Authorization")?.replace(/^Bearer\s+/i, "");
    const user = db.users.find((u) => tokenFor(u) === token);
    if (!user) return json({ code: 401, msg: "invalid JWT" }, 401);
    return json({ ...user, aud: "authenticated", role: "authenticated" });
  }
  return json({ msg: "not found" }, 404);
}

function anthropic(body: Record<string, unknown>): Response {
  claude.calls++;
  const messages = body.messages as { content: string }[];
  claude.prompts.push(messages[0].content);
  claude.bodies.push(body);
  claude.onCall?.();
  const noRetry = { "retry-after-ms": "0", "x-should-retry": "false" };
  switch (claude.mode) {
    case "rate_limit":
      return json({ type: "error", error: { type: "rate_limit_error", message: "slow down" } }, 429, noRetry);
    case "bad_key":
      return json({ type: "error", error: { type: "authentication_error", message: "bad key" } }, 401, noRetry);
    case "server_error":
      return json({ type: "error", error: { type: "api_error", message: "boom" } }, 500, noRetry);
  }
  // Which schema was requested? Chapters have `paragraphs`, concept lists have `concepts`.
  const wantsChapter = JSON.stringify(body.output_config ?? {}).includes("paragraphs");
  const prompt = messages[0].content;
  const n = Number(/Write chapter (\d+)/.exec(prompt)?.[1] ?? 1);
  const count = Number(/Write (\d+) different story concepts/.exec(prompt)?.[1] ?? 4);
  const payload = wantsChapter
    ? fakeChapter(n)
    // Return one extra concept so tests can check the server trims to `count`.
    : { concepts: Array.from({ length: count + 1 }, (_, i) => fakeConcept(i + 1)) };

  const stop = claude.mode === "refusal" ? "refusal" : claude.mode === "max_tokens" ? "max_tokens" : "end_turn";
  const text = claude.mode === "ok" ? JSON.stringify(payload) : "";
  return json({
    id: "msg_test",
    type: "message",
    role: "assistant",
    model: String(body.model),
    content: text ? [{ type: "text", text }] : [],
    stop_reason: stop,
    stop_sequence: null,
    usage: { input_tokens: 100, output_tokens: 200 },
  });
}

const realFetch = globalThis.fetch;
globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
  const req = new Request(input, init);
  const url = new URL(req.url);
  const text = req.body ? await req.text() : "";
  const body = text ? JSON.parse(text) : undefined;
  requests.push({ method: req.method, url, body });

  if (url.origin === SUPABASE_URL) {
    if (url.pathname.startsWith("/auth/v1/")) return auth(req, url);
    if (url.pathname.startsWith("/rest/v1/")) return postgrest(req, url, body);
  }
  if (url.hostname === "api.anthropic.com") return anthropic(body);
  // Anything else is a bug in the test: fail loudly instead of reaching the internet.
  throw new Error(`Unexpected network call in test: ${req.method} ${url}`);
};
export { realFetch };

// ---------- capture the handlers ----------
type Handler = (req: Request) => Promise<Response>;
let captured: Handler | null = null;
// deno-lint-ignore no-explicit-any
(Deno as any).serve = (handler: Handler) => {
  captured = handler;
  return { finished: Promise.resolve(), shutdown: async () => {}, ref() {}, unref() {}, addr: {} };
};

const handlers = new Map<string, Handler>();

/** Imports an Edge Function and returns the handler it passed to `Deno.serve`. */
export async function loadFunction(name: "chapters" | "concepts" | "publish"): Promise<Handler> {
  // A module runs once per process, so remember each handler.
  const known = handlers.get(name);
  if (known) return known;
  captured = null;
  await import(`../${name}/index.ts`);
  if (!captured) throw new Error(`${name} did not call Deno.serve`);
  handlers.set(name, captured);
  return captured;
}

/** Builds a request the way the app's Supabase SDK sends it. */
export function call(
  handler: Handler,
  body: unknown,
  opts: { user?: FakeUser | null; method?: string; rawBody?: string; token?: string } = {},
): Promise<Response> {
  const headers: Record<string, string> = { "Content-Type": "application/json" };
  const user = opts.user === undefined ? ALICE : opts.user;
  if (opts.token) headers.Authorization = `Bearer ${opts.token}`;
  else if (user) headers.Authorization = `Bearer ${tokenFor(user)}`;
  const method = opts.method ?? "POST";
  return handler(
    new Request("http://functions.test/", {
      method,
      headers,
      body: method === "GET" ? undefined : opts.rawBody ?? JSON.stringify(body),
    }),
  );
}

// The storyteller logs one line per AI call; hide those in test output.
const log = console.log;
console.log = (...args: unknown[]) => {
  if (typeof args[0] === "string" && args[0].startsWith("[claude]")) return;
  log(...args);
};
