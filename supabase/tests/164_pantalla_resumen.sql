-- apih_pantalla_resumen: cerrados, hitos, próximos, focos, riesgos y decisiones sobre lo que cada perfil lee.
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
 ('adm164@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res164@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola164@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb164@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec164@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro164@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-601,PRJ-604}');
select pg_temp.como('adm164@test.cl');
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
insert into public.registros(lista, id, datos) values
 ('APIH_Proyectos', 'PRJ-609', 'p1.{"id":"PRJ-609","titulo":"Cerrado hace poco","area":"A","lider":"Eva","estado":"Finalizado","fase":"Cierre","tipo":"Proyecto","finReal":"2026-10-01"}'),
 ('APIH_Proyectos', 'PRJ-610', 'p1.{"id":"PRJ-610","titulo":"Cerrado hace mucho","area":"A","lider":"Eva","estado":"Finalizado","fase":"Cierre","tipo":"Proyecto","finReal":"2026-01-01"}');

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; i jsonb; n int := 0;
begin
  foreach u in array array['adm164@test.cl', 'res164@test.cl', 'cola164@test.cl', 'colb164@test.cl', 'lec164@test.cl', 'pro164@test.cl', 'nadie164@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array['{}', '{"area":"A"}', '{"area":"B"}', '{"persona":"Eva"}', '{"persona":"Beto","area":"B"}', '{"area":"Todas"}']::jsonb[] loop
      a := public.apih_pantalla_resumen(f);
      n := n + 1;
      if public.apih_rol() is null then
        if a <> '{}' then raise exception 'FALLA (%): sin perfil %', etapa, a; end if;
        continue;
      end if;
      i := public.apih_inicio(f);
      if a #> '{kpis,activos}' is distinct from i #> '{kpis,activos}' or a #> '{kpis,riesgosCrit}' is distinct from i #> '{kpis,riesgosCrit}'
         or a #> '{montos,pres}' is distinct from i #> '{montos,pres}' or a #> '{decisiones,n}' is distinct from i #> '{decisiones,pendientes}'
         or jsonb_array_length(a -> 'foco') > 4 or jsonb_array_length(a -> 'riesgos') <> least(4, (a #>> '{kpis,riesgosCrit}')::int)
         or jsonb_array_length(a #> '{decisiones,primeras}') <> least(6, (a #>> '{decisiones,n}')::int) then
        raise exception 'FALLA (%): % %: %', etapa, u, f, a;
      end if;
    end loop;
  end loop;
  perform pg_temp.ok(n = 42, etapa || ': ' || n || ' resúmenes coherentes con Inicio en 7 perfiles');
end $$;

select pg_temp.comparar('carga');
select pg_temp.como('adm164@test.cl');
select pg_temp.ok(a -> 'cerrados' = '{"n":1,"titulos":["Cerrado hace poco"]}' and jsonb_array_length(a -> 'foco') = 4 and jsonb_array_length(a -> 'proximos') > 0
                  and (a #>> '{hitos,n}')::int > 0 and a -> 'foco' @? '$[*].why[*]', 'resumen: cerrados en 45 días, focos con motivo, hitos recientes y próximos')
  from (select public.apih_pantalla_resumen() a) z;
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Stand By"}')::text where id = 'PRJ-603';
select pg_temp.comparar('después de cambios');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_pantalla_resumen(jsonb)', 'execute') and not has_function_privilege('anon', 'public.apih_pantalla_resumen(jsonb)', 'execute'),
  'resumen: no se ejecuta desde la pantalla todavía');
rollback;
