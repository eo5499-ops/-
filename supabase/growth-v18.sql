begin;
create or replace function rex_private.growth_level(p_xp bigint)
returns integer language sql immutable set search_path='' as $$ select least(41,1+greatest(0,p_xp)/500)::integer $$;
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
 if current_value>=24 then raise exception 'Stat maxed'; end if;
 update rex_private.players set stats=jsonb_set(stats,array[p_stat],to_jsonb(current_value+1),true) where id=u;
 return rex_private.profile_json(u);
end $$;

commit;
notify pgrst,'reload schema';