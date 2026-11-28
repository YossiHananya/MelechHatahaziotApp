-- 012_lock_rls_auto_enable.sql
--   * rls_auto_enable() is the function behind the "ensure_rls" event trigger (turns RLS on for new tables).
--     The app never calls it, so players and guests must not be able to call it through the API.
--     The event trigger keeps working: event triggers don't check EXECUTE.
-- Safe to run more than once.
revoke execute on function public.rls_auto_enable() from public, anon, authenticated;
