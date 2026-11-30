-- Community feed: stories their authors chose to publish.
--
-- A separate table (rather than a flag plus a wider policy on `stories`) keeps `stories`
-- private, so the Library query still returns only the reader's own stories.
-- Deleting a story, or its author's account, also removes it from the community.
create table public.community_stories (
  story_id       uuid primary key references public.stories (id) on delete cascade,
  user_id        uuid not null references auth.users (id) on delete cascade,
  author_name    text not null check (char_length(author_name) between 1 and 60),
  title          text not null,
  description    text not null,
  opening        text not null,
  motif          text not null check (motif in ('letter', 'moon', 'door', 'map')),
  length_name    text not null,
  total_chapters int  not null,
  genres         text[] not null,
  published_at   timestamptz not null default now()
);

create index community_stories_published_idx on public.community_stories (published_at desc);
create index community_stories_user_idx on public.community_stories (user_id);
create index community_stories_genres_idx on public.community_stories using gin (genres);

alter table public.community_stories enable row level security;

-- Any signed-in reader can browse. Only the `publish` Edge Function (service role) writes.
create policy "Readers read community stories"
  on public.community_stories for select to authenticated
  using (true);

create policy "Readers read chapters of community stories"
  on public.chapters for select to authenticated
  using (exists (
    select 1 from public.community_stories c where c.story_id = chapters.story_id
  ));

grant select                         on public.community_stories to authenticated;
grant select, insert, update, delete on public.community_stories to service_role;
