-- Arranque en una consulta: devuelve lo mismo que leer registros_v con los permisos de cada persona
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(sql text, m text, patron text default null) returns void language plpgsql as
$$ declare e boolean := false; msg text; begin begin execute sql; exception when others then e := true; msg := sqlerrm; end;
   if not e then raise exception 'FALLA (debía rechazarse): %', m; end if;
   if patron is not null and msg not like patron then raise exception 'FALLA (otra causa): % -> %', m, msg; end if; raise notice 'ok  % (rechazado)', m; end $$;
create or replace function pg_temp.j() returns jsonb language sql as
$$ select substr(datos, 4)::jsonb from public.registros_v where lista = 'APIH_Proyectos' and id = 'PRJ-010' $$;

insert into public.registros(lista, id, datos) values ('APIH_Proyectos','AR-1','p1.{"id":"AR-1","titulo":"x","area":"A","lider":"L"}'), ('APIH_Proyectos','AR-2','p1.{"id":"AR-2","titulo":"y","area":"B","lider":"L"}') on conflict do nothing;
insert into public.perfiles (email, rol, app_rol, areas) values ('colab-a@test.cl','editor','Colaborador','{"A"}') on conflict do nothing;
create or replace function pg_temp.igual() returns boolean language sql as
$$ select (select coalesce(jsonb_agg(jsonb_build_object('lista', lista, 'id', id, 'datos', datos, 'actualizado', actualizado, 'puede_editar', puede_editar) order by lista, id), '[]') from public.registros_v where lista in ('APIH_Proyectos','APIH_Config'))
   = (public.apih_arranque('{APIH_Proyectos,APIH_Config}') -> 'filas') $$;
begin; set local role authenticated;
select pg_temp.como('colab-a@test.cl');
select pg_temp.ok(pg_temp.igual(), 'colaborador: mismas filas y permisos que la vista');
select pg_temp.ok(not (public.apih_arranque('{APIH_Proyectos}') -> 'filas') @> '[{"id":"AR-2"}]', 'colaborador no ve otra área');
select pg_temp.como('tolosa-christian@aramark.cl');
select pg_temp.ok(pg_temp.igual(), 'Administra: mismas filas');
select pg_temp.como('nadie@test.cl');
select pg_temp.ok(coalesce(jsonb_array_length(public.apih_arranque('{APIH_Proyectos}') -> 'filas'), 0) = 0, 'sin rol no recibe filas');
rollback;
