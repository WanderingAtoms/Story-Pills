// POST /functions/v1/chapters
//
// Start a story:     { genre, story: { concept, lengthName, totalChapters } }
// Next chapter:      { genre, storyId }
//
// -> { storyId, status, chapter: { number, genre, title, kicker, paragraphs, summary, events } }
//
// The story so far is read from the database, not from the app, and every chapter is
// saved before it is returned (NFR-R2).
import { z } from "../_shared/deps.ts";
import { admin, handle, HttpError, json, logUsage, requireUser } from "../_shared/http.ts";
import { GENRES, generateChapter } from "../_shared/storyteller.ts";

const Genre = z.enum(GENRES);

const Body = z.union([
  z.object({
    genre: Genre,
    story: z.object({
      concept: z.object({
        title: z.string().min(1).max(200),
        description: z.string().max(1000),
        opening: z.string().max(2000),
        motif: z.enum(["letter", "moon", "door", "map"]).default("moon"),
        tags: z.array(z.string().max(50)).max(10).default([]),
      }),
      lengthName: z.string().min(1).max(50),
      totalChapters: z.number().int().min(1).max(20),
    }),
  }),
  z.object({ genre: Genre, storyId: z.string().uuid() }),
]);

Deno.serve(handle(async (req) => {
  const userId = await requireUser(req);
  const body = Body.parse(await req.json());

  // 1. Load the story so far (or describe the new one; it is saved only after chapter 1 is written).
  let story: {
    id: string | null;
    title: string;
    description: string;
    opening: string;
    total_chapters: number;
    journey: string[];
  };
  let previous: { title: string; summary: string; genre: string }[] = [];

  if ("storyId" in body) {
    const { data, error } = await admin
      .from("stories")
      .select("id, title, description, opening, total_chapters, journey, status")
      .eq("id", body.storyId)
      .eq("user_id", userId)
      .maybeSingle();
    if (error) throw error;
    if (!data) throw new HttpError(404, "Story not found.");
    if (data.status === "completed") throw new HttpError(409, "This story has already ended.");
    story = data;

    const chapters = await admin
      .from("chapters")
      .select("title, summary, genre")
      .eq("story_id", body.storyId)
      .order("number");
    if (chapters.error) throw chapters.error;
    previous = chapters.data;
  } else {
    const { concept, totalChapters } = body.story;
    story = { id: null, ...concept, total_chapters: totalChapters, journey: [] };
  }

  const number = previous.length + 1;
  if (number > story.total_chapters) throw new HttpError(409, "This story has already ended.");

  // 2. Write the chapter.
  const { chapter, usage } = await generateChapter({
    concept: story,
    genre: body.genre,
    chapterNumber: number,
    totalChapters: story.total_chapters,
    previousChapters: previous,
  });
  await logUsage(userId, "chapter", usage);

  // 3. Save it before the reader sees it.
  const status = number >= story.total_chapters ? "completed" : "in_progress";
  const journey = [...story.journey, body.genre];
  let storyId = story.id;

  if (storyId === null && "story" in body) {
    const { concept, lengthName, totalChapters } = body.story;
    const created = await admin
      .from("stories")
      .insert({
        user_id: userId,
        title: concept.title,
        description: concept.description,
        opening: concept.opening,
        motif: concept.motif,
        tags: concept.tags,
        length_name: lengthName,
        total_chapters: totalChapters,
        journey,
        status,
      })
      .select("id")
      .single();
    if (created.error) throw created.error;
    storyId = created.data.id as string;
  }

  const saved = await admin.from("chapters").insert({
    story_id: storyId,
    user_id: userId,
    number,
    genre: body.genre,
    ...chapter,
  });
  if (saved.error) {
    // 23505 = unique violation: the same chapter was requested twice at once.
    if (saved.error.code === "23505") throw new HttpError(409, "This chapter was already written. Reopen the story.");
    throw saved.error;
  }

  if (story.id !== null) {
    const updated = await admin
      .from("stories")
      .update({ journey, status, updated_at: new Date().toISOString() })
      .eq("id", storyId);
    if (updated.error) throw updated.error;
  }

  return json({ storyId, status, chapter: { number, genre: body.genre, ...chapter } });
}));
