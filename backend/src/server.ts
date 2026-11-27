import Anthropic from "@anthropic-ai/sdk";
import express, { type NextFunction, type Request, type Response } from "express";
import { z } from "zod";
import { GENRES, StoryRefusedError, generateChapter, generateConcepts } from "./storyteller.js";

const app = express();
app.use(express.json({ limit: "200kb" }));

const GenreSchema = z.enum(GENRES);

app.get("/health", (_req, res) => {
  res.json({ ok: true });
});

// POST /api/concepts  { genre, topic?, count? }  ->  { concepts: [...] }
// No topic = "Surprise Me".
const ConceptsBody = z.object({
  genre: GenreSchema,
  topic: z.string().trim().min(1).max(200).optional(), // US-04: 1 to 200 characters
  count: z.number().int().min(1).max(6).default(4),
});

app.post("/api/concepts", async (req, res, next) => {
  try {
    const body = ConceptsBody.parse(req.body);
    const concepts = await generateConcepts(body.genre, body.topic ?? null, body.count);
    res.json({ concepts });
  } catch (err) {
    next(err);
  }
});

// POST /api/chapters  { concept, genre, chapterNumber, totalChapters, previousChapters }  ->  chapter
const ChapterBody = z.object({
  concept: z.object({
    title: z.string().max(200),
    description: z.string().max(1000),
    opening: z.string().max(2000),
  }),
  genre: GenreSchema,
  chapterNumber: z.number().int().min(1).max(20),
  totalChapters: z.number().int().min(1).max(20),
  previousChapters: z
    .array(z.object({ title: z.string().max(200), summary: z.string().max(2000), genre: GenreSchema }))
    .max(20),
});

app.post("/api/chapters", async (req, res, next) => {
  try {
    const body = ChapterBody.parse(req.body);
    const chapter = await generateChapter(body);
    res.json(chapter);
  } catch (err) {
    next(err);
  }
});

// Turn errors into JSON the app can show.
app.use((err: unknown, _req: Request, res: Response, _next: NextFunction) => {
  if (err instanceof z.ZodError) {
    res.status(400).json({ error: "Invalid request", details: err.issues });
  } else if (err instanceof StoryRefusedError) {
    res.status(422).json({ error: err.message });
  } else if (err instanceof Anthropic.AuthenticationError) {
    console.error("Bad ANTHROPIC_API_KEY:", err.message);
    res.status(500).json({ error: "Server is misconfigured (AI key)." });
  } else if (err instanceof Anthropic.RateLimitError) {
    res.status(503).json({ error: "The storyteller is busy. Try again in a moment." });
  } else if (err instanceof Anthropic.APIError) {
    console.error(`Claude API error ${err.status}:`, err.message);
    res.status(502).json({ error: "The storyteller had a problem. Try again." });
  } else {
    console.error(err);
    res.status(500).json({ error: "Something went wrong." });
  }
});

const port = Number(process.env.PORT ?? 3000);
app.listen(port, () => {
  console.log(`Story Pill backend running at http://localhost:${port}`);
});
