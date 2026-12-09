// Tests for POST /functions/v1/chapters, run through the real handler against the fake database.
import { assert, assertEquals, assertStringIncludes } from "jsr:@std/assert@1";
import { ALICE, BOB, call, claude, db, faults, fakeChapter, loadFunction, reset, uuid } from "./fake_backend.ts";

const chapters = await loadFunction("chapters");

const newStory = (totalChapters = 4, genre = "Mystery") => ({
  genre,
  story: {
    concept: { title: "The Lighthouse", description: "A keeper hears a voice.", opening: "The lamp went dark.", motif: "moon", tags: ["sea"] },
    lengthName: "Short Story",
    totalChapters,
  },
});

/** Starts a story as Alice and returns its id. */
async function start(totalChapters = 4): Promise<string> {
  const res = await call(chapters, newStory(totalChapters));
  assertEquals(res.status, 200);
  return (await res.json()).storyId;
}

const quietly = async (fn: () => Promise<void>) => {
  const saved = [console.error, console.log];
  console.error = console.log = () => {};
  try {
    await fn();
  } finally {
    [console.error, console.log] = saved;
  }
};

// ---------- starting a story ----------

Deno.test("BE-CH01 starting a story saves the story and chapter 1 before replying (NFR-R2)", async () => {
  reset();
  const res = await call(chapters, newStory());
  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.status, "in_progress");
  assertEquals(body.chapter.number, 1);
  assertEquals(body.chapter.genre, "Mystery");
  assertEquals(body.chapter.title, fakeChapter(1).title);

  assertEquals(db.stories.length, 1);
  const story = db.stories[0];
  assertEquals(story.id, body.storyId);
  assertEquals(story.user_id, ALICE.id);
  assertEquals(story.journey, ["Mystery"]);
  assertEquals(story.total_chapters, 4);

  assertEquals(db.chapters.length, 1);
  assertEquals(db.chapters[0].story_id, body.storyId);
  assertEquals(db.chapters[0].paragraphs, fakeChapter(1).paragraphs);
  assertEquals(db.ai_usage.length, 1);
  assertEquals(db.ai_usage[0].kind, "chapter");
});

Deno.test("BE-CH02 a one-chapter story is completed by its first chapter", async () => {
  reset();
  const body = await (await call(chapters, newStory(1))).json();
  assertEquals(body.status, "completed");
  assertEquals(db.stories[0].status, "completed");
  assertStringIncludes(claude.prompts[0], "FINAL chapter");
});

Deno.test("BE-CH03 the server ignores any user_id the client sends (can't write as someone else)", async () => {
  reset();
  const body = newStory() as Record<string, unknown>;
  body.user_id = BOB.id;
  (body.story as Record<string, unknown>).user_id = BOB.id;
  const res = await call(chapters, body);
  assertEquals(res.status, 200);
  assertEquals(db.stories[0].user_id, ALICE.id);
  assertEquals(db.chapters[0].user_id, ALICE.id);
});

// ---------- continuing ----------

Deno.test("BE-CH04 next chapter uses the saved history, appends the pill, and updates the story", async () => {
  reset();
  const id = await start();
  const res = await call(chapters, { genre: "Romance", storyId: id });
  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.chapter.number, 2);
  assertEquals(body.chapter.genre, "Romance");
  assertEquals(db.stories[0].journey, ["Mystery", "Romance"]);
  assertEquals(db.chapters.length, 2);
  // Chapter 2's prompt includes chapter 1's recap, read from the DB, not from the app.
  assertStringIncludes(claude.prompts[1], `Chapter 1 (Mystery) "${fakeChapter(1).title}": ${fakeChapter(1).summary}`);
});

Deno.test("BE-CH05 a full Short Story reaches The End and then refuses more chapters (US-10)", async () => {
  reset();
  const id = await start(4);
  const pills = ["Horror", "Fantasy", "Adventure"];
  let last: Record<string, unknown> = {};
  for (const genre of pills) {
    const res = await call(chapters, { genre, storyId: id });
    assertEquals(res.status, 200);
    last = await res.json();
  }
  assertEquals(last.status, "completed");
  assertEquals((last.chapter as { number: number }).number, 4);
  assertStringIncludes(claude.prompts[3], "FINAL chapter");
  assertEquals(db.stories[0].status, "completed");
  assertEquals(db.stories[0].journey, ["Mystery", ...pills]);

  const calls = claude.calls;
  const extra = await call(chapters, { genre: "Humor", storyId: id });
  assertEquals(extra.status, 409);
  assertEquals((await extra.json()).error, "This story has already ended.");
  assertEquals(claude.calls, calls, "no AI call (and no cost) for a finished story");
});

Deno.test("BE-CH06 a reader can't continue someone else's story (security: IDOR)", async () => {
  reset();
  const id = await start();
  const res = await call(chapters, { genre: "Humor", storyId: id }, { user: BOB });
  assertEquals(res.status, 404);
  assertEquals(db.chapters.length, 1);
  assertEquals(claude.calls, 1);
});

Deno.test("BE-CH07 an unknown story id is 404", async () => {
  reset();
  assertEquals((await call(chapters, { genre: "Humor", storyId: uuid() })).status, 404);
});

// ---------- validation and auth ----------

Deno.test("BE-CH08 rejects malformed requests with 400 before calling the AI", async () => {
  reset();
  const base = newStory();
  const bad: unknown[] = [
    { ...base, genre: "Thriller" },
    { genre: "Mystery", storyId: "not-a-uuid" },
    { genre: "Mystery", storyId: "'; drop table stories; --" },
    { genre: "Mystery" },
    { ...base, story: { ...base.story, totalChapters: 0 } },
    { ...base, story: { ...base.story, totalChapters: 21 } },
    { ...base, story: { ...base.story, totalChapters: 2.5 } },
    { ...base, story: { ...base.story, lengthName: "" } },
    { ...base, story: { ...base.story, concept: { ...base.story.concept, title: "" } } },
    { ...base, story: { ...base.story, concept: { ...base.story.concept, title: "t".repeat(201) } } },
    { ...base, story: { ...base.story, concept: { ...base.story.concept, motif: "sword" } } },
    { ...base, story: { ...base.story, concept: { ...base.story.concept, tags: Array(11).fill("x") } } },
  ];
  for (const body of bad) {
    assertEquals((await call(chapters, body)).status, 400, JSON.stringify(body).slice(0, 120));
  }
  assertEquals(claude.calls, 0);
  assertEquals(db.stories.length, 0);
});

Deno.test("BE-CH09 requires login (401) and doesn't spend AI tokens", async () => {
  reset();
  assertEquals((await call(chapters, newStory(), { user: null })).status, 401);
  assertEquals((await call(chapters, newStory(), { token: "eyJhbGciOiJub25lIn0.e30." })).status, 401);
  assertEquals(claude.calls, 0);
});

// ---------- reliability: failures must not lose or corrupt the story ----------

Deno.test("BE-CH10 if the AI fails, nothing is saved and the reader can retry (NFR reliability)", async () => {
  await quietly(async () => {
    reset();
    claude.mode = "rate_limit";
    assertEquals((await call(chapters, newStory())).status, 503);
    assertEquals(db.stories.length, 0);
    assertEquals(db.chapters.length, 0);

    claude.mode = "ok";
    const id = await start();
    claude.mode = "refusal";
    assertEquals((await call(chapters, { genre: "Horror", storyId: id })).status, 422);
    assertEquals(db.chapters.length, 1);
    assertEquals(db.stories[0].journey, ["Mystery"]);

    claude.mode = "ok";
    const retry = await call(chapters, { genre: "Horror", storyId: id });
    assertEquals(retry.status, 200);
    assertEquals((await retry.json()).chapter.number, 2);
  });
});

Deno.test("BE-CH11 two requests for the same chapter at once: the second gets 409, no duplicate", async () => {
  reset();
  const id = await start();
  // While the AI is writing chapter 2, another request (e.g. a double tap) saves chapter 2 first.
  claude.onCall = () => {
    claude.onCall = null;
    db.chapters.push({ story_id: id, user_id: ALICE.id, number: 2, genre: "Humor", ...fakeChapter(2) });
  };
  const res = await call(chapters, { genre: "Romance", storyId: id });
  assertEquals(res.status, 409);
  assertEquals((await res.json()).error, "This chapter was already written. Reopen the story.");
  assertEquals(db.chapters.filter((c) => c.number === 2).length, 1);
});

Deno.test("BE-CH12 FINDING: if saving chapter 1 fails, an empty story row is left behind", async () => {
  await quietly(async () => {
    reset();
    faults.push({ table: "chapters", method: "POST" });
    const res = await call(chapters, newStory());
    assertEquals(res.status, 500);
    // Documents current behaviour: the story row was inserted first and is not rolled back.
    // It has journey ["Mystery"] but no chapters, so it shows in the Library and can't be opened.
    assertEquals(db.stories.length, 1);
    assertEquals(db.chapters.length, 0);
    assertEquals(db.stories[0].journey, ["Mystery"]);
  });
});

Deno.test("BE-CH13 FINDING: if updating the story fails after chapter N is saved, journey falls behind", async () => {
  await quietly(async () => {
    reset();
    const id = await start();
    faults.push({ table: "stories", method: "PATCH" });
    assertEquals((await call(chapters, { genre: "Romance", storyId: id })).status, 500);
    // Chapter 2 is saved, but journey still has one entry.
    assertEquals(db.chapters.length, 2);
    assertEquals(db.stories[0].journey, ["Mystery"]);
    // The next chapter is numbered from the chapters table (3) but journey gets only its 2nd entry,
    // so chapter 3's pill is recorded where chapter 2's should be.
    const next = await (await call(chapters, { genre: "Horror", storyId: id })).json();
    assertEquals(next.chapter.number, 3);
    assertEquals(db.stories[0].journey, ["Mystery", "Horror"]);
    assert(db.chapters.length === 3);
  });
});
