// Tests for POST /functions/v1/concepts, run through the real handler.
import { assertEquals } from "jsr:@std/assert@1";
import { call, claude, db, loadFunction, reset } from "./fake_backend.ts";

const concepts = await loadFunction("concepts");

Deno.test("BE-C01 returns concepts and logs AI usage for the cost goal", async () => {
  reset();
  const res = await call(concepts, { genre: "Mystery", topic: "a haunted bakery", count: 1 });
  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.concepts.length, 1);
  assertEquals(Object.keys(body.concepts[0]).sort(), ["description", "motif", "opening", "tags", "title"]);
  assertEquals(db.ai_usage.length, 1);
  assertEquals(db.ai_usage[0].kind, "concept");
  assertEquals(db.ai_usage[0].input_tokens, 100);
});

Deno.test("BE-C02 count defaults to 4", async () => {
  reset();
  const body = await (await call(concepts, { genre: "Romance" })).json();
  assertEquals(body.concepts.length, 4);
});

Deno.test("BE-C03 topic length is 1 to 200 characters after trimming (US-04)", async () => {
  reset();
  const ok200 = await call(concepts, { genre: "Humor", topic: "x".repeat(200), count: 1 });
  assertEquals(ok200.status, 200);
  const tooLong = await call(concepts, { genre: "Humor", topic: "x".repeat(201), count: 1 });
  assertEquals(tooLong.status, 400);
  const blank = await call(concepts, { genre: "Humor", topic: "    ", count: 1 });
  assertEquals(blank.status, 400);
  // Surrounding spaces don't count toward the limit and are removed before the AI sees them.
  const padded = await call(concepts, { genre: "Humor", topic: `  ${"y".repeat(200)}  `, count: 1 });
  assertEquals(padded.status, 200);
  assertEquals(claude.prompts.at(-1)!.includes(`"""${"y".repeat(200)}"""`), true);
});

Deno.test("BE-C04 rejects bad input with 400 and never calls the AI (cost)", async () => {
  reset();
  const bad = [
    { genre: "Sci-Fi" },
    { genre: "mystery" }, // case matters
    { genre: "Mystery", count: 0 },
    { genre: "Mystery", count: 7 },
    { genre: "Mystery", count: 1.5 },
    { topic: "no genre" },
  ];
  for (const body of bad) {
    const res = await call(concepts, body);
    assertEquals(res.status, 400, JSON.stringify(body));
  }
  const notJson = await call(concepts, null, { rawBody: "{not json" });
  assertEquals(notJson.status, 400);
  assertEquals((await notJson.json()).error, "Body must be JSON.");
  assertEquals(claude.calls, 0);
});

Deno.test("BE-C05 requires login: no token or a bad token is 401, and the AI is not called (NFR-S1)", async () => {
  reset();
  assertEquals((await call(concepts, { genre: "Mystery" }, { user: null })).status, 401);
  assertEquals((await call(concepts, { genre: "Mystery" }, { token: "forged" })).status, 401);
  assertEquals(claude.calls, 0);
  assertEquals(db.ai_usage.length, 0);
});

Deno.test("BE-C06 GET is not allowed", async () => {
  reset();
  assertEquals((await call(concepts, null, { method: "GET" })).status, 405);
});

Deno.test("BE-C07 AI failures map to friendly errors", async () => {
  const quiet = [console.error, console.log];
  console.error = console.log = () => {};
  try {
    const cases: [typeof claude.mode, number][] = [
      ["refusal", 422],
      ["rate_limit", 503],
      ["bad_key", 500],
      ["server_error", 502],
    ];
    for (const [mode, status] of cases) {
      reset();
      claude.mode = mode;
      const res = await call(concepts, { genre: "Mystery", count: 1 });
      assertEquals(res.status, status, mode);
      assertEquals(typeof (await res.json()).error, "string");
    }
  } finally {
    [console.error, console.log] = quiet;
  }
});
