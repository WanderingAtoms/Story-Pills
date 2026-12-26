// POST /functions/v1/check-reports
//
// Called by the database when a reader reports something or posts to the community, and every
// few minutes while anything is waiting (migrations/20261225230344_report_checker.sql and
// 20261225235816_post_filter.sql). Not for the app.
//
// Checks what is waiting with Claude, then emails a person about anything hidden.
// It never deletes content.
import { admin, handle, HttpError, json, logUsage } from "../_shared/http.ts";
import { checkReport, StoryRefusedError } from "../_shared/storyteller.ts";

interface Report {
  id: number;
  kind: "story" | "comment";
  story_id: string;
  reason: string;
  details: string | null;
  content: string;
  status: string;
  check_reason: string | null;
}

/** What was reported. A story includes its chapters, since the report only copies the opening. */
async function reportedText(report: Report): Promise<string> {
  if (report.kind === "comment") return report.content;
  const { data, error } = await admin
    .from("chapters")
    .select("number, title, paragraphs")
    .eq("story_id", report.story_id)
    .order("number");
  if (error) throw error;
  const chapters = data.map((c) => `Chapter ${c.number}: ${c.title}\n${(c.paragraphs as string[]).join("\n")}`);
  return [report.content, ...chapters].join("\n\n");
}

async function check(report: Report): Promise<string> {
  let verdict: "violates" | "unsure" | "ok";
  let reason: string;
  try {
    const result = await checkReport({
      kind: report.kind,
      reason: report.reason,
      details: report.details,
      content: await reportedText(report),
    });
    await logUsage(null, report.reason === "screening" ? "screening" : "report", result.usage);
    ({ verdict, reason } = result.check);
  } catch (err) {
    if (!(err instanceof StoryRefusedError)) throw err;
    verdict = "unsure";
    reason = "The AI declined to assess this, so it needs a person.";
  }
  const saved = await admin.rpc("record_check", { p_report_id: report.id, p_verdict: verdict, p_reason: reason });
  if (saved.error) throw saved.error;
  return saved.data as string;
}

/** Emails about everything newly hidden or waiting for a decision. Skipped until the secrets are set. */
async function sendAlerts(): Promise<number> {
  const key = Deno.env.get("RESEND_API_KEY");
  const to = Deno.env.get("REPORT_ALERT_TO");
  const from = Deno.env.get("REPORT_ALERT_FROM");
  const { data, error } = await admin
    .from("content_reports")
    .select("id, kind, story_id, reason, details, content, status, check_reason")
    .in("status", ["hidden", "review"])
    .is("alerted_at", null)
    .order("id")
    .limit(20);
  if (error) throw error;
  const reports = data as Report[];
  if (!reports.length) return 0;
  if (!key || !to || !from) {
    console.warn(`[reports] ${reports.length} waiting for a person; email alerts are not set up.`);
    return 0;
  }

  const text = reports.map((r) =>
    [
      r.reason === "screening"
        ? `Report ${r.id}: new ${r.kind}, held before other readers could see it`
        : `Report ${r.id}: ${r.kind}, reported as "${r.reason}"`,
      r.status === "hidden" ? "The checker thinks it breaks the rules." : "It needs your decision.",
      `Checker's note: ${r.check_reason ?? "none"}`,
      r.details ? `Reader's note: ${r.details}` : "",
      `What was reported:\n${r.content.slice(0, 600)}`,
      `To take it down: select public.resolve_report(${r.id}, 'remove');`,
      `To keep or restore it: select public.resolve_report(${r.id}, 'dismiss');`,
    ].filter(Boolean).join("\n")
  ).join("\n\n----------\n\n");

  const sent = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      from,
      to: [to],
      subject: reports.length === 1 ? "Story Pills: 1 report needs you" : `Story Pills: ${reports.length} reports need you`,
      text: `${text}\n\nRun the commands in Supabase, under SQL Editor.`,
    }),
  });
  if (!sent.ok) throw new Error(`Alert email failed (${sent.status}): ${await sent.text()}`);
  await sent.body?.cancel();

  const marked = await admin
    .from("content_reports")
    .update({ alerted_at: new Date().toISOString() })
    .in("id", reports.map((r) => r.id));
  if (marked.error) throw marked.error;
  return reports.length;
}

Deno.serve(handle(async (req) => {
  const allowed = await admin.rpc("is_report_checker_key", { p_key: req.headers.get("x-report-checker-key") ?? "" });
  if (allowed.error) throw allowed.error;
  if (allowed.data !== true) throw new HttpError(401, "Not allowed.");

  const claimed = await admin.rpc("claim_reports", { p_limit: 5 });
  if (claimed.error) throw claimed.error;

  const results = await Promise.all((claimed.data as Report[]).map(async (report) => {
    try {
      return { id: report.id, status: await check(report) };
    } catch (err) {
      // Left open: the database hands it out again in a few minutes.
      console.error(`[reports] check ${report.id} failed:`, err instanceof Error ? err.message : err);
      return { id: report.id, status: "retry" };
    }
  }));

  let alerted = 0;
  try {
    alerted = await sendAlerts();
  } catch (err) {
    console.error("[reports]", err instanceof Error ? err.message : err);
  }
  return json({ results, alerted });
}));
