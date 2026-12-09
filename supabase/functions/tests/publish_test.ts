// Tests for POST /functions/v1/publish, run through the real handler against the fake database.
import { assertEquals } from "jsr:@std/assert@1";
import { ALICE, BOB, call, claude, db, loadFunction, reset } from "./fake_backend.ts";

const publish = await loadFunction("publish");

function seedStory(opts: { owner?: string; status?: string } = {}) {
  const story = {
    id: crypto.randomUUID(),
    user_id: opts.owner ?? ALICE.id,
    title: "The Lighthouse",
    description: "A keeper hears a voice.",
    opening: "The lamp went dark.",
    motif: "moon",
    tags: [],
    length_name: "Short Story",
    total_chapters: 4,
    journey: ["Mystery", "Romance", "Horror", "Fantasy"],
    status: opts.status ?? "completed",
  };
  db.stories.push(story);
  return story;
}

Deno.test("BE-P01 publishing a finished story copies only public fields to the community", async () => {
  reset();
  const story = seedStory();
  const res = await call(publish, { storyId: story.id, publish: true });
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { storyId: story.id, published: true });
  assertEquals(db.community_stories.length, 1);
  const row = db.community_stories[0];
  assertEquals(row.author_name, "Alice Reader");
  assertEquals(row.genres, story.journey);
  assertEquals(row.user_id, ALICE.id);
  // Privacy: no email anywhere in the public row, and private fields (tags, status) are not copied.
  assertEquals(JSON.stringify(row).includes("@"), false);
  assertEquals("tags" in row, false);
  assertEquals("status" in row, false);
  assertEquals(claude.calls, 0, "publishing never calls the AI");
});

Deno.test("BE-P02 an author with no name is shown as Anonymous, not their email", async () => {
  reset();
  const story = seedStory({ owner: BOB.id });
  assertEquals((await call(publish, { storyId: story.id, publish: true }, { user: BOB })).status, 200);
  assertEquals(db.community_stories[0].author_name, "Anonymous");
});

Deno.test("BE-P03 an unfinished story can't be published (409)", async () => {
  reset();
  const story = seedStory({ status: "in_progress" });
  const res = await call(publish, { storyId: story.id, publish: true });
  assertEquals(res.status, 409);
  assertEquals((await res.json()).error, "Finish the story before publishing it.");
  assertEquals(db.community_stories.length, 0);
});

Deno.test("BE-P04 publishing twice keeps one row and the original date", async () => {
  reset();
  const story = seedStory();
  await call(publish, { storyId: story.id, publish: true });
  const firstDate = db.community_stories[0].published_at;
  await new Promise((r) => setTimeout(r, 5));
  assertEquals((await call(publish, { storyId: story.id, publish: true })).status, 200);
  assertEquals(db.community_stories.length, 1);
  assertEquals(db.community_stories[0].published_at, firstDate);
});

Deno.test("BE-P05 taking a story down removes it from the community", async () => {
  reset();
  const story = seedStory();
  await call(publish, { storyId: story.id, publish: true });
  const res = await call(publish, { storyId: story.id, publish: false });
  assertEquals(await res.json(), { storyId: story.id, published: false });
  assertEquals(db.community_stories.length, 0);
  // Taking down something that isn't published is harmless.
  assertEquals((await call(publish, { storyId: story.id, publish: false })).status, 200);
});

Deno.test("BE-P06 nobody can publish or take down another reader's story (security)", async () => {
  reset();
  const story = seedStory();
  assertEquals((await call(publish, { storyId: story.id, publish: true }, { user: BOB })).status, 404);
  assertEquals(db.community_stories.length, 0);
  await call(publish, { storyId: story.id, publish: true });
  assertEquals((await call(publish, { storyId: story.id, publish: false }, { user: BOB })).status, 404);
  assertEquals(db.community_stories.length, 1);
});

Deno.test("BE-P07 validation and auth", async () => {
  reset();
  const story = seedStory();
  assertEquals((await call(publish, { storyId: story.id, publish: true }, { user: null })).status, 401);
  assertEquals((await call(publish, { storyId: "abc", publish: true })).status, 400);
  assertEquals((await call(publish, { storyId: story.id, publish: "yes" })).status, 400);
  assertEquals((await call(publish, { storyId: story.id })).status, 400);
  assertEquals((await call(publish, null, { method: "GET" })).status, 405);
  assertEquals(db.community_stories.length, 0);
});
