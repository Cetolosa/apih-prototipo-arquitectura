-- Permisos reales, tal como quedan tras las migraciones en un Supabase que concede todo por omisión.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(sql text, m text, patron text) returns void language plpgsql as
$$ declare e boolean := false; msg text; begin begin execute sql; exception when others then e := true; msg := sqlerrm; end;
   if not e then raise exception 'FALLA (debía rechazarse): %', m; end if;
   if msg !~* patron then raise exception 'FALLA (motivo distinto): % → %', m, msg; end if; raise notice 'ok  %', m; end $$;

select pg_temp.ok((select coalesce(string_agg(grantee || ':' || privilege_type || ':' || table_name, ', ' order by 1), '') from information_schema.role_table_grants
  where table_schema = 'public' and table_name in ('registros', 'registros_v') and grantee in ('anon', 'authenticated', 'PUBLIC'))
  = 'authenticated:SELECT:registros_v', 'solo authenticated puede leer registros_v; nadie escribe la vista ni la tabla');
select pg_temp.ok(not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname like 'apih\_%' and has_function_privilege('anon', p.oid, 'execute')),
  'sin sesión no se ejecuta ninguna función apih_*');

begin;
insert into public.registros(lista, id, datos) values ('APIH_Proyectos', 'PRJ-990', 'p1.{"id":"PRJ-990","titulo":"Ajena","area":"Zeta","lider":"x","estado":"En curso","fase":"Ejecución","rag":"Verde"}');
insert into public.perfiles (email, rol, app_rol, areas) values ('lector-128@test.cl', 'lector', 'Invitado', '{"A"}'), ('pend-128@test.cl', 'lector', 'Invitado', '{}') on conflict (email) do nothing;
update public.perfiles set activo = false where email = 'pend-128@test.cl';
set local role authenticated;
select pg_temp.como('lector-128@test.cl');
select pg_temp.falla($$delete from public.registros_v$$, 'lector: no borra por la vista', 'permission denied');
select pg_temp.falla($$update public.registros_v set lista = 'APIH_Basura'$$, 'lector: no cambia la lista por la vista', 'permission denied');
select pg_temp.falla($$delete from public.registros$$, 'no se borra directo en la tabla', 'permission denied');
select pg_temp.falla($$update public.registros set datos = datos$$, 'no se actualiza directo en la tabla', 'permission denied');
select pg_temp.falla($$select public.apih_etapas('PRJ-990')$$, 'lector: no obtiene movimientos de una iniciativa que no ve', 'no existe');
select pg_temp.falla($$select public.apih_compuertas('PRJ-990', 'Cierre')$$, 'las compuertas son internas', 'permission denied');
select pg_temp.como('pend-128@test.cl');
select pg_temp.falla($$select public.apih_etapas('PRJ-990')$$, 'cuenta sin rol: no obtiene movimientos', 'no existe');
select pg_temp.como('tolosa-christian@aramark.cl');
select pg_temp.ok(jsonb_array_length(public.apih_etapas('PRJ-990')) > 0, 'admin: sigue obteniendo los movimientos');
select pg_temp.ok((public.apih_guardar_riesgo(null, '{"desc":"Con casilla","ini":"PRJ-990","prob":2,"imp":2,"inPres":false}'::jsonb)) is not null, 'riesgo con inPres se guarda');
select pg_temp.ok((public.apih_guardar_decision(null, jsonb_build_object('tipo', 'Mantener', 'titulo', 'Con casilla', 'ini', 'PRJ-990', 'limite', public.apih_hoy() + 10, 'inPres', true))) is not null, 'decisión con inPres se guarda');
select pg_temp.ok((public.apih_guardar_iniciativa('PRJ-990', null, '{"titulo":"Ajena","inPres":false}'::jsonb)) is not null, 'proyecto con inPres se guarda');
rollback;
