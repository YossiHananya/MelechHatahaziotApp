-- 012_matchday_notification.sql
--   * "match day" notification on the morning of every Barca match: who, when, which competition,
--     and the player's own guess (or a nudge if he has not guessed yet)
--   * per player: on/off (default on) and the time of day (default 08:30, Israel time)
--   * the app plays the anthem clip (config.js VOICE_POOLS.matchday) when it is open / opened that day
-- Run after 011. Safe to run more than once. Redeploy send-push after running it.

alter table public.profiles add column if not exists notify_matchday boolean not null default true;
alter table public.profiles add column if not exists matchday_time   time    not null default '08:30';

-- p_on / p_time: null = keep the current value
create or replace function public.set_matchday(p_on boolean, p_time time)
returns void language plpgsql security definer set search_path to '' as $function$
begin
  if not public.is_member() then raise exception 'not_member' using errcode = '42501'; end if;
  update public.profiles
     set notify_matchday = coalesce(p_on, notify_matchday),
         matchday_time   = coalesce(date_trunc('minute', p_time)::time, matchday_time)
   where id = auth.uid();
end $function$;
revoke execute on function public.set_matchday(boolean, time) from public, anon;
grant  execute on function public.set_matchday(boolean, time) to authenticated;

alter table public.push_log drop constraint if exists push_log_kind_check;
alter table public.push_log add constraint push_log_kind_check
  check (kind in ('guess', 'boost', 'kickoff', 'result', 'matchday'));

-- ---------- due_pushes: + match day (and competition / stage for its text) ----------
-- the return type changes again, so drop first
drop function if exists public.due_pushes();
create function public.due_pushes()
returns table(user_id uuid, match_id bigint, kind text, home_team text, away_team text,
              utc_date timestamptz, endpoint text, p256dh text, auth_key text,
              my_home int, my_away int,
              outcome text, streak int, points int, exact_points int, direction_points int,
              reg_home int, reg_away int, display_name text, last_variant text,
              competition text, stage text)
language sql stable security definer set search_path to '' as $function$
  -- reminder: no guess yet, inside the user's own reminder window
  select p.id, m.id, 'guess'::text, m.home_team, m.away_team, m.utc_date,
         s.endpoint, s.p256dh, s.auth_key, null::int, null::int,
         null::text, null::int, null::int, null::int, null::int, null::int, null::int, null::text, null::text,
         m.competition, m.stage
    from public.matches m
    join public.profiles p on p.is_approved and p.reminder_minutes is not null
    join public.push_subscriptions s on s.user_id = p.id
   where m.status in ('SCHEDULED','TIMED') and not m.voided
     and m.utc_date > now()
     and now() >= m.utc_date - make_interval(mins => p.reminder_minutes)
     and not exists (select 1 from public.guesses g where g.match_id = m.id and g.user_id = p.id)
     and not exists (select 1 from public.push_log l
                      where l.match_id = m.id and l.user_id = p.id and l.kind = 'guess')
  union all
  -- match day: kickoff is today (Israel time), the player's chosen time has passed, kickoff not yet
  select p.id, m.id, 'matchday'::text, m.home_team, m.away_team, m.utc_date,
         s.endpoint, s.p256dh, s.auth_key, g.home_goals, g.away_goals,
         null::text, null::int, null::int, null::int, null::int, null::int, null::int, p.display_name, null::text,
         m.competition, m.stage
    from public.matches m
    join public.profiles p on p.is_approved and p.notify_matchday
    join public.push_subscriptions s on s.user_id = p.id
    left join public.guesses g on g.match_id = m.id and g.user_id = p.id
   where m.status in ('SCHEDULED','TIMED') and not m.voided
     and m.utc_date > now()
     and (m.utc_date at time zone 'Asia/Jerusalem')::date = (now() at time zone 'Asia/Jerusalem')::date
     and (now() at time zone 'Asia/Jerusalem')::time >= p.matchday_time
     and not exists (select 1 from public.push_log l
                      where l.match_id = m.id and l.user_id = p.id and l.kind = 'matchday')
  union all
  -- kickoff: everyone, within 20 minutes after kickoff (covers a late sync)
  select p.id, m.id, 'kickoff'::text, m.home_team, m.away_team, m.utc_date,
         s.endpoint, s.p256dh, s.auth_key, g.home_goals, g.away_goals,
         null::text, null::int, null::int, null::int, null::int, null::int, null::int, null::text, null::text,
         m.competition, m.stage
    from public.matches m
    join public.profiles p on p.is_approved
    join public.push_subscriptions s on s.user_id = p.id
    left join public.guesses g on g.match_id = m.id and g.user_id = p.id
   where not m.voided
     and m.status not in ('POSTPONED','CANCELLED','SUSPENDED','FINISHED','AWARDED')
     and now() >= m.utc_date and now() < m.utc_date + interval '20 minutes'
     and not exists (select 1 from public.push_log l
                      where l.match_id = m.id and l.user_id = p.id and l.kind = 'kickoff')
  union all
  -- result: every player who guessed, within 6 hours after the match was settled, per his settings.
  -- "direction" is sent only from the 2nd direction-only result in a row.
  select r.* from (
    select p.id, m.id, 'result'::text, m.home_team, m.away_team, m.utc_date,
           s.endpoint, s.p256dh, s.auth_key, g.home_goals, g.away_goals,
           l.note, public.outcome_streak(p.id, m.id), l.amount, pv.exact, pv.direction,
           m.reg_home, m.reg_away, p.display_name,
           (select pl.variant from public.push_log pl
             where pl.user_id = p.id and pl.kind = 'result' and pl.variant is not null
             order by pl.created_at desc limit 1),
           m.competition, m.stage
      from public.matches m
      cross join lateral public.match_points(m.competition, m.stage) pv
      join public.points_ledger l on l.match_id = m.id and l.kind = 'guess'
      join public.profiles p on p.id = l.user_id and p.is_approved and p.notify_results
      join public.guesses g on g.match_id = m.id and g.user_id = p.id
      join public.push_subscriptions s on s.user_id = p.id
     where not m.voided
       and m.settled_at is not null and m.settled_at > now() - interval '6 hours'
       and ((l.note = 'exact' and p.notify_exact)
         or (l.note = 'miss' and p.notify_miss)
         or (l.note = 'direction' and p.notify_direction))
       and not exists (select 1 from public.push_log x
                        where x.match_id = m.id and x.user_id = p.id and x.kind = 'result')
  ) r(user_id, match_id, kind, home_team, away_team, utc_date, endpoint, p256dh, auth_key,
      my_home, my_away, outcome, streak, points, exact_points, direction_points,
      reg_home, reg_away, display_name, last_variant, competition, stage)
  where r.outcome <> 'direction' or r.streak >= 2
$function$;
revoke execute on function public.due_pushes() from public, anon, authenticated;
