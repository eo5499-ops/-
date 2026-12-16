-- V1.7 nickname login. Existing users, purchases and balances are preserved.
begin;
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
select 'V1.7 nickname DB ready' as result;
