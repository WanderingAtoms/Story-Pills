-- The Edge Functions write with the service role, which this project doesn't auto-grant
-- on new tables either. Without this, saving a chapter fails with "permission denied".
grant select, insert, update, delete on public.stories  to service_role;
grant select, insert, update, delete on public.chapters to service_role;
grant select, insert                 on public.ai_usage to service_role;
grant usage, select on sequence public.ai_usage_id_seq  to service_role;
