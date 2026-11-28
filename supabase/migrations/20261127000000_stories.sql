-- Story Pill database: stories, their chapters, and AI usage logs.
--
-- Security model: the app (signed in as a user) can only READ and DELETE its own rows.
-- All writes go through the Edge Functions, which check who the user is and use the
-- service role. That way a user can't forge chapters or mark a story finished.

-- ---------- stories ----------
create table public.stories (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid not null references auth.users (id) on delete cascade,
  title          text not null,
  description    text not null,
  opening        text not null,
  motif          text not null default 'moon' check (motif in ('letter', 'moon', 'door', 'map')),
  tags           text[] not null default '{}',
  length_name    text not null,
  total_chapters int  not null check (total_chapters between 1 and 20),
  -- journey[i] is the genre pill picked for chapter i + 1
  journey        text[] not null default '{}',
  status         text not null default 'in_progress' check (status in ('in_progress', 'completed')),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

create index stories_user_updated_idx on public.stories (user_id, updated_at desc);

-- ---------- chapters ----------
create table public.chapters (
  id          uuid primary key default gen_random_uuid(),
  story_id    uuid not null references public.stories (id) on delete cascade,
  user_id     uuid not null references auth.users (id) on delete cascade,
  number      int  not null check (number >= 1),
  genre       text not null,
  title       text not null,
  kicker      text not null,
  paragraphs  text[] not null,
  summary     text not null,
  events      text[] not null default '{}',
  created_at  timestamptz not null default now(),
  unique (story_id, number)
);

create index chapters_user_idx on public.chapters (user_id);

-- ---------- ai_usage (for the cost goal and the admin dashboard, US-20) ----------
create table public.ai_usage (
  id             bigint generated always as identity primary key,
  user_id        uuid references auth.users (id) on delete set null,
  kind           text not null, -- 'concept' or 'chapter'
  model          text not null,
  input_tokens   int  not null,
  output_tokens  int  not null,
  created_at     timestamptz not null default now()
);

-- ---------- Row Level Security ----------
alter table public.stories  enable row level security;
alter table public.chapters enable row level security;
alter table public.ai_usage enable row level security; -- no policies: only the service role can touch it

create policy "Users read their own stories"
  on public.stories for select to authenticated
  using ((select auth.uid()) = user_id);

create policy "Users delete their own stories"
  on public.stories for delete to authenticated
  using ((select auth.uid()) = user_id);

create policy "Users read their own chapters"
  on public.chapters for select to authenticated
  using ((select auth.uid()) = user_id);
