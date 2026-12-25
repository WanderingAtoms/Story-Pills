-- Checks new comments and newly published stories before other readers can see them.
--
-- A new post starts out hidden from everyone but its author, and goes to the same checker as
-- reports (20261225230344_report_checker.sql), as a report with the reason 'screening':
--   ok                 -> it appears for everyone, normally within seconds
--   violates / unsure  -> it stays hidden until a person decides with resolve_report()
-- If the checker can't be reached the post stays hidden and is retried, then goes to a person.

alter table public.content_reports
  drop constraint content_reports_reason_check,
  add constraint content_reports_reason_check
    check (reason in ('sexual', 'violence', 'hate', 'harassment', 'spam', 'other', 'screening'));

-- ---------- new posts start hidden ----------
create function private.hold_new_comment()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  new.hidden_at := now(); -- whatever the app sends is ignored
  return new;
end;
$$;

-- Runs after story_comments_prepare (triggers run in name order), which sets the author.
create trigger story_comments_screen_hold
  before insert on public.story_comments
  for each row execute function private.hold_new_comment();

-- Stories can't change once finished, so one that was approved before is shown at once when
-- it is published again. One still waiting for a decision stays hidden: taking it down and
-- publishing it again doesn't earn a second opinion.
create function private.hold_new_story()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  new.hidden_at := case
    when exists (
      select 1 from public.content_reports r
       where r.kind = 'story' and r.story_id = new.story_id and r.status in ('open', 'hidden', 'review')
    ) then now()
    when exists (
      select 1 from public.content_reports r
       where r.kind = 'story' and r.story_id = new.story_id and r.status = 'dismissed'
    ) then null
    else now()
  end;
  return new;
end;
$$;

create trigger community_stories_screen_hold
  before insert on public.community_stories
  for each row execute function private.hold_new_story();

-- ---------- ask the checker ----------
create function private.screen_new_comment()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  insert into public.content_reports (reported_user_id, kind, story_id, comment_id, reason, content)
  values (new.user_id, 'comment', new.story_id, new.id, 'screening', concat_ws(E'\n', 'By ' || new.author_name, new.body));
  return null;
end;
$$;

create trigger story_comments_screen
  after insert on public.story_comments
  for each row execute function private.screen_new_comment();

create function private.screen_new_story()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.content_reports r
     where r.kind = 'story' and r.story_id = new.story_id and r.status in ('open', 'hidden', 'review')
  ) then
    insert into public.content_reports (reported_user_id, kind, story_id, reason, content)
    values (new.user_id, 'story', new.story_id, 'screening',
            concat_ws(E'\n', 'By ' || new.author_name, new.title, new.description, new.opening));
  end if;
  return null;
end;
$$;

create trigger community_stories_screen
  after insert on public.community_stories
  for each row when (new.hidden_at is not null)
  execute function private.screen_new_story();

-- ---------- applying a verdict ----------
-- Changes from the earlier version: "ok" now shows a held post, and an approved comment's
-- screening row is deleted so we don't keep a second copy of every comment.
create or replace function public.record_check(p_report_id bigint, p_verdict text, p_reason text)
returns text
language plpgsql security definer
set search_path = ''
as $$
declare
  report public.content_reports;
  outcome text;
begin
  select * into report from public.content_reports r where r.id = p_report_id for update;
  if report.id is null then
    return 'gone';
  end if;
  if report.status <> 'open' then
    return report.status; -- a person, or another report of the same thing, got there first
  end if;

  if p_verdict in ('violates', 'unsure') then
    outcome := case p_verdict when 'violates' then 'hidden' else 'review' end;
    if report.kind = 'story' then
      update public.community_stories c set hidden_at = now() where c.story_id = report.story_id and c.hidden_at is null;
    else
      update public.story_comments c set hidden_at = now() where c.id = report.comment_id and c.hidden_at is null;
    end if;
  elsif p_verdict = 'ok' then
    -- Several readers disagreeing with the checker is worth a person's time.
    outcome := case when (
      select count(*) from public.content_reports r
       where r.kind = report.kind and r.story_id = report.story_id
         and r.comment_id is not distinct from report.comment_id
         and r.reason <> 'screening'
    ) >= 3 then 'review' else 'dismissed' end;

    -- Show it, unless an earlier check hid it and nobody has decided yet.
    if outcome = 'dismissed' and not exists (
      select 1 from public.content_reports r
       where r.kind = report.kind and r.story_id = report.story_id
         and r.comment_id is not distinct from report.comment_id
         and r.status in ('hidden', 'review')
    ) then
      if report.kind = 'story' then
        update public.community_stories c set hidden_at = null where c.story_id = report.story_id;
      else
        update public.story_comments c set hidden_at = null where c.id = report.comment_id;
      end if;
    end if;
  else
    raise exception 'Unknown verdict %.', p_verdict;
  end if;

  update public.content_reports r
     set status = outcome,
         decided_by = 'ai',
         check_reason = left(p_reason, 500),
         checked_at = now(),
         resolved_at = case when outcome = 'dismissed' then now() end
   where r.status = 'open' and r.kind = report.kind and r.story_id = report.story_id
     and r.comment_id is not distinct from report.comment_id;

  if outcome = 'dismissed' and report.kind = 'comment' then
    delete from public.content_reports r
     where r.kind = 'comment' and r.comment_id = report.comment_id
       and r.reason = 'screening' and r.status = 'dismissed';
  end if;
  return outcome;
end;
$$;

revoke all on function private.hold_new_comment(), private.hold_new_story(), private.screen_new_comment(), private.screen_new_story()
  from public;
