/* Guardado sin pérdidas ni duplicados. La aplicación marca cada escritura con la cabecera x-apih-op; antes de ejecutarla:
   1) las escrituras se atienden de a una (cada comando lee lo último confirmado y no pisa a otro), y
   2) una operación ya aplicada no se aplica otra vez (respuesta perdida y reenvío).
   Ambas cosas viven en la misma transacción que el comando: si el comando falla, la operación se puede repetir. */
create table if not exists public.apih_operaciones (
  email text not null, op text not null, creada timestamptz not null default now(), primary key (email, op)
);
alter table public.apih_operaciones enable row level security;
revoke all on table public.apih_operaciones from public, anon, authenticated;

create or replace function public.apih_antes() returns void language plpgsql security definer set search_path = public as
$$ declare h text := current_setting('request.headers', true); v_op text; yo text;
begin
  if coalesce(h, '') = '' then return; end if;
  v_op := left(h::jsonb ->> 'x-apih-op', 80); yo := public.apih_email();
  if coalesce(v_op, '') = '' or coalesce(yo, '') = '' then return; end if;
  perform pg_advisory_xact_lock(hashtext('apih_escritura'));
  insert into public.apih_operaciones(email, op) values (yo, v_op) on conflict do nothing;
  if not found then raise exception 'APIH: esta operación ya se había guardado' using errcode = '23505'; end if;
  delete from public.apih_operaciones o where o.email = yo and o.creada < now() - interval '2 days';
end $$;
-- PostgREST la llama antes de cada petición, con el rol de quien pide. Sin sesión no se concede (tampoco tiene permiso sobre nada más)
revoke all on function public.apih_antes() from public, anon;
grant execute on function public.apih_antes() to authenticated;
do $$ begin if exists (select 1 from pg_roles where rolname = 'service_role') then grant execute on function public.apih_antes() to service_role; end if; end $$;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'authenticator') then
    alter role authenticator set pgrst.db_pre_request = 'public.apih_antes';
    notify pgrst, 'reload config';
  end if;
end $$;
