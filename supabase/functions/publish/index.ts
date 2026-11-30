// POST /functions/v1/publish
//
// { storyId, publish: true }   share a completed story with the community
// { storyId, publish: false }  take it down
//
// -> { storyId, published }
import { z } from "../_shared/deps.ts";
import { admin, authorName, handle, HttpError, json, requireUserRecord } from "../_shared/http.ts";

const Body = z.object({ storyId: z.string().uuid(), publish: z.boolean() });

Deno.serve(handle(async (req) => {
  const user = await requireUserRecord(req);
  const { storyId, publish } = Body.parse(await req.json());

  const { data: story, error } = await admin
    .from("stories")
    .select("id, title, description, opening, motif, length_name, total_chapters, journey, status")
    .eq("id", storyId)
    .eq("user_id", user.id)
    .maybeSingle();
  if (error) throw error;
  if (!story) throw new HttpError(404, "Story not found.");

  if (!publish) {
    const removed = await admin.from("community_stories").delete().eq("story_id", storyId).eq("user_id", user.id);
    if (removed.error) throw removed.error;
    return json({ storyId, published: false });
  }

  if (story.status !== "completed") throw new HttpError(409, "Finish the story before publishing it.");

  // Publishing twice is harmless: the first row (and its date) stays.
  const saved = await admin.from("community_stories").upsert({
    story_id: story.id,
    user_id: user.id,
    author_name: authorName(user),
    title: story.title,
    description: story.description,
    opening: story.opening,
    motif: story.motif,
    length_name: story.length_name,
    total_chapters: story.total_chapters,
    genres: story.journey,
  }, { onConflict: "story_id", ignoreDuplicates: true });
  if (saved.error) throw saved.error;

  return json({ storyId, published: true });
}));
