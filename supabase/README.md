# Story Pill on Supabase

The live backend: login, the database, and the story-writing functions.
Project: **Story Pills** (`lzwtalryptwqltujohzf`).

```
iPhone app ──(Supabase Swift SDK)──▶ Supabase Auth          (sign up / log in)
                                  ├─▶ Database (RLS)        (Library: read your own stories)
                                  └─▶ Edge Functions ──▶ Claude API
                                       concepts, chapters   (holds ANTHROPIC_API_KEY)
```

## What's here

| Path | What it is |
| --- | --- |
| `migrations/` | Database tables (`stories`, `chapters`, `ai_usage`) and security rules. |
| `functions/concepts/` | Writes a story idea (title, summary, opening). Needs a logged-in user. |
| `functions/chapters/` | Writes the next chapter, reads the story so far from the database, and saves the chapter before returning it. |
| `functions/_shared/storyteller.ts` | The only file that calls Claude: prompts, model, output format. |

**Security:** the app can only *read* (and delete) the signed-in user's own rows. All writes
go through the functions, which check the user's login first. The Claude key exists only as a
Supabase secret.

## Common tasks

Install the CLI once: `brew install supabase/tap/supabase`, then `supabase login` and
`supabase link --project-ref lzwtalryptwqltujohzf`.

| Task | Command |
| --- | --- |
| Deploy function changes | `supabase functions deploy concepts chapters --no-verify-jwt` |
| Apply a new migration | add a file to `migrations/`, then `supabase db push --remote` |
| Change model / settings | `supabase secrets set STORY_MODEL=claude-haiku-5-5 WORDS_PER_CHAPTER=800` |
| Replace the Claude key | `supabase secrets set ANTHROPIC_API_KEY=sk-ant-...` |
| See function logs | Dashboard → Edge Functions → pick a function → Logs |
| See AI cost | Dashboard → Table Editor → `ai_usage` (tokens per request) |

`--no-verify-jwt` is intentional: the functions check the login themselves
(`requireUser` in `functions/_shared/http.ts`), which works with Supabase's newer key types.

## Email confirmation

By default Supabase emails a confirmation link on sign-up, and the user must click it before
logging in. The built-in email sender only allows a few emails per hour. For class testing you
can turn it off: Dashboard → Authentication → Sign In / Providers → Email → **Confirm email**.
For real users, keep it on and add your own SMTP provider under Authentication → Emails.
