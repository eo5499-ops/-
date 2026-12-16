-- V1.6 growth + V1.7 nickname authentication.
-- Execute as project owner, while nobody is playing. No existing records are deleted.
begin;
lock table rex_private.players in share row exclusive mode;
lock table rex_private.runs in share row exclusive mode;
insert into rex_private.catalog(id,slot,price) values
('dye_blue','dye',120),('dye_pink','dye',150),('dye_purple','dye',180),('dye_gold','dye',220),('dye_black','dye',250)
on conflict(id) do nothing;
alter table rex_private.players add column if not exists xp bigint not null default 0;
alter table rex_private.players add column if not exists stats jsonb not null default '{"power":0,"speed":0,"resist":0,"recovery":0,"skill":0}';
update rex_private.players p set xp=coalesce((select sum(r.score/10) from rex_private.runs r where r.player_id=p.id and r.finished_at is not null and not r.cancelled),0);
create or replace function rex_private.growth_level(p_xp bigint)
returns integer language sql immutable set search_path='' as $$ select least(21,1+greatest(0,p_xp)/500)::integer $$;
create or replace function rex_private.growth_credit()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if old.finished_at is null and new.finished_at is not null and not new.cancelled then
  update rex_private.players set xp=xp+greatest(0,coalesce(new.score,0))/10 where id=new.player_id;
 end if;
 return new;
end $$;
drop trigger if exists rex_growth_credit on rex_private.runs;
create trigger rex_growth_credit after update of finished_at on rex_private.runs for each row execute function rex_private.growth_credit();
create or replace function rex_private.profile_json(p_uid uuid)
returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('id',p.id,'nickname',p.nickname,'points',p.points,'best',p.best,'plays',p.plays,'owned',p.owned,'equipped',p.equipped,'is_admin',exists(select 1 from rex_private.admins a where a.id=p.id),'xp',p.xp,'stats',p.stats)
 from rex_private.players p where p.id=p_uid;
$$;
create or replace function public.rex_stat(p_stat text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); p rex_private.players%rowtype; spent integer; current_value integer;
begin
 if u is null then raise exception 'Login required'; end if;
 if p_stat is null or p_stat not in ('power','speed','resist','recovery','skill') then raise exception 'Unknown stat'; end if;
 perform public.rex_profile();
 select * into p from rex_private.players where id=u for update;
 if exists(select 1 from rex_private.runs where player_id=u and finished_at is null and not cancelled) then raise exception 'Finish current run first'; end if;
 select coalesce(sum((p.stats->>k)::integer),0) into spent from unnest(array['power','speed','resist','recovery','skill']) as a(k);
 current_value:=coalesce((p.stats->>p_stat)::integer,0);
 if spent >= (rex_private.growth_level(p.xp)-1)*3 then raise exception 'Not enough stat points'; end if;
 if current_value>=12 then raise exception 'Stat maxed'; end if;
 update rex_private.players set stats=jsonb_set(stats,array[p_stat],to_jsonb(current_value+1),true) where id=u;
 return rex_private.profile_json(u);
end $$;
revoke all on function rex_private.growth_level(bigint), rex_private.growth_credit(), rex_private.profile_json(uuid), public.rex_stat(text) from public,anon,authenticated;
grant execute on function public.rex_stat(text) to authenticated;

-- Abort rather than renaming existing accounts if duplicate nicknames exist.
create unique index if not exists rex_nickname_unique
on rex_private.players (lower(btrim(nickname)));

create table if not exists rex_private.auth_limits (
  bucket text primary key,
  window_at timestamptz not null,
  attempts integer not null
);
alter table rex_private.auth_limits enable row level security;
revoke all on rex_private.auth_limits from public,anon,authenticated;

-- Only the Edge Function's server role may call these functions.
create or replace function public.rex_auth_gate(p_nick text,p_mode text)
returns boolean language plpgsql security definer set search_path='' as $$
declare k text; n integer; now_at timestamptz:=clock_timestamp(); lim integer;
begin
 if p_mode not in ('login','signup') or p_nick is null or
 char_length(p_nick) not between 2 and 20 then return false; end if;
 -- Global cap bounds distributed abuse, then per-name cap. No user-controlled IP trust.
 foreach k in array array['global:'||p_mode,'nick:'||p_mode||':'||lower(btrim(p_nick))] loop
   lim:=case when k like 'global:%' then
     case when p_mode='signup' then 15 else 150 end
     else case when p_mode='signup' then 3 else 8 end end;
   insert into rex_private.auth_limits(bucket,window_at,attempts)
   values(k,now_at,1)
   on conflict(bucket) do update set
     attempts=case when rex_private.auth_limits.window_at<now_at-interval '5 minutes'
       then 1 else least(rex_private.auth_limits.attempts+1,100000) end,
     window_at=case when rex_private.auth_limits.window_at<now_at-interval '5 minutes'
       then now_at else rex_private.auth_limits.window_at end
   returning attempts into n;
   if n>lim then return false; end if;
 end loop;
 delete from rex_private.auth_limits where window_at<now_at-interval '1 day';
 return true;
end $$;

create or replace function public.rex_auth_lookup(p_nick text)
returns uuid language sql stable security definer set search_path='' as $$
 select id from rex_private.players where lower(btrim(nickname))=lower(btrim(p_nick));
$$;

create or replace function public.rex_auth_claim(p_uid uuid,p_nick text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if p_nick is null or char_length(btrim(p_nick)) not between 2 and 20
 or p_nick ~ '[[:cntrl:]]' or lower(btrim(p_nick)) like 'rex-%' then
 raise exception 'Invalid nickname'; end if;
 insert into rex_private.players(id,nickname) values(p_uid,btrim(p_nick));
end $$;
revoke all on function public.rex_auth_gate(text,text),public.rex_auth_lookup(text),
 public.rex_auth_claim(uuid,text) from public,anon,authenticated;
grant execute on function public.rex_auth_gate(text,text),public.rex_auth_lookup(text),
 public.rex_auth_claim(uuid,text) to service_role;

commit;
notify pgrst,'reload schema';
select 'V1.7 growth and nickname DB ready' as result;
