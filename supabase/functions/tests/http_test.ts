// Unit tests for functions/_shared/http.ts: auth check, author names, JSON replies, error mapping.
import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { ALICE, BOB, tokenFor } from "./fake_backend.ts";
import { authorName, handle, HttpError, json, requireUser, requireUserRecord } from "../_shared/http.ts";
import { StoryRefusedError } from "../_shared/storyteller.ts";
import { Anthropic, z } from "../_shared/deps.ts";

const post = (headers: Record<string, string> = {}) =>
  new Request("http://functions.test/", { method: "POST", headers, body: "{}" });

// ---------- authorName (privacy: never the email) ----------

Deno.test("BE-U01 authorName collapses whitespace and trims", () => {
  assertEquals(authorName({ user_metadata: { name: "  Alice \n  Reader  " } }), "Alice Reader");
});

Deno.test("BE-U02 authorName falls back to Anonymous, never the email", () => {
  assertEquals(authorName({ user_metadata: {} }), "Anonymous");
  assertEquals(authorName({ user_metadata: { name: "   " } }), "Anonymous");
  assertEquals(authorName({ user_metadata: { name: 42 } }), "Anonymous");
  assertEquals(authorName({}), "Anonymous");
  // An email-shaped object elsewhere on the user is never used.
  assertEquals(authorName({ user_metadata: { email: "secret@example.com" } } as never), "Anonymous");
});

Deno.test("BE-U03 authorName caps at 60 characters (DB check constraint) without splitting emoji", () => {
  const long = "😀".repeat(70);
  const name = authorName({ user_metadata: { name: long } });
  assertEquals(Array.from(name).length, 60);
  assertEquals(name, "😀".repeat(60));
});

// ---------- json ----------

Deno.test("BE-U04 json sets status and content type", async () => {
  const res = json({ ok: true }, 201);
  assertEquals(res.status, 201);
  assertEquals(res.headers.get("Content-Type"), "application/json");
  assertEquals(await res.json(), { ok: true });
});

// ---------- requireUser ----------

Deno.test("BE-U05 requireUser rejects a missing Authorization header with 401", async () => {
  const err = await assertRejects(() => requireUser(post()), HttpError);
  assertEquals(err.status, 401);
  assertEquals(err.message, "Please log in.");
});

Deno.test("BE-U06 requireUser rejects an invalid token with 401", async () => {
  const err = await assertRejects(() => requireUser(post({ Authorization: "Bearer forged" })), HttpError);
  assertEquals(err.status, 401);
});

Deno.test("BE-U07 requireUser accepts a valid token (case-insensitive Bearer)", async () => {
  assertEquals(await requireUser(post({ Authorization: `bearer ${tokenFor(ALICE)}` })), ALICE.id);
  const record = await requireUserRecord(post({ Authorization: `Bearer ${tokenFor(BOB)}` }));
  assertEquals(record.id, BOB.id);
});

// ---------- handle: method check and error mapping ----------

const failWith = (err: unknown) => handle(() => Promise.reject(err));

Deno.test("BE-U08 handle rejects non-POST methods with 405", async () => {
  const res = await handle(() => Promise.resolve(json({})))(new Request("http://x/", { method: "GET" }));
  assertEquals(res.status, 405);
  assertEquals(await res.json(), { error: "Use POST." });
});

Deno.test("BE-U09 handle maps each error type to the right status", async () => {
  const headers = new Headers();
  const cases: [unknown, number, string][] = [
    [new HttpError(404, "Story not found."), 404, "Story not found."],
    [new SyntaxError("bad"), 400, "Body must be JSON."],
    [new StoryRefusedError("declined"), 422, "declined"],
    [new Anthropic.AuthenticationError(401, undefined, "bad key", headers), 500, "Server is misconfigured (AI key)."],
    [new Anthropic.RateLimitError(429, undefined, "slow", headers), 503, "The storyteller is busy. Try again in a moment."],
    [new Anthropic.InternalServerError(500, undefined, "boom", headers), 502, "The storyteller had a problem. Try again."],
    [new Error("database exploded: secret details"), 500, "Something went wrong."],
  ];
  // The handler logs unexpected errors; keep test output clean.
  const quiet = console.error;
  console.error = () => {};
  try {
    for (const [err, status, message] of cases) {
      const res = await failWith(err)(post());
      assertEquals(res.status, status, `status for ${(err as Error).constructor.name}`);
      assertEquals((await res.json()).error, message);
    }
  } finally {
    console.error = quiet;
  }
});

Deno.test("BE-U10 handle maps Zod validation errors to 400 with details", async () => {
  const zerr = z.object({ a: z.string() }).safeParse({ a: 1 }).error;
  const res = await failWith(zerr)(post());
  assertEquals(res.status, 400);
  const body = await res.json();
  assertEquals(body.error, "Invalid request");
  assertEquals(Array.isArray(body.details), true);
});

Deno.test("BE-U11 handle does not leak internal error messages (security)", async () => {
  const quiet = console.error;
  console.error = () => {};
  try {
    const res = await failWith(new Error("password=hunter2"))(post());
    const text = await res.text();
    assertEquals(text.includes("hunter2"), false);
  } finally {
    console.error = quiet;
  }
});
