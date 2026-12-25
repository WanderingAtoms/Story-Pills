-- Automatic first check of reported content.
--
-- A new report wakes the `check-reports` Edge Function, which asks Claude for a verdict:
--   violates -> hidden from everyone, waiting for a person to remove or restore it
--   unsure   -> the same, marked for a decision
--   ok       -> stays up and the report is closed
-- The checker only ever hides. Deleting content stays with a person (resolve_report).

create extension if not exists pg_net;
create extension if not exists pg_cron;

-- ---------- hidden content ----------
-- Hidden content is still visible to its author, and can be restored.
alter table public.community_stories add column hidden_at timestamptz;
alter table public.story_comments    add column hidden_at timestamptz;

alter policy "Readers read community stories"
  on public.community_stories
  using (
    (hidden_at is null or user_id = (select auth.uid()))
    and not private.is_blocked(user_id)
    and not private.reported_story(story_id)
  );

alter policy "Readers see comments on visible stories"
  on public.story_comments
  using (
    (
      exists (select 1 from public.community_stories c where c.story_id = story_comments.story_id)
      or exists (select 1 from public.stories s where s.id = story_comments.story_id and s.user_id = auth.uid())
    )
    and (hidden_at is null or user_id = (select auth.uid()))
    and not private.is_blocked(user_id)
    and not private.reported_comment(id)
  );

-- ---------- report states ----------
-- open: not checked yet · hidden: the checker hid it · review: needs a person's decision
-- removed / dismissed: finished
alter table public.content_reports
  drop constraint content_reports_status_check,
  add constraint content_reports_status_check
    check (status in ('open', 'hidden', 'review', 'removed', 'dismissed')),
  add column decided_by   text check (decided_by in ('ai', 'person')),
  add column check_reason text,
  add column checked_at   timestamptz,
  add column claimed_at   timestamptz,
  add column attempts     int not null default 0,
  add column alerted_at   timestamptz;

-- Once a person has decided something is fine, further reports of it don't reopen it.
create function private.close_settled_report()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.content_reports r
     where r.kind = new.kind and r.story_id = new.story_id
       and r.comment_id is not distinct from new.comment_id
       and r.status = 'dismissed' and r.decided_by = 'person'
  ) then
    new.status := 'dismissed';
    new.decided_by := 'person';
    new.resolved_at := now();
  end if;
  return new;
end;
$$;

create trigger content_reports_close_settled
  before insert on public.content_reports
  for each row execute function private.close_settled_report();

-- ---------- used by the Edge Function (service role only) ----------
-- Hands out reports to check. A report that was handed out but never finished comes back
-- after 5 minutes; after 5 tries it goes to a person instead.
create function public.claim_reports(p_limit int default 5)
returns setof public.content_reports
language plpgsql security definer
set search_path = ''
as $$
begin
  update public.content_reports r
     set status = 'review', checked_at = now(), check_reason = 'The automatic check kept failing, so it still needs a look.'
   where r.status = 'open' and r.attempts >= 5 and r.claimed_at < now() - interval '5 minutes';

  return query
  update public.content_reports r
     set claimed_at = now(), attempts = r.attempts + 1
   where r.id in (
     select o.id from public.content_reports o
      where o.status = 'open' and o.attempts < 5
        and (o.claimed_at is null or o.claimed_at < now() - interval '5 minutes')
      order by o.created_at
      limit p_limit
      for update skip locked
   )
  returning r.*;
end;
$$;

-- Applies a verdict and returns the report's new status.
create function public.record_check(p_report_id bigint, p_verdict text, p_reason text)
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
    ) >= 3 then 'review' else 'dismissed' end;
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
  return outcome;
end;
$$;

-- ---------- a person's decision ----------
-- 'dismiss' now also restores hidden content, and undoes an earlier story takedown so its
-- author can publish it again. Works on any report, so a decision can be changed.
create or replace function public.resolve_report(p_report_id bigint, p_action text)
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
  elsif report.kind = 'story' then
    delete from public.community_removals r where r.story_id = report.story_id;
    update public.community_stories c set hidden_at = null where c.story_id = report.story_id;
  else
    update public.story_comments c set hidden_at = null where c.id = report.comment_id;
  end if;

  update public.content_reports r
     set status = outcome, decided_by = 'person', resolved_at = now()
   where r.kind = report.kind and r.story_id = report.story_id
     and r.comment_id is not distinct from report.comment_id;
  return report.kind || ' report ' || p_report_id || ': ' || outcome;
end;
$$;

-- ---------- waking the function ----------
-- A random key made here and kept in Vault, so only this database can start a check.
select vault.create_secret(
  replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  'report_checker_key',
  'Sent by the database when it calls the check-reports function'
);

create function public.is_report_checker_key(p_key text)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from vault.decrypted_secrets s
     where s.name = 'report_checker_key' and s.decrypted_secret = p_key
  );
$$;

create function private.start_report_check()
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform net.http_post(
    url := 'https://lzwtalryptwqltujohzf.supabase.co/functions/v1/check-reports',
    body := '{}'::jsonb,
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-report-checker-key', (select s.decrypted_secret from vault.decrypted_secrets s where s.name = 'report_checker_key')
    ),
    timeout_milliseconds := 5000
  );
end;
$$;

create function private.on_new_report()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.start_report_check();
  return null;
exception when others then
  -- Never lose a reader's report because the checker couldn't be reached; the job below retries.
  raise warning 'Could not start the report check: %', sqlerrm;
  return null;
end;
$$;

create trigger content_reports_start_check
  after insert on public.content_reports
  for each row when (new.status = 'open')
  execute function private.on_new_report();

-- Safety net: every 5 minutes, if a check or an email alert is still waiting.
create function private.retry_report_checks()
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.content_reports r
     where (r.status = 'open' and (r.claimed_at is null or r.claimed_at < now() - interval '5 minutes'))
        or (r.status in ('hidden', 'review') and r.alerted_at is null and r.checked_at > now() - interval '1 day')
  ) then
    perform private.start_report_check();
  end if;
end;
$$;

select cron.schedule('retry-report-checks', '*/5 * * * *', 'select private.retry_report_checks()');

-- ---------- who may call what ----------
revoke all on function public.claim_reports(int), public.record_check(bigint, text, text), public.is_report_checker_key(text)
  from public, anon, authenticated;
grant execute on function public.claim_reports(int), public.record_check(bigint, text, text), public.is_report_checker_key(text)
  to service_role;
revoke all on function private.close_settled_report(), private.start_report_check(), private.on_new_report(), private.retry_report_checks()
  from public;
