-- LITTLE REX V1.9.1: isolated tester accounts.
-- Run after V1.7, items-v174 and growth-v18. No player history is deleted.
begin;
create table if not exists rex_private.testers (
 id uuid primary key references rex_private.players(id) on delete cascade
);
alter table rex_private.testers enable row level security;
revoke all on rex_private.testers from public,anon,authenticated;

create or replace function rex_private.profile_json(p_uid uuid)
returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('id',p.id,'nickname',p.nickname,'points',p.points,
 'best',p.best,'plays',p.plays,'owned',p.owned,'equipped',p.equipped,
 'is_admin',exists(select 1 from rex_private.admins a where a.id=p.id),
 'is_tester',exists(select 1 from rex_private.testers t where t.id=p.id),
 'xp',p.xp,'stats',p.stats)
 from rex_private.players p where p.id=p_uid;
$$;
revoke all on function rex_private.profile_json(uuid) from public,anon,authenticated;

-- Even an older or modified client cannot settle real runs as a tester.
create or replace function rex_private.guard_tester_run()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from rex_private.testers t where t.id=new.player_id) then
  raise exception 'Tester accounts cannot create or settle ranked runs';
 end if;
 return new;
end $$;
drop trigger if exists rex_guard_tester_run on rex_private.runs;
create trigger rex_guard_tester_run before insert or update on rex_private.runs
 for each row execute function rex_private.guard_tester_run();

-- Also prevent normal point, inventory and growth mutations.
create or replace function rex_private.guard_tester_profile()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from rex_private.testers t where t.id=new.id) and
 (new.points,new.best,new.plays,new.owned,new.equipped,new.xp,new.stats)
 is distinct from (old.points,old.best,old.plays,old.owned,old.equipped,old.xp,old.stats) then
  raise exception 'Tester progression is isolated';
 end if;
 return new;
end $$;
drop trigger if exists rex_guard_tester_profile on rex_private.players;
create trigger rex_guard_tester_profile before update on rex_private.players
 for each row execute function rex_private.guard_tester_profile();
revoke all on function rex_private.guard_tester_run(),rex_private.guard_tester_profile()
 from public,anon,authenticated;

create or replace function public.rex_leaderboard()
returns table(nickname text,best integer,plays integer,equipped jsonb)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null then raise exception 'Login required'; end if;
 return query select p.nickname,p.best,p.plays,p.equipped from rex_private.players p
 where p.plays>0 and not exists(select 1 from rex_private.testers t where t.id=p.id)
 order by p.best desc,p.id limit 100;
end $$;
revoke all on function public.rex_leaderboard() from public,anon,authenticated;
grant execute on function public.rex_leaderboard() to authenticated;

-- Admin-only toggle. Grant only to a new account that has not played.
create or replace function public.rex_admin_tester(p_player uuid,p_enabled boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare p rex_private.players%rowtype;
begin
 if auth.uid() is null or not exists(select 1 from rex_private.admins a where a.id=auth.uid()) then
  raise exception 'Admin only';
 end if;
 if p_enabled is null then raise exception 'Invalid tester setting'; end if;
 select * into p from rex_private.players where id=p_player for update;
 if not found then raise exception 'Player not found'; end if;
 if p_enabled then
  if exists(select 1 from rex_private.admins a where a.id=p_player) then
   raise exception 'Create a separate non-admin account';
  end if;
  if p.plays<>0 or p.best<>0 or exists(select 1 from rex_private.runs r where r.player_id=p_player) then
   raise exception 'Create a fresh account without game history';
  end if;
  insert into rex_private.testers(id) values(p_player) on conflict do nothing;
 else
  delete from rex_private.testers where id=p_player;
 end if;
 return rex_private.profile_json(p_player);
end $$;
revoke all on function public.rex_admin_tester(uuid,boolean) from public,anon,authenticated;
grant execute on function public.rex_admin_tester(uuid,boolean) to authenticated;
commit;
notify pgrst,'reload schema';
select 'V1.9.1 tester DB ready' as result;

-- If no admin account is configured, create the dedicated account first,
-- then use the project's verified Auth UUID in SQL Editor:
-- insert into rex_private.testers(id) values ('YOUR-TESTER-AUTH-UUID') on conflict do nothing;
-- Only use an account with no game history and no admin permission.
