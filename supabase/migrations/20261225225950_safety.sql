-- Account deletion, and reporting and blocking for community content.
--
-- Only adds things: app versions from before this migration keep working.
-- How to review reports: see "Reviewing reports" in supabase/README.md.

-- ---------- blocks ----------
create table public.user_blocks (
  blocker_id   uuid not null default auth.uid() references auth.users (id) on delete cascade,
  blocked_id   uuid not null references auth.users (id) on delete cascade,
  -- The name shown when they were blocked, for the "Blocked readers" list.
  blocked_name text not null default 'Reader' check (char_length(blocked_name) between 1 and 60),
  created_at   timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);

create index user_blocks_blocked_idx on public.user_blocks (blocked_id);

alter table public.user_blocks enable row level security;

create policy "Readers see who they blocked"
  on public.user_blocks for select to authenticated
  using (blocker_id = (select auth.uid()));

create policy "Readers block"
  on public.user_blocks for insert to authenticated
  with check (blocker_id = (select auth.uid()));

create policy "Readers unblock"
  on public.user_blocks for delete to authenticated
  using (blocker_id = (select auth.uid()));

grant select, insert, delete         on public.user_blocks to authenticated;
grant select, insert, update, delete on public.user_blocks to service_role;

-- ---------- reports ----------
-- Readers can't read this table; they add to it through report_content() below.
create table public.content_reports (
  id               bigint generated always as identity primary key,
  -- Kept without a name if the reporter deletes their account.
  reporter_id      uuid references auth.users (id) on delete set null,
  -- Whoever wrote the reported content. Their account's reports go when they do.
  reported_user_id uuid not null references auth.users (id) on delete cascade,
  kind             text not null check (kind in ('story', 'comment')),
  -- No foreign keys: a report outlives the content it is about.
  story_id         uuid not null,
  comment_id       bigint,
  reason           text not null check (reason in ('sexual', 'violence', 'hate', 'harassment', 'spam', 'other')),
  details          text check (char_length(details) <= 500),
  -- A copy of what was reported, in case it is deleted before anyone looks.
  content          text not null,
  status           text not null default 'open' check (status in ('open', 'removed', 'dismissed')),
  created_at       timestamptz not null default now(),
  resolved_at      timestamptz,
  check ((kind = 'comment') = (comment_id is not null))
);

create index content_reports_status_idx on public.content_reports (status, created_at);
create index content_reports_reported_user_idx on public.content_reports (reported_user_id);
-- One report per reader for each story or comment.
create unique index content_reports_story_once_idx
  on public.content_reports (reporter_id, story_id) where kind = 'story';
create unique index content_reports_comment_once_idx
  on public.content_reports (reporter_id, comment_id) where kind = 'comment';

alter table public.content_reports enable row level security; -- no policies: the app can't read it
grant select, update on public.content_reports to service_role;

-- Stories a moderator took down, so they can't be published again.
create table public.community_removals (
  story_id   uuid primary key references public.stories (id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.community_removals enable row level security; -- no policies
grant select, insert, delete on public.community_removals to service_role;

-- ---------- what a reader should not see ----------
-- In a private schema so the Data API doesn't expose them. Security definer because a
-- block hides content in both directions, and readers can't see who blocked them.
create schema if not exists private;
grant usage on schema private to authenticated;

create function private.is_blocked(other uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.user_blocks b
     where (b.blocker_id = auth.uid() and b.blocked_id = other)
        or (b.blocker_id = other and b.blocked_id = auth.uid())
  );
$$;

create function private.reported_story(story uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.content_reports r
     where r.kind = 'story' and r.reporter_id = auth.uid() and r.story_id = story
  );
$$;

create function private.reported_comment(comment bigint)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.content_reports r
     where r.kind = 'comment' and r.reporter_id = auth.uid() and r.comment_id = comment
  );
$$;

revoke all on function private.is_blocked(uuid), private.reported_story(uuid), private.reported_comment(bigint) from public;
grant execute on function private.is_blocked(uuid), private.reported_story(uuid), private.reported_comment(bigint) to authenticated;

-- Chapters, likes and comments of a community story are only visible when the story is
-- (their policies look it up through this one), so hiding the story hides those too.
alter policy "Readers read community stories"
  on public.community_stories
  using (not private.is_blocked(user_id) and not private.reported_story(story_id));

alter policy "Readers see comments on visible stories"
  on public.story_comments
  using (
    (
      exists (select 1 from public.community_stories c where c.story_id = story_comments.story_id)
      or exists (select 1 from public.stories s where s.id = story_comments.story_id and s.user_id = auth.uid())
    )
    and not private.is_blocked(user_id)
    and not private.reported_comment(id)
  );

-- When a comment is hidden, leave out its replies as well.
create or replace view public.story_social_counts with (security_invoker = true) as
select s.story_id,
       (select count(*) from public.story_likes l where l.story_id = s.story_id)::int    as like_count,
       (select count(*) from public.story_comments c
         where c.story_id = s.story_id
           and (c.parent_id is null or exists (select 1 from public.story_comments p where p.id = c.parent_id)))::int as comment_count
  from public.community_stories s;

create or replace view public.story_comments_with_likes with (security_invoker = true) as
select c.id, c.story_id, c.user_id, c.author_name, c.parent_id, c.chapter, c.genre, c.body, c.spoiler, c.created_at,
       (select count(*) from public.comment_likes l where l.comment_id = c.id)::int as like_count
  from public.story_comments c
 where c.parent_id is null or exists (select 1 from public.story_comments p where p.id = c.parent_id);

-- ---------- reporting ----------
-- p_comment_id is null when the story itself is reported. Reporting twice is harmless.
create function public.report_content(p_story_id uuid, p_reason text, p_comment_id bigint default null, p_details text default null)
returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  author uuid;
  copy text;
begin
  if me is null then
    raise exception 'Sign in to report content.';
  end if;

  if p_comment_id is null then
    select c.user_id, concat_ws(E'\n', 'By ' || c.author_name, c.title, c.description, c.opening)
      into author, copy
      from public.community_stories c
     where c.story_id = p_story_id;
  else
    select c.user_id, concat_ws(E'\n', 'By ' || c.author_name, c.body)
      into author, copy
      from public.story_comments c
     where c.id = p_comment_id
       and c.story_id = p_story_id
       and (
         exists (select 1 from public.community_stories s where s.story_id = p_story_id)
         or exists (select 1 from public.stories s where s.id = p_story_id and s.user_id = me)
       );
  end if;

  if author is null then
    raise exception 'That is no longer available.';
  end if;
  if author = me then
    raise exception 'You can''t report your own content.';
  end if;
  if (select count(*) from public.content_reports r where r.reporter_id = me and r.created_at > now() - interval '1 day') >= 50 then
    raise exception 'You have sent a lot of reports today. Please try again tomorrow.';
  end if;

  insert into public.content_reports (reporter_id, reported_user_id, kind, story_id, comment_id, reason, details, content)
  values (
    me, author, case when p_comment_id is null then 'story' else 'comment' end,
    p_story_id, p_comment_id, p_reason, nullif(left(btrim(p_details), 500), ''), copy
  )
  on conflict do nothing;
end;
$$;

revoke all on function public.report_content(uuid, text, bigint, text) from public, anon;
grant execute on function public.report_content(uuid, text, bigint, text) to authenticated;

-- ---------- moderation (run from the Supabase SQL Editor, never by the app) ----------
--   select public.resolve_report(12, 'remove');   -- take the content down
--   select public.resolve_report(12, 'dismiss');  -- leave it up
create function public.resolve_report(p_report_id bigint, p_action text)
returns text
language plpgsql security definer
set search_path = ''
as $$
declare
  report public.content_reports;
  outcome text;
begin
  outcome := case p_action when 'remove' then 'removed' when 'dismiss' then 'dismissed' end;
  if outcome is null then
    raise exception 'Use ''remove'' or ''dismiss''.';
  end if;
  select * into report from public.content_reports r where r.id = p_report_id;
  if report.id is null then
    raise exception 'There is no report %.', p_report_id;
  end if;

  if outcome = 'removed' and report.kind = 'story' then
    insert into public.community_removals (story_id)
    select s.id from public.stories s where s.id = report.story_id
    on conflict do nothing;
    delete from public.community_stories c where c.story_id = report.story_id;
  elsif outcome = 'removed' then
    delete from public.story_comments c where c.id = report.comment_id;
  end if;

  -- Everyone who reported the same thing gets the same answer.
  update public.content_reports r
     set status = outcome, resolved_at = now()
   where r.status = 'open'
     and r.kind = report.kind
     and r.story_id = report.story_id
     and r.comment_id is not distinct from report.comment_id;
  return report.kind || ' report ' || p_report_id || ': ' || outcome;
end;
$$;

revoke all on function public.resolve_report(bigint, text) from public, anon, authenticated;
grant execute on function public.resolve_report(bigint, text) to service_role;

create function public.refuse_removed_story()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.community_removals r where r.story_id = new.story_id) then
    raise exception 'This story was removed from the community and can''t be published again.';
  end if;
  return new;
end;
$$;

revoke all on function public.refuse_removed_story() from public, anon, authenticated;

create trigger community_stories_refuse_removed
  before insert on public.community_stories
  for each row execute function public.refuse_removed_story();

-- ---------- account deletion ----------
-- Deletes the signed-in user. Stories, chapters, published stories, comments, likes and
-- blocks go with them (on delete cascade). ai_usage keeps its token counts without the user.
create function public.delete_account()
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in to delete your account.';
  end if;
  delete from auth.users u where u.id = auth.uid();
end;
$$;

revoke all on function public.delete_account() from public, anon;
grant execute on function public.delete_account() to authenticated;
