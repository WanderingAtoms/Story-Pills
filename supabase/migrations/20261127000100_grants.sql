-- This project doesn't auto-grant table access to API roles, so grant it explicitly.
-- Row Level Security policies still limit signed-in users to their own rows.
-- The anon role (not signed in) gets nothing. ai_usage stays service-role only.
grant select, delete on public.stories  to authenticated;
grant select         on public.chapters to authenticated;
