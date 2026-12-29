-- apih_lista_registros: igual que leer registros_v limitado a los códigos pedidos, perfil por perfil.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(f jsonb) returns text language plpgsql as
$$ begin perform public.apih_lista_registros(f); return null; exception when sqlstate '22023' then return sqlerrm; end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, ve_montos, proyectos) values
 ('adm141@test.cl', 'Ada', 'admin', 'Administra', '{}', false, true, '{}'), ('cola141@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, false, '{}'),
 ('lec141@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, false, '{}'), ('pro141@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, false, '{PRJ-411}');
select pg_temp.como('adm141@test.cl');
insert into public.registros(lista, id, datos)
select 'APIH_Proyectos', 'PRJ-41' || n, 'p1.' || jsonb_build_object('id', 'PRJ-41' || n, 'titulo', 'T' || n, 'area', a, 'tipo', 'Proyecto', 'estado', 'En curso', 'presupuesto', 100, 'base', jsonb_build_object('pres', 5))::text
from (values (1, 'A'), (2, 'B')) v(n, a);
insert into public.registros(lista, id, datos) values
 ('APIH_Decisiones', 'DEC-411', 'p1.{"id":"DEC-411","ini":"PRJ-411","titulo":"uno"}'), ('APIH_Decisiones', 'DEC-412', 'p1.{"id":"DEC-412","ini":"PRJ-412","titulo":"dos"}'),
 ('APIH_Bitacora', 'BIT-411', 'p1.{"id":"BIT-411","ini":"PRJ-411","tipo":"Cambio","ts":"2026-10-01T10:00","texto":"Presupuesto: 4500; x"}');

do $$
declare u text; f jsonb := '{"listas":["APIH_Proyectos","APIH_Decisiones","APIH_Bitacora"],"ids":["PRJ-411","PRJ-412","DEC-411","DEC-412","BIT-411","no-existe"]}'; a jsonb; b jsonb;
begin
  foreach u in array array['adm141@test.cl', 'cola141@test.cl', 'lec141@test.cl', 'pro141@test.cl', 'nadie141@test.cl'] loop
    perform pg_temp.como(u);
    a := public.apih_lista_registros(f) -> 'filas';
    select coalesce(jsonb_agg(jsonb_build_object('id', id, 'lista', lista, 'registro', substr(datos, 4)::jsonb, 'puedeEditar', puede_editar, 'actualizado', actualizado) order by id collate "C"), '[]')
      into b from public.registros_v where lista in (select jsonb_array_elements_text(f -> 'listas')) and id in (select jsonb_array_elements_text(f -> 'ids'));
    perform pg_temp.ok(a = b, 'registros: ' || u || ' recibe lo mismo que lee en registros_v (' || jsonb_array_length(a) || ')');
  end loop;
end $$;
select pg_temp.como('adm141@test.cl');
select pg_temp.ok(pg_temp.falla('{"listas":["APIH_Config"],"ids":["x"]}') like '%lista no admitida' and pg_temp.falla('{}') like '%lista no admitida'
   and pg_temp.falla(jsonb_build_object('listas', '["APIH_Hitos"]'::jsonb, 'ids', (select jsonb_agg('x' || g) from generate_series(1, 201) g))) like '%200%',
  'registros: rechaza listas ajenas y más de 200 códigos');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_registros(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_registros(jsonb,text,int)', 'execute'), 'registros: la función no se ejecuta desde la pantalla todavía');
rollback;
