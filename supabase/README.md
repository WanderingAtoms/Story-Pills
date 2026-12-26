# Story Pill on Supabase

The live backend: login, the database, and the story-writing functions.
Project: **Story Pills** (`lzwtalryptwqltujohzf`).

```
iPhone app ──(Supabase Swift SDK)──▶ Supabase Auth          (sign up / log in)
                                  ├─▶ Database (RLS)        (Library: your own stories; Community: published ones)
                                  └─▶ Edge Functions ──▶ Claude API
                                       concepts, chapters   (holds ANTHROPIC_API_KEY)
                                       publish              (no AI)
```

## What's here

| Path | What it is |
| --- | --- |
| `migrations/` | Database tables (`stories`, `chapters`, `community_stories`, `ai_usage`, `content_reports`, `user_blocks`) and security rules. |
| `functions/concepts/` | Writes a story idea (title, summary, opening). Needs a logged-in user. |
| `functions/chapters/` | Writes the next chapter, reads the story so far from the database, and saves the chapter before returning it. |
| `functions/publish/` | Publishes a completed story to the community, or takes it down. |
| `functions/check-reports/` | First check of reported content and new posts. Called by the database, not the app. |
| `functions/_shared/storyteller.ts` | The only file that calls Claude: prompts, model, output format. |

**Security:** the app can only *read* (and delete) the signed-in user's own rows, plus *read*
community stories and their chapters. `stories` itself stays private: publishing copies the public
fields into `community_stories`, with the author's profile name (never their email). All writes
go through the functions, which check the user's login first. The Claude key exists only as a
Supabase secret.

## Common tasks

Install the CLI once: `brew install supabase/tap/supabase`, then `supabase login` and
`supabase link --project-ref lzwtalryptwqltujohzf`.

| Task | Command |
| --- | --- |
| Deploy function changes | `supabase functions deploy concepts chapters publish check-reports --no-verify-jwt` |
| Apply a new migration | add a file to `migrations/`, then `supabase db push --remote` |
| Change model / settings | `supabase secrets set STORY_MODEL=claude-haiku-5-5 WORDS_PER_CHAPTER=800` |
| Replace the Claude key | `supabase secrets set ANTHROPIC_API_KEY=sk-ant-...` |
| See function logs | Dashboard → Edge Functions → pick a function → Logs |
| See AI cost | Dashboard → Table Editor → `ai_usage` (tokens per request) |

`--no-verify-jwt` is intentional: the functions check the login themselves
(`requireUser` in `functions/_shared/http.ts`), which works with Supabase's newer key types.

## Reviewing reports

Readers can report community stories and comments. The `check-reports` function has Claude look
at each one within a minute or so:

| `status` | Meaning |
| --- | --- |
| `open` | Not checked yet |
| `hidden` | Clearly broke the rules, so it was hidden from everyone but its author |
| `review` | Needs a person: the checker was unsure (also hidden), kept failing, or 3 readers disagreed with an "ok" |
| `dismissed` | It was fine and stays up |
| `removed` | A person took it down |

The checker never deletes anything. Someone should decide on `hidden` and `review` reports within
24 hours, which is what Apple expects. Dashboard → SQL Editor, with the report's `id`:

```sql
select id, kind, status, reason, check_reason, content from public.content_reports
 where status in ('open', 'hidden', 'review') order by id;

select public.resolve_report(12, 'remove');   -- take it down; a story can't be published again
select public.resolve_report(12, 'dismiss');  -- keep it, or restore it if it was hidden
```

### New posts

New comments and newly published stories go through the same check before anyone but the author
can see them, normally within seconds. They are in `content_reports` with `reason` = `screening`,
and the statuses and commands above work the same way (`dismiss` lets the post appear). Approved
comments are not kept there. An approved story isn't checked again if it is republished.

If Claude can't be reached, new posts stay hidden until a check succeeds or, after 5 tries, a
person decides. To switch the filter off:

```sql
alter table public.story_comments    disable trigger story_comments_screen_hold;
alter table public.story_comments    disable trigger story_comments_screen;
alter table public.community_stories disable trigger community_stories_screen_hold;
alter table public.community_stories disable trigger community_stories_screen;
```

**Email alerts** (optional) need a [Resend](https://resend.com) account and these secrets:
`RESEND_API_KEY`, `REPORT_ALERT_TO`, and `REPORT_ALERT_FROM` (an address on your Resend domain).

To remove a person, delete or ban them under Authentication → Users. Deleting removes their content too.

Blocks work in both directions: neither reader sees the other's stories or comments.

## Email confirmation

By default Supabase emails a confirmation link on sign-up, and the user must click it before
logging in. The built-in email sender only allows a few emails per hour. For class testing you
can turn it off: Dashboard → Authentication → Sign In / Providers → Email → **Confirm email**.
For real users, keep it on and add your own SMTP provider under Authentication → Emails.
