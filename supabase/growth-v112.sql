-- V1.12.0: future experience only; preserve all existing XP, levels and allocated stats.
begin;
create or replace function rex_private.growth_credit()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if old.finished_at is null and new.finished_at is not null and not new.cancelled then
  update rex_private.players set xp=xp+greatest(0,coalesce(new.score,0))/25 where id=new.player_id;
 end if;
 return new;
end $$;

commit;
notify pgrst,'reload schema';
