// Helpers shared by the Edge Functions: auth check, JSON replies, error mapping.
import { Anthropic, createClient, z } from "./deps.ts";
import { StoryRefusedError, type Usage } from "./storyteller.ts";

// Service-role client: bypasses Row Level Security, so every query below must
// filter by the signed-in user's id. Never send this key to the app.
// Newer projects expose secret keys as JSON in SUPABASE_SECRET_KEYS; older ones use the service role key.
function serviceKey(): string {
  const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (legacy) return legacy;
  const keys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}") as Record<string, string>;
  const key = keys.default ?? Object.values(keys)[0];
  if (!key) throw new Error("No Supabase service key is available to the function.");
  return key;
}

export const admin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  serviceKey(),
  { auth: { persistSession: false, autoRefreshToken: false } },
);

export class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

/** Returns the signed-in user, or throws 401. */
export async function requireUserRecord(req: Request) {
  const token = req.headers.get("Authorization")?.replace(/^Bearer\s+/i, "");
  if (!token) throw new HttpError(401, "Please log in.");
  const { data, error } = await admin.auth.getUser(token);
  if (error || !data.user) throw new HttpError(401, "Your session expired. Please log in again.");
  return data.user;
}

/** Returns the signed-in user's id, or throws 401. */
export async function requireUser(req: Request): Promise<string> {
  return (await requireUserRecord(req)).id;
}

/** The public name for a published story. Never falls back to the email, which is private. */
export function authorName(user: { user_metadata?: Record<string, unknown> }): string {
  const name = user.user_metadata?.name;
  const clean = typeof name === "string" ? Array.from(name.replace(/\s+/g, " ").trim()).slice(0, 60).join("").trim() : "";
  return clean || "Anonymous";
}

export async function logUsage(userId: string | null, kind: "concept" | "chapter" | "report" | "screening", usage: Usage) {
  const { error } = await admin.from("ai_usage").insert({
    user_id: userId,
    kind,
    model: usage.model,
    input_tokens: usage.inputTokens,
    output_tokens: usage.outputTokens,
  });
  if (error) console.error("Failed to log usage:", error.message);
}

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/** Wraps a handler: POST only, and turns errors into JSON the app can show. */
export function handle(fn: (req: Request) => Promise<Response>) {
  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") return json({ error: "Use POST." }, 405);
    try {
      return await fn(req);
    } catch (err) {
      if (err instanceof HttpError) return json({ error: err.message }, err.status);
      if (err instanceof z.ZodError) return json({ error: "Invalid request", details: err.issues }, 400);
      if (err instanceof SyntaxError) return json({ error: "Body must be JSON." }, 400);
      if (err instanceof StoryRefusedError) return json({ error: err.message }, 422);
      if (err instanceof Anthropic.AuthenticationError) {
        console.error("Bad ANTHROPIC_API_KEY:", err.message);
        return json({ error: "Server is misconfigured (AI key)." }, 500);
      }
      if (err instanceof Anthropic.RateLimitError) {
        return json({ error: "The storyteller is busy. Try again in a moment." }, 503);
      }
      if (err instanceof Anthropic.APIError) {
        console.error(`Claude API error ${err.status}:`, err.message);
        return json({ error: "The storyteller had a problem. Try again." }, 502);
      }
      console.error(err);
      return json({ error: "Something went wrong." }, 500);
    }
  };
}
