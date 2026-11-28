-- 011_voice_prefs.sql
--   * each player chooses which voice clips he hears: voice_off lists the clips he turned off
--     (new clips added later are on for everyone by default)
-- Safe to run more than once. Until it runs, the app keeps the choice on the phone only.

alter table public.profiles add column if not exists voice_off text[] not null default '{}';

create or replace function public.set_voice_off(p_files text[])
returns void language plpgsql security definer set search_path to '' as $function$
begin
  if not public.is_member() then raise exception 'not_member' using errcode = '42501'; end if;
  if coalesce(array_length(p_files, 1), 0) > 500 then raise exception 'invalid_count'; end if;
  update public.profiles set voice_off = coalesce(p_files, '{}') where id = auth.uid();
end $function$;
revoke execute on function public.set_voice_off(text[]) from public, anon;
grant  execute on function public.set_voice_off(text[]) to authenticated;
