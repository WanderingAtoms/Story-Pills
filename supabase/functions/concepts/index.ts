// POST /functions/v1/concepts  { genre, topic?, count? }  ->  { concepts: [...] }
// No topic = "Surprise Me". Nothing is saved until the reader starts the story.
import { z } from "../_shared/deps.ts";
import { handle, json, logUsage, requireUser } from "../_shared/http.ts";
import { GENRES, generateConcepts } from "../_shared/storyteller.ts";

const Body = z.object({
  genre: z.enum(GENRES),
  topic: z.string().trim().min(1).max(200).optional(), // US-04: 1 to 200 characters
  count: z.number().int().min(1).max(6).default(4),
});

Deno.serve(handle(async (req) => {
  const userId = await requireUser(req);
  const body = Body.parse(await req.json());
  const { concepts, usage } = await generateConcepts(body.genre, body.topic ?? null, body.count);
  await logUsage(userId, "concept", usage);
  return json({ concepts });
}));
