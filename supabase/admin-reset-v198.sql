begin;
create table if not exists rex_private.password_reset_log (
 id bigint generated always as identity primary key,
 admin_id uuid not null, target_id uuid not null,
 requested_at timestamptz not null default now()
);
alter table rex_private.password_reset_log enable row level security;
revoke all on rex_private.password_reset_log from public,anon,authenticated;
create or replace function public.rex_admin_reset_authorize(p_target uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from rex_private.admins where id=u)
 or p_target is null or p_target=u
 or exists(select 1 from rex_private.admins where id=p_target)
 or not exists(select 1 from rex_private.players where id=p_target) then return false; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(u::text,0));
 if (select count(*) from rex_private.password_reset_log where admin_id=u and requested_at>now()-interval '5 minutes')>=5 then return false; end if;
 insert into rex_private.password_reset_log(admin_id,target_id) values(u,p_target);
 return true;
end $$;
revoke all on function public.rex_admin_reset_authorize(uuid) from public,anon,authenticated;
grant execute on function public.rex_admin_reset_authorize(uuid) to authenticated;
commit;
notify pgrst,'reload schema';
