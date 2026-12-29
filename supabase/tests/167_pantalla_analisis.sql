-- apih_pantalla_analisis: hallazgos sobre lo que cada perfil lee.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and (id like 'cfg%');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos) values
 ('adm167@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res167@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola167@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb167@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec167@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro167@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-601,PRJ-604}');
select pg_temp.como('adm167@test.cl');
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
select 'APIH_Bitacora', 'BIT-60' || g, 'p1.' || jsonb_build_object('id', 'BIT-60' || g, 'ini', 'PRJ-60' || (1 + g % 5), 'tipo', 'Actualización', 'texto', case when g % 4 = 0 then 'Sin novedades' else 'Avance' end,
         'ts', (date '2026-10-28' - g * 3)::text || 'T10:00:00')::text from generate_series(0, 19) g;
-- algo a nombre de quienes consultan, en iniciativas que no piden
insert into public.registros(lista, id, datos) values
 ('APIH_Decisiones', 'DEC-611', 'p1.{"id":"DEC-611","ini":"PRJ-607","titulo":"d","estado":"Pendiente","solicita":"Eva","limite":"2026-10-30"}'),
 ('APIH_Cambios', 'CAM-611', 'p1.{"id":"CAM-611","ini":"PRJ-606","tipo":"Fecha","estado":"Solicitado","solicita":"Eva","creada":"2026-10-01","fAnt":"2026-10-20"}'),
 ('APIH_Compromisos', 'CMP-611', 'p1.{"id":"CMP-611","ini":"PRJ-607","texto":"mío","resp":"Beto","estado":"Abierto","limite":"2026-11-02"}'),
 ('APIH_Comites', 'COM-611', 'p1.{"id":"COM-611","nombre":"Comité","acciones":[{"id":"A1","texto":"acta","resp":"Eva","ini":"PRJ-602","estado":"Abierta","limite":"2026-10-29"}]}');
create temp table v as select public.apih_pantalla_analisis() a;
select pg_temp.ok((a ->> 'n')::int = (a ->> 'total')::int and jsonb_array_length(a -> 'filas') = least(200, (a ->> 'n')::int) and (a ->> 'total')::int > 20, 'análisis: conteos y filas coinciden') from v;
select pg_temp.ok((select sum(value::int) from v, jsonb_each_text(a -> 'porSev')) = (a ->> 'total')::int and (select sum(value::int) from v v2, jsonb_each_text(v2.a -> 'porGrupo')) = (a ->> 'total')::int,
  'análisis: los conteos por severidad y grupo suman el total') from v;
select pg_temp.ok((select bool_and((x ->> 'sev')::int >= (y ->> 'sev')::int and x ->> 'uid' = 'F' || (o - 1)) from v, jsonb_array_elements(a -> 'filas') with ordinality z(x, o)
                    left join lateral (select a -> 'filas' -> o::int y) s on true where y is not null), 'análisis: los más severos primero');
select pg_temp.ok((select count(distinct x ->> 'regla') from v, jsonb_array_elements(a -> 'filas') x
                    where x ->> 'regla' in ('Proyecto atrasado', 'Hito vencido', 'Impacto alto + Probabilidad alta', 'Sin plan de mitigación', 'Sin actualización')) = 5, 'análisis: reglas de proyectos, hitos y riesgos') from v limit 1;
select pg_temp.ok((b ->> 'n')::int < (b ->> 'total')::int and not exists (select 1 from jsonb_array_elements(b -> 'filas') x where x ->> 'grupo' <> 'Riesgos' or x ->> 'sev' <> '3') and b ->> 'total' = a ->> 'total',
  'análisis: el filtro de grupo y severidad no cambia los totales') from v, (select public.apih_pantalla_analisis('{"grupo":"Riesgos","sev":3}') b) z;
update public.registros set datos = 'p1.{"hoyFija":"2026-10-28","reglas":{"riesgos":false}}' where lista = 'APIH_Config' and id = 'cfg';
select pg_temp.ok(not (public.apih_pantalla_analisis() -> 'porGrupo') ? 'Riesgos', 'análisis: un grupo apagado en la configuración no cuenta');
select pg_temp.como('lec167@test.cl');
select pg_temp.ok((public.apih_pantalla_analisis() ->> 'total')::int < (a ->> 'total')::int, 'análisis: cada perfil solo lo suyo') from v;
select pg_temp.como('nadie167@test.cl');
select pg_temp.ok(public.apih_pantalla_analisis() = '{"filas":[],"n":0,"total":0,"porSev":{},"porGrupo":{}}', 'análisis: sin perfil, nada');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_pantalla_analisis(jsonb)', 'execute') and not has_function_privilege('anon', 'public.apih_pantalla_analisis(jsonb)', 'execute'),
  'apih_pantalla_analisis: no se ejecuta desde la pantalla todavía');
rollback;
