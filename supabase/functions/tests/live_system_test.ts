// System tests against the DEPLOYED Supabase project. Skipped unless LIVE=1.
//
//   LIVE=1 SUPABASE_URL=https://<ref>.supabase.co SUPABASE_KEY=<publishable key> \
//     deno test --allow-env --allow-net tests/live_system_test.ts
//
// Everything here is anonymous and read-only from the server's point of view: no account is
// created, no AI is called, and every write attempt is expected to be refused.
import { assert, assertEquals } from "jsr:@std/assert@1";

const LIVE = Deno.env.get("LIVE") === "1";
const URL_ = Deno.env.get("SUPABASE_URL") ?? "";
const KEY = Deno.env.get("SUPABASE_KEY") ?? "";
const ignore = !LIVE || !URL_ || !KEY;

// These run in their own process with the real fetch (fake_backend.ts is not imported).
const fn = (name: string, init: RequestInit = {}) =>
  fetch(`${URL_}/functions/v1/${name}`, {
    ...init,
    headers: { apikey: KEY, "Content-Type": "application/json", ...(init.headers ?? {}) },
  });

const rest = (path: string, init: RequestInit = {}) =>
  fetch(`${URL_}/rest/v1/${path}`, {
    ...init,
    headers: { apikey: KEY, "Content-Type": "application/json", ...(init.headers ?? {}) },
  });

const FUNCTIONS = ["concepts", "chapters", "publish"];

Deno.test({ name: "SYS-01 deployed functions only accept POST", ignore, async fn() {
  for (const name of FUNCTIONS) {
    const res = await fn(name, { method: "GET" });
    assertEquals(res.status, 405, name);
    await res.body?.cancel();
  }
} });

Deno.test({ name: "SYS-02 deployed functions refuse requests without a login (no AI cost)", ignore, async fn() {
  const body = JSON.stringify({ genre: "Mystery" });
  for (const name of FUNCTIONS) {
    const res = await fn(name, { method: "POST", body });
    assertEquals(res.status, 401, name);
    assertEquals((await res.json()).error, "Please log in.");
  }
} });

Deno.test({ name: "SYS-03 a forged or anon token is refused", ignore, async fn() {
  const forged = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMTExMTExMS0xMTExLTQxMTEtODExMS0xMTExMTExMTExMTEiLCJyb2xlIjoiYXV0aGVudGljYXRlZCJ9.bad";
  for (const token of [forged, KEY]) {
    const res = await fn("chapters", {
      method: "POST",
      headers: { Authorization: `Bearer ${token}` },
      body: JSON.stringify({ genre: "Mystery", storyId: crypto.randomUUID() }),
    });
    assertEquals(res.status, 401);
    await res.body?.cancel();
  }
} });

const PRIVATE_TABLES = ["stories", "chapters", "ai_usage", "community_stories", "story_comments", "story_likes",
  "comment_likes", "story_social_counts", "story_comments_with_likes"];

Deno.test({ name: "SYS-04 logged-out visitors can read no table or view (RLS + grants)", ignore, async fn() {
  for (const table of PRIVATE_TABLES) {
    const res = await rest(`${table}?select=*&limit=1`);
    const text = await res.text();
    // Either refused outright, or an empty list. Never a row.
    const refused = res.status === 401 || res.status === 403 || res.status === 404;
    assert(refused || text.trim() === "[]", `${table}: HTTP ${res.status} ${text.slice(0, 120)}`);
  }
} });

Deno.test({ name: "SYS-05 logged-out visitors can't write stories, chapters, comments or likes", ignore, async fn() {
  const story = crypto.randomUUID();
  const attempts: [string, unknown][] = [
    ["stories", { title: "x", description: "x", opening: "x", length_name: "x", total_chapters: 1 }],
    ["chapters", { story_id: story, number: 1, genre: "Mystery", title: "x", kicker: "x", paragraphs: ["x"], summary: "x" }],
    ["story_comments", { story_id: story, body: "spam" }],
    ["story_likes", { story_id: story }],
    ["ai_usage", { kind: "chapter", model: "x", input_tokens: 0, output_tokens: 0 }],
  ];
  for (const [table, row] of attempts) {
    const res = await rest(table, { method: "POST", body: JSON.stringify(row), headers: { Prefer: "return=minimal" } });
    const text = await res.text();
    assert(res.status >= 400, `${table} accepted an anonymous write: HTTP ${res.status} ${text}`);
  }
} });

Deno.test({ name: "SYS-06 the AI key never appears in responses (NFR-S1)", ignore, async fn() {
  const res = await fn("concepts", { method: "POST", body: "{not json" });
  const text = await res.text();
  assert(!/sk-ant-/.test(text));
  assert(!/service_role|SUPABASE_SERVICE/i.test(text));
} });

Deno.test({ name: "SYS-07 performance baseline: the auth check answers quickly", ignore, async fn() {
  const times: number[] = [];
  for (let i = 0; i < 5; i++) {
    const t = performance.now();
    const res = await fn("concepts", { method: "POST", body: "{}" });
    await res.body?.cancel();
    times.push(performance.now() - t);
  }
  times.sort((a, b) => a - b);
  const median = times[2];
  console.log(`concepts 401 round trip ms: ${times.map((t) => t.toFixed(0)).join(", ")} (median ${median.toFixed(0)})`);
  // Generous bound: this is network + cold start, not the AI. Story-generation targets (10 s / 20 s)
  // need a logged-in test account; see the test plan.
  assert(median < 3000, `median ${median} ms`);
} });
