-- LITTLE REX V1.16.0: authoritative, account-scoped weapon inventory.
-- Apply after upgrade-v17.sql and tester-v191.sql. Existing records are preserved.
begin;
create schema if not exists rex_forge_api;
revoke all on schema rex_forge_api from public,anon,authenticated;
grant usage on schema rex_forge_api to authenticated;

create table if not exists rex_private.forge (
 player_id uuid primary key references rex_private.players(id) on delete cascade,
 ore integer not null default 0 check (ore between 0 and 999999),
 cores integer not null default 0 check (cores between 0 and 99999),
 levels jsonb not null default '{"fang":0}',
 equipped text not null default 'fang' check (equipped in ('fang','horn','core')),
 revision integer not null default 0,
 imported boolean not null default false,
 updated_at timestamptz not null default now()
);
create table if not exists rex_private.forge_requests (
 player_id uuid not null references rex_private.players(id) on delete cascade,
 request_id uuid not null,
 input jsonb not null,
 result jsonb not null,
 created_at timestamptz not null default now(),
 primary key(player_id,request_id)
);
create table if not exists rex_private.forge_claims (
 run_id uuid primary key references rex_private.runs(id) on delete cascade,
 player_id uuid not null references rex_private.players(id) on delete cascade,
 ore integer not null,
 cores integer not null,
 created_at timestamptz not null default now()
);
alter table rex_private.forge enable row level security;
alter table rex_private.forge_requests enable row level security;
alter table rex_private.forge_claims enable row level security;
revoke all on rex_private.forge, rex_private.forge_requests, rex_private.forge_claims from public, anon, authenticated;

create or replace function rex_private.forge_json(p_uid uuid)
returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('ore',f.ore,'cores',f.cores,'levels',f.levels,
 'equipped',f.equipped,'revision',f.revision,'import_open',not f.imported and f.revision=0)
 from rex_private.forge f where f.player_id=p_uid;
$$;

create or replace function rex_forge_api.dispatch(
 p_action text default 'status', p_request uuid default null,
 p_weapon text default null, p_revision integer default null,
 p_local jsonb default null, p_run uuid default null,
 p_ore integer default null, p_cores integer default null
)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 u uuid:=auth.uid(); f rex_private.forge%rowtype;
 old_request rex_private.forge_requests%rowtype;
 run_record rex_private.runs%rowtype;
 request_input jsonb; result_json jsonb; result_message text;
 next_levels jsonb; item text; current_level integer; next_level integer;
 ore_cost integer; core_cost integer; chance integer; won boolean;
 import_ore integer; import_cores integer; import_equipped text;
 rates integer[]:=array[100,95,90,80,70,60,45,30,20,10];
begin
 if u is null then raise exception 'Login required'; end if;
 if p_action is null or p_action not in ('status','import','craft','equip','upgrade','claim') then
  raise exception 'Unknown forge action';
 end if;
 perform public.rex_profile();
 -- Same lock order as other inventory mutations, plus a per-account forge lock.
 perform 1 from rex_private.players where id=u for update;
 if exists(select 1 from rex_private.testers where id=u) then
  raise exception 'Tester progression is isolated';
 end if;
 insert into rex_private.forge(player_id) values(u) on conflict do nothing;
 select * into f from rex_private.forge where player_id=u for update;
 if p_action='status' then
  return jsonb_build_object('state',rex_private.forge_json(u));
 end if;
 if p_request is null then raise exception 'Request ID required'; end if;
 request_input:=jsonb_build_object('action',p_action,'weapon',p_weapon,
  'revision',p_revision,'local',p_local,'run',p_run,'ore',p_ore,'cores',p_cores);
 select * into old_request from rex_private.forge_requests
  where player_id=u and request_id=p_request;
 if found then
  if old_request.input is distinct from request_input then
   raise exception 'Request ID reused with different arguments';
  end if;
  -- Return the original result, but the latest inventory if another device has progressed.
  return old_request.result || jsonb_build_object('state',rex_private.forge_json(u),'replayed',true);
 end if;

 if p_action in ('craft','equip','upgrade','import') then
  if p_action<>'import' and exists(select 1 from rex_private.runs where player_id=u and finished_at is null and not cancelled) then
   raise exception 'Finish current run first';
  end if;
  if p_revision is distinct from f.revision then raise exception 'FORGE_CONFLICT'; end if;
 end if;

 if p_action='import' then
  -- One bounded legacy import per account, only before server forge progression.
  if f.imported or f.revision<>0 then raise exception 'Legacy import already closed'; end if;
  if p_local is null or jsonb_typeof(p_local)<>'object' then raise exception 'Invalid legacy inventory'; end if;
  if coalesce(p_local->>'ore','') !~ '^[0-9]{1,6}$' or
     coalesce(p_local->>'cores','') !~ '^[0-9]{1,5}$' then raise exception 'Invalid legacy materials'; end if;
  import_ore:=(p_local->>'ore')::integer; import_cores:=(p_local->>'cores')::integer;
  if jsonb_typeof(p_local->'levels') is distinct from 'object' then raise exception 'Invalid legacy levels'; end if;
  next_levels:='{"fang":0}'::jsonb;
  foreach item in array array['fang','horn','core'] loop
   if p_local->'levels' ? item then
    if (p_local->'levels'->>item) !~ '^(10|[0-9])$' then raise exception 'Invalid legacy weapon level'; end if;
    next_levels:=jsonb_set(next_levels,array[item],to_jsonb((p_local->'levels'->>item)::integer));
   end if;
  end loop;
  import_equipped:=p_local->>'equipped';
  if import_equipped is null or import_equipped not in ('fang','horn','core') or not(next_levels ? import_equipped) then
   raise exception 'Invalid legacy equipped weapon';
  end if;
  update rex_private.forge set ore=import_ore,cores=import_cores,levels=next_levels,
   equipped=import_equipped,imported=true,revision=revision+1,updated_at=now() where player_id=u;
  result_json:=jsonb_build_object('message','기존 무기 기록을 서버로 이전했어요.','imported',true);

 elsif p_action='claim' then
  if p_run is null or p_ore is null or p_cores is null or p_ore<0 or p_cores<0 then
   raise exception 'Invalid forge reward';
  end if;
  select * into run_record from rex_private.runs where id=p_run and player_id=u;
  if not found or run_record.finished_at is null or run_record.cancelled then
   raise exception 'Settled owned run required';
  end if;
  -- Preserve actual drops, bounded by the server-settled score; no repeat run credit.
  if p_ore>least(999999,greatest(0,run_record.score)/100) or
     p_cores>least(99999,(greatest(0,run_record.score)/1200)*2) then
   raise exception 'Forge reward exceeds settled run';
  end if;
  insert into rex_private.forge_claims(run_id,player_id,ore,cores)
   values(p_run,u,p_ore,p_cores) on conflict(run_id) do nothing;
  if found then
   update rex_private.forge set ore=least(999999,ore+p_ore),cores=least(99999,cores+p_cores),
    revision=revision+1,imported=true,updated_at=now() where player_id=u;
  end if;
  result_json:=jsonb_build_object('message','무기 재료 서버 저장 완료','oreAward',p_ore,'coresAward',p_cores);

 else
  if p_weapon is null or p_weapon not in ('fang','horn','core') then raise exception 'Unknown weapon'; end if;
  current_level:=(f.levels->>p_weapon)::integer;
  if p_action='craft' then
   if current_level is not null then raise exception 'Weapon already owned'; end if;
   ore_cost:=case p_weapon when 'horn' then 35 when 'core' then 55 else 0 end;
   if f.ore<ore_cost then raise exception 'Not enough forge materials'; end if;
   update rex_private.forge set ore=ore-ore_cost,levels=jsonb_set(levels,array[p_weapon],'0'::jsonb),
    equipped=p_weapon,revision=revision+1,imported=true,updated_at=now() where player_id=u;
   result_json:=jsonb_build_object('message','무기 제작 및 장착 완료');
  elsif p_action='equip' then
   if current_level is null then raise exception 'Weapon not owned'; end if;
   update rex_private.forge set equipped=p_weapon,revision=revision+1,imported=true,updated_at=now() where player_id=u;
   result_json:=jsonb_build_object('message','무기 장착 완료 · 다음 게임부터 적용');
  else
   if current_level is null then raise exception 'Weapon not owned'; end if;
   if current_level>=10 then raise exception 'Weapon maxed'; end if;
   ore_cost:=8+current_level*7;
   core_cost:=case when current_level>=5 then 1+(current_level-5)/2 else 0 end;
   if f.ore<ore_cost or f.cores<core_cost then raise exception 'Not enough forge materials'; end if;
   chance:=rates[current_level+1];
   won:=random()*100<chance;
   next_level:=current_level+case when won then 1 else 0 end;
   update rex_private.forge set ore=ore-ore_cost,cores=cores-core_cost,
    levels=jsonb_set(levels,array[p_weapon],to_jsonb(next_level)),revision=revision+1,
    imported=true,updated_at=now() where player_id=u;
   result_message:=case when won then '강화 성공! +'||next_level else '강화 실패 · +'||next_level||' 유지 · 재료 소모' end;
   result_json:=jsonb_build_object('message',result_message,'success',won,'chance',chance,'level',next_level);
  end if;
 end if;

 result_json:=result_json||jsonb_build_object('state',rex_private.forge_json(u));
 insert into rex_private.forge_requests(player_id,request_id,input,result)
  values(u,p_request,request_input,result_json);
 return result_json;
end $$;

-- Keep privileged mutation code out of the exposed API schema.
create or replace function public.rex_forge(
 p_action text default 'status', p_request uuid default null,
 p_weapon text default null, p_revision integer default null,
 p_local jsonb default null, p_run uuid default null,
 p_ore integer default null, p_cores integer default null
)
returns jsonb language sql security invoker set search_path='' as $$
 select rex_forge_api.dispatch(p_action,p_request,p_weapon,p_revision,p_local,p_run,p_ore,p_cores);
$$;
create index if not exists forge_claims_player_id_idx on rex_private.forge_claims(player_id);
revoke all on function rex_forge_api.dispatch(text,uuid,text,integer,jsonb,uuid,integer,integer) from public,anon,authenticated;
grant execute on function rex_forge_api.dispatch(text,uuid,text,integer,jsonb,uuid,integer,integer) to authenticated;
revoke all on function rex_private.forge_json(uuid) from public,anon,authenticated;
revoke all on function public.rex_forge(text,uuid,text,integer,jsonb,uuid,integer,integer) from public,anon,authenticated;
grant execute on function public.rex_forge(text,uuid,text,integer,jsonb,uuid,integer,integer) to authenticated;
commit;
notify pgrst,'reload schema';
select 'V1.16.0 weapon cloud save ready' as result;
