// Unit tests for functions/_shared/storyteller.ts: the prompts and the Claude call.
import { assert, assertEquals, assertRejects, assertStringIncludes } from "jsr:@std/assert@1";
import { claude, reset } from "./fake_backend.ts";
import { generateChapter, generateConcepts, GENRES, StoryRefusedError } from "../_shared/storyteller.ts";

const concept = { title: "The Lighthouse", description: "A keeper hears a voice.", opening: "The lamp went dark at nine." };

Deno.test("BE-U12 GENRES matches the six pills in the app", () => {
  assertEquals([...GENRES], ["Mystery", "Romance", "Horror", "Fantasy", "Humor", "Adventure"]);
});

Deno.test("BE-U13 chapter 1 prompt pins the opening scene and says there is no history", async () => {
  reset();
  const { chapter, usage } = await generateChapter({
    concept, genre: "Mystery", chapterNumber: 1, totalChapters: 4, previousChapters: [],
  });
  const prompt = claude.prompts[0];
  assertStringIncludes(prompt, "chapter 1 must begin with these exact sentences): The lamp went dark at nine.");
  assertStringIncludes(prompt, "None yet. This is the first chapter.");
  assertStringIncludes(prompt, "Write chapter 1 of 4.");
  assertStringIncludes(prompt, "Genre pill for this chapter: Mystery.");
  assertStringIncludes(prompt, "Do not end the story yet.");
  assertEquals(chapter.paragraphs.length, 2);
  assertEquals(usage, { model: "claude-haiku-5-5", inputTokens: 100, outputTokens: 200 });
});

Deno.test("BE-U14 later chapters carry the story so far (character consistency, NFR content safety)", async () => {
  reset();
  await generateChapter({
    concept, genre: "Horror", chapterNumber: 3, totalChapters: 4,
    previousChapters: [
      { title: "Dark", summary: "Mara finds a letter.", genre: "Mystery" },
      { title: "Light", summary: "Mara meets Theo.", genre: "Romance" },
    ],
  });
  const prompt = claude.prompts[0];
  assertStringIncludes(prompt, 'Chapter 1 (Mystery) "Dark": Mara finds a letter.');
  assertStringIncludes(prompt, 'Chapter 2 (Romance) "Light": Mara meets Theo.');
  assertStringIncludes(prompt, "Genre pill for this chapter: Horror.");
});

Deno.test("BE-U15 the last chapter is told to end the story (US-10)", async () => {
  reset();
  await generateChapter({ concept, genre: "Humor", chapterNumber: 4, totalChapters: 4, previousChapters: [] });
  assertStringIncludes(claude.prompts[0], "This is the FINAL chapter");
  assert(!claude.prompts[0].includes("Do not end the story yet"));
});

Deno.test("BE-U16 system prompt enforces PG-13 and a real ending", async () => {
  reset();
  await generateChapter({ concept, genre: "Humor", chapterNumber: 1, totalChapters: 1, previousChapters: [] });
  const system = String(claude.bodies[0].system);
  assertStringIncludes(system, "PG-13");
  assertStringIncludes(system, "real, satisfying ending");
  assertEquals(claude.bodies[0].model, "claude-haiku-5-5");
  // Haiku has no server-side fallback, so the beta must not be sent.
  assertEquals(claude.bodies[0].fallbacks, undefined);
});

Deno.test("BE-U17 concepts: a typed topic is quoted; Surprise Me asks for fresh premises", async () => {
  reset();
  await generateConcepts("Fantasy", "a lighthouse keeper in 1920s Maine", 2);
  assertStringIncludes(claude.prompts[0], 'The reader typed this topic: """a lighthouse keeper in 1920s Maine"""');
  assertStringIncludes(claude.prompts[0], "Write 2 different story concepts.");
  await generateConcepts("Fantasy", null, 1);
  assertStringIncludes(claude.prompts[1], "Surprise Me");
});

Deno.test("BE-U18 concepts are trimmed to the requested count", async () => {
  reset();
  const { concepts } = await generateConcepts("Mystery", null, 3); // the fake returns 4
  assertEquals(concepts.length, 3);
});

Deno.test("BE-U19 an AI refusal becomes StoryRefusedError", async () => {
  reset();
  claude.mode = "refusal";
  await assertRejects(() => generateConcepts("Horror", "something unsafe", 1), StoryRefusedError);
});

Deno.test("BE-U20 a cut-off answer (max_tokens) is an error, not a half chapter", async () => {
  reset();
  claude.mode = "max_tokens";
  const quiet = console.log;
  console.log = () => {};
  try {
    const err = await assertRejects(() =>
      generateChapter({ concept, genre: "Mystery", chapterNumber: 1, totalChapters: 4, previousChapters: [] })
    );
    assertStringIncludes((err as Error).message, "did not finish");
  } finally {
    console.log = quiet;
  }
});
