# Story Pill backend

A small Node.js server that writes stories with the Claude API. The iOS app calls this
server, and only the server holds the API key (README rule NFR-S1).

```
iPhone app  ──HTTP──▶  this server (holds ANTHROPIC_API_KEY)  ──▶  Claude API
```

## Setup (one time)

1. Install Node.js 20 or newer (`brew install node`).
2. Get an API key from the Claude account that should pay: sign in at
   https://platform.claude.com, add credits under **Billing**, then create a key under
   **API keys**. (A claude.ai Pro/Max subscription does not include API usage; the API is billed separately.)
3. In this folder:
   ```bash
   npm install
   cp .env.example .env
   ```
   Open `.env` and paste your key after `ANTHROPIC_API_KEY=`. `.env` is git-ignored, so
   keep it that way and never put the key in the Swift app.

## Run it

```bash
npm run dev
```

You should see `Story Pill backend running at http://localhost:3000`. Leave it running,
then run the app in the iOS Simulator from Xcode. The simulator reaches your Mac at `localhost`.

To try it without the app:

```bash
curl -X POST localhost:3000/api/concepts -H 'content-type: application/json' \
  -d '{"genre":"Mystery","topic":"a lighthouse keeper in 1920s Maine","count":1}'
```

## Endpoints

| Method | Path | Body | Returns |
| --- | --- | --- | --- |
| GET | `/health` | none | `{ ok: true }` |
| POST | `/api/concepts` | `{ genre, topic?, count? }` (no topic = Surprise Me) | `{ concepts: [{ title, description, opening, motif, tags }] }` |
| POST | `/api/chapters` | `{ concept, genre, chapterNumber, totalChapters, previousChapters: [{ title, summary, genre }] }` | `{ title, kicker, paragraphs, summary, events }` |

The server stores nothing. The app sends each earlier chapter's short `summary` back so the
story stays consistent, and the final chapter is told to wrap the story up.

## Files

- `src/server.ts`: HTTP routes, input validation, error messages.
- `src/storyteller.ts`: the only file that calls Claude (prompts, model, output schemas).
  Change the writing style or swap AI providers here (NFR-M2).

## Settings (`.env`)

| Variable | Default | Notes |
| --- | --- | --- |
| `STORY_MODEL` | `claude-haiku-5-5` | Cheapest model. `claude-sonnet-5-5` or `claude-opus-5-5` write better but cost 20 to 40 times more. |
| `STORY_EFFORT` | `medium` | `low` is faster and cheaper. |
| `WORDS_PER_CHAPTER` | `800` | Longer chapters take longer to write. |
| `PORT` | `3000` | Update `StoryAPIBaseURL` in `StoryPills/Info.plist` to match. |

Each Claude call prints its token usage in the terminal so you can track cost.

## Not done yet

- **Auth and saving:** anyone who can reach the server can use your key. That's fine on your
  own Mac. Before deploying it publicly, add Supabase auth (the plan in the main README) and
  save each chapter to the database before returning it (NFR-R2).
- **Deploying:** to use it on a real phone away from your Mac, host it (Render, Railway, Fly.io,
  or rewrite `server.ts` as a Supabase Edge Function), then put the https URL in `StoryAPIBaseURL`.
