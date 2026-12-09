-- Likes and comments on community stories.
--
-- Rows reference `stories` (not `community_stories`), so taking a story down and publishing
-- it again keeps its likes and comments. While a story is published any signed-in reader
-- can see, like and comment on it; once it is taken down only its author still sees them.
-- Deleting the story (or an account) removes them.

-- ---------- story likes ----------
create table public.story_likes (
  story_id   uuid not null references public.stories (id) on delete cascade,
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (story_id, user_id)
);

create index story_likes_user_idx on public.story_likes (user_id);

-- ---------- comments ----------
create table public.story_comments (
  id          bigint generated always as identity primary key,
  story_id    uuid not null references public.stories (id) on delete cascade,
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  -- Filled in by the trigger below from the commenter's profile; whatever the app sends is ignored.
  author_name text not null default 'Anonymous' check (char_length(author_name) between 1 and 60),
  parent_id   bigint references public.story_comments (id) on delete cascade,
  chapter     int  not null default 1 check (chapter between 1 and 20),
  genre       text not null default 'mystery',
  body        text not null check (char_length(btrim(body)) between 1 and 300),
  spoiler     boolean not null default false,
  created_at  timestamptz not null default now()
);

create index story_comments_story_idx on public.story_comments (story_id, id);
create index story_comments_parent_idx on public.story_comments (parent_id);
create index story_comments_user_idx on public.story_comments (user_id);

-- ---------- comment likes ----------
create table public.comment_likes (
  comment_id bigint not null references public.story_comments (id) on delete cascade,
  user_id    uuid   not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id)
);

create index comment_likes_user_idx on public.comment_likes (user_id);

-- ---------- server-set comment fields ----------
-- Sets the author and name from the signed-in user, so nobody can comment as someone else,
-- and keeps replies one level deep on the same story.
create function public.prepare_story_comment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  parent public.story_comments;
  display text;
begin
  new.user_id := auth.uid();
  if new.user_id is null then
    raise exception 'Sign in to comment.';
  end if;

  select nullif(btrim(regexp_replace(u.raw_user_meta_data ->> 'name', '\s+', ' ', 'g')), '')
    into display
    from auth.users u
   where u.id = new.user_id;
  new.author_name := left(coalesce(display, 'Anonymous'), 60);
  new.body := btrim(new.body);
  new.created_at := now();

  if new.parent_id is not null then
    select * into parent from public.story_comments c where c.id = new.parent_id;
    if parent.id is null or parent.story_id <> new.story_id then
      raise exception 'That comment is not on this story.';
    end if;
    -- Replying to a reply attaches to the thread's top comment.
    new.parent_id := coalesce(parent.parent_id, parent.id);
  end if;
  return new;
end;
$$;

create trigger story_comments_prepare
  before insert on public.story_comments
  for each row execute function public.prepare_story_comment();

-- ---------- Row Level Security ----------
alter table public.story_likes    enable row level security;
alter table public.story_comments enable row level security;
alter table public.comment_likes  enable row level security;

-- Published stories: everyone signed in. Unpublished: only the author.
create policy "Readers see likes on visible stories"
  on public.story_likes for select to authenticated
  using (
    exists (select 1 from public.community_stories c where c.story_id = story_likes.story_id)
    or exists (select 1 from public.stories s where s.id = story_likes.story_id and s.user_id = auth.uid())
  );

create policy "Readers like published stories"
  on public.story_likes for insert to authenticated
  with check (
    user_id = auth.uid()
    and exists (select 1 from public.community_stories c where c.story_id = story_likes.story_id)
  );

create policy "Readers unlike"
  on public.story_likes for delete to authenticated
  using (user_id = auth.uid());

create policy "Readers see comments on visible stories"
  on public.story_comments for select to authenticated
  using (
    exists (select 1 from public.community_stories c where c.story_id = story_comments.story_id)
    or exists (select 1 from public.stories s where s.id = story_comments.story_id and s.user_id = auth.uid())
  );

create policy "Readers comment on published stories"
  on public.story_comments for insert to authenticated
  with check (
    user_id = auth.uid()
    and exists (select 1 from public.community_stories c where c.story_id = story_comments.story_id)
  );

-- Commenters delete their own comments; authors can remove any comment on their story.
create policy "Commenters and authors delete comments"
  on public.story_comments for delete to authenticated
  using (
    user_id = auth.uid()
    or exists (select 1 from public.stories s where s.id = story_comments.story_id and s.user_id = auth.uid())
  );

-- A comment's likes are visible wherever the comment is (the subquery goes through its RLS).
create policy "Readers see likes on visible comments"
  on public.comment_likes for select to authenticated
  using (exists (select 1 from public.story_comments c where c.id = comment_likes.comment_id));

create policy "Readers like comments on published stories"
  on public.comment_likes for insert to authenticated
  with check (
    user_id = auth.uid()
    and exists (
      select 1 from public.story_comments c
      join public.community_stories s on s.story_id = c.story_id
      where c.id = comment_likes.comment_id
    )
  );

create policy "Readers unlike comments"
  on public.comment_likes for delete to authenticated
  using (user_id = auth.uid());

-- ---------- counts ----------
-- security_invoker: the views apply the reader's RLS rather than the owner's.
-- Counts cover published stories (the feed); `stories` itself only shows the reader their own.
create view public.story_social_counts with (security_invoker = true) as
select s.story_id,
       (select count(*) from public.story_likes l where l.story_id = s.story_id)::int    as like_count,
       (select count(*) from public.story_comments c where c.story_id = s.story_id)::int as comment_count
  from public.community_stories s;

create view public.story_comments_with_likes with (security_invoker = true) as
select c.id, c.story_id, c.user_id, c.author_name, c.parent_id, c.chapter, c.genre, c.body, c.spoiler, c.created_at,
       (select count(*) from public.comment_likes l where l.comment_id = c.id)::int as like_count
  from public.story_comments c;

-- ---------- grants ----------
grant select                 on public.story_social_counts        to authenticated;
grant select                 on public.story_comments_with_likes  to authenticated;
grant select, insert, delete on public.story_likes                to authenticated;
grant select, insert, delete on public.story_comments             to authenticated;
grant select, insert, delete on public.comment_likes              to authenticated;
grant select, insert, update, delete on public.story_likes, public.story_comments, public.comment_likes to service_role;
