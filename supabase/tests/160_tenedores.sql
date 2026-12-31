-- apih_tenedores_cartera: igual que sumar apih_cielo() por perfil, y lo mantenido al escribir igual a una carga completa.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

create or replace function pg_temp.pct(a numeric, b numeric) returns int language sql as
$$ select case when a + b > 0 then floor(a::float8 / (a + b) * 100 + 0.5)::int else 0 end $$;
-- Referencia: api/src/commands/tenedores.ts, camino sin resumen
create or replace function pg_temp.referencia(area text) returns jsonb language sql as
$$
with c as materialized (select public.apih_cielo() c),
x as materialized (
  select e.key id, e.value st, c -> 'hist' -> e.key h, string_to_array(substr(r.datos, 4)::jsonb ->> 'area', ',') areas,
         (select count(*) from jsonb_each_text(e.value -> 'st') q where q.value = 'on') con, (select count(*) from jsonb_each_text(e.value -> 'st') q where q.value = 'off') sin
    from c cross join lateral jsonb_each(c -> 'proy') e join public.registros_v r on r.lista = 'APIH_Proyectos' and r.id = e.key),
a as materialized (select * from x where area = '' or area = any (areas))
select jsonb_build_object(
  'n', (select count(*) from a), 'on', (select coalesce(sum(con), 0) from a), 'off', (select coalesce(sum(sin), 0) from a),
  'llenas', (select count(*) from a where (st ->> 'lleno')::boolean),
  'serie', (select jsonb_agg(pg_temp.pct((select coalesce(sum((h -> g ->> 0)::int), 0) from a), (select coalesce(sum((h -> g ->> 1)::int), 0) from a)) order by g) from generate_series(0, 7) g),
  'ayuda', jsonb_build_object('ids', coalesce((select jsonb_agg(id order by sin desc, id collate "C") from (select * from a where sin > 0 order by sin desc, id collate "C" limit 4) z), '[]'),
                              'total', (select count(*) from a where sin > 0)),
  'pct', (select pg_temp.pct(coalesce(sum(con), 0), coalesce(sum(sin), 0)) from x))
$$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; ar text; a jsonb; b jsonb; n int := 0;
begin
  foreach u in array array['adm160@test.cl', 'res160@test.cl', 'cola160@test.cl', 'colb160@test.cl', 'lec160@test.cl', 'pro160@test.cl', 'nadie160@test.cl'] loop
    perform pg_temp.como(u);
    foreach ar in array array['', 'A', 'B', 'Transversal', 'Z'] loop
      a := public.apih_tenedores_cartera(jsonb_build_object('area', ar));
      b := case when public.apih_rol() is null then '{"n":0,"on":0,"off":0,"llenas":0,"serie":[0,0,0,0,0,0,0,0],"ayuda":{"ids":[],"total":0},"pct":0}' else pg_temp.referencia(ar) end;
      if a is distinct from b then raise exception 'FALLA (%): % área %: función % · referencia %', etapa, u, ar, a, b; end if;
      n := n + 1;
    end loop;
  end loop;
  perform pg_temp.ok(n = 35, etapa || ': ' || n || ' carteras iguales a la referencia en 7 perfiles');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and (id like 'cfg%');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos) values
 ('adm160@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res160@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola160@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb160@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec160@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro160@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-601,PRJ-604}');
select pg_temp.como('adm160@test.cl');
select apih_idx.reconstruir_tenedores();
insert into public.registros(lista, id, datos)
select 'APIH_Proyectos', 'PRJ-60' || n,
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'PRJ-60' || n, 'titulo', 'Proyecto ' || n, 'area', a, 'lider', l, 'estado', e, 'fase', f, 'tipo', 'Proyecto',
                                                    'creada', c, 'avance', 30, 'finPlan', '2026-10-01'))::text
from (values (1, 'A', 'Eva', 'En curso', 'Ejecución', '2026-01-05'), (2, 'B', 'Beto', 'En curso', 'Planificación', '2026-10-01'), (3, 'A, B', 'Eva', 'En curso', 'Transición', null),
             (4, 'Transversal', 'Ada', 'En curso', 'Cierre', '2026-01-05'), (5, null, null, 'En curso', 'Ejecución', '2026-01-05'), (6, 'A', 'Eva', 'Stand By', 'Ejecución', null),
             (7, 'C', 'Beto', 'En curso', 'Ejecución', '2026-11-30')) v(n, a, l, e, f, c);
insert into public.registros(lista, id, datos)
select 'APIH_Hitos', 'HIT-60' || lpad(g::text, 3, '0'), 'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'HIT-60' || lpad(g::text, 3, '0'), 'ini', 'PRJ-60' || (1 + g % 7), 'nombre', 'H' || g,
         'fecha', (date '2026-09-01' + g)::text, 'completado', g % 3 = 0, 'fechaReal', case when g % 3 = 0 then (date '2026-09-01' + g + g % 2)::text end))::text from generate_series(1, 60) g;
insert into public.registros(lista, id, datos)
select 'APIH_Compromisos', 'CMP-60' || g, 'p1.' || jsonb_build_object('id', 'CMP-60' || g, 'ini', 'PRJ-60' || (1 + g % 4), 'texto', 'c' || g, 'limite', (date '2026-10-01' + g * 3)::text, 'estado', 'Abierto')::text
  from generate_series(1, 16) g;
insert into public.registros(lista, id, datos)
select 'APIH_Riesgos', 'RSG-60' || g, 'p1.' || jsonb_build_object('id', 'RSG-60' || g, 'ini', 'PRJ-60' || (1 + g % 5), 'desc', 'r' || g, 'prob', 1 + g % 5, 'imp', 5, 'estado', 'Abierto',
         'fRev', (date '2026-10-20' + g)::text)::text from generate_series(1, 12) g;
insert into public.registros(lista, id, datos)
select 'APIH_Bitacora', 'BIT-60' || g, 'p1.' || jsonb_build_object('id', 'BIT-60' || g, 'ini', 'PRJ-60' || (1 + g % 5), 'tipo', 'Actualización', 'texto', case when g % 4 = 0 then 'Actualización semanal: sin novedades' else 'Actualización semanal: avance' end,
         'ts', (date '2026-10-28' - g * 3)::text || 'T10:00:00')::text from generate_series(0, 19) g;
select pg_temp.ok(apih_idx.tenedores_vigente() and (select count(*) from apih_idx.tenedores) = 5, 'tenedores: el resumen se arma al escribir (5 proyectos en cartera)');
select pg_temp.comparar('al escribir');

update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"completado":true,"fechaReal":"2026-10-28"}')::text where lista = 'APIH_Hitos' and id like 'HIT-6000%';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"ini":"PRJ-603","estado":"Cumplido","fechaReal":"2026-10-28"}')::text where id = 'CMP-601';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Finalizado"}')::text where id = 'PRJ-602';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"En curso","area":"B"}')::text where id = 'PRJ-606';
delete from public.registros where lista = 'APIH_Riesgos' and id like 'RSG-601%';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-605';
select pg_temp.comparar('después de cambios');
create temp table antes on commit drop as select * from apih_idx.tenedores;
select apih_idx.reconstruir();
select pg_temp.ok(not exists ((select * from antes except all select * from apih_idx.tenedores) union all (select * from apih_idx.tenedores except all select * from antes)),
  'tenedores: lo mantenido al escribir es igual a una carga completa');

insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfgU:cola160@test.cl', 'p1.{"v":{"cfg":{"tolDesv":400}}}');
select pg_temp.ok(not apih_idx.tenedores_vigente(), 'tenedores: una tolerancia propia deja el resumen sin valor');
select pg_temp.comparar('sin resumen (cálculo completo)');
select apih_idx.reconstruir_tenedores();
select pg_temp.comparar('recalculado con tolerancia propia');
update apih_idx.tenedores_estado set hoy = date '2026-10-26';
select pg_temp.ok(not apih_idx.tenedores_vigente(), 'tenedores: un resumen de hace dos días no vale');
select pg_temp.ok(has_function_privilege('authenticated', 'public.apih_tenedores_cartera(jsonb)', 'execute')
   and not has_function_privilege('anon', 'public.apih_tenedores_cartera(jsonb)', 'execute'), 'tenedores: se ejecuta con sesión y no como anon');
rollback;
