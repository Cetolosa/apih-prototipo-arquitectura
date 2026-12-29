-- apih_lista_hitos: mismas filas, totales, semanas, cursor y permisos que calcular sobre lo que cada perfil lee (registros_v),
-- y las tablas de apoyo (apih_idx) quedan iguales a una carga completa después de cambios. Datos sintéticos.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

-- Referencia: la regla de la pantalla recorriendo todo lo visible (api/src/commands/listas.ts, listaHitos con referencia = true)
create or replace function pg_temp.referencia(f jsonb, cur text, lim int) returns jsonb language sql as
$$
with hoy as (select public.apih_hoy() d),
ini as (select distinct on (id) id, substr(datos, 4)::jsonb j, (lista = 'APIH_Propuestas' or substr(datos, 4)::jsonb ->> 'tipo' = 'Propuesta') es_prop
          from public.registros_v where lista in ('APIH_Proyectos', 'APIH_Propuestas') order by id, lista collate "C"),
uni as (
  select h.id, x.h j, x.h ->> 'ini' ini, coalesce(i.j ->> 'titulo', '—') titulo, i.j ->> 'titulo' t_busca,
         public.apih_estado_hito(x.h, (select d from hoy)) e,
         (case when x.h ->> 'completado' = 'true' then '9|' else '0|' end || coalesce(x.h ->> 'fecha', '') || '|' || h.id) collate "C" clave
    from public.registros_v h, lateral (select substr(h.datos, 4)::jsonb h) x join ini i on i.id = x.h ->> 'ini'
   where h.lista = 'APIH_Hitos' and coalesce(i.j ->> 'estado', '') not in ('Stand By', 'Cancelado')
     and (coalesce(f ->> 'area', '') in ('', 'Todas') or f ->> 'area' in (select btrim(a) from unnest(string_to_array(i.j ->> 'area', ',')) a))
     and (coalesce(f ->> 'tipo', '') <> 'prj' or not coalesce(i.es_prop, false))
     and (coalesce(f ->> 'tipo', '') <> 'prop' or coalesce(i.es_prop, false))
     and (coalesce(f ->> 'persona', '') = '' or coalesce(nullif(x.h ->> 'resp', ''), i.j ->> 'lider', '') = f ->> 'persona')),
fil as (
  select * from uni u
   where (coalesce(f ->> 'cat', '') = '' or coalesce(u.j ->> 'cat', '') = case when f ->> 'cat' = '—' then '' else f ->> 'cat' end)
     and (coalesce(f ->> 'ini', '') = '' or u.ini = f ->> 'ini') and (coalesce(f ->> 'resp', '') = '' or u.j ->> 'resp' = f ->> 'resp')
     and (coalesce(f ->> 'est', '') = '' or case when f ->> 'est' = 'done' then u.e ->> 'k' in ('done', 'late') else u.e ->> 'k' = f ->> 'est' end)
     and not exists (select 1 from unnest(apih_idx.palabras_de(f ->> 'q')) t
                      where not exists (select 1 from unnest(apih_idx.palabras_de(coalesce(u.j ->> 'nombre', '') || ' ' || coalesce(u.t_busca, ''))) p where p like t || '%'))),
pag as (select * from fil where coalesce(cur, '') = '' or clave > cur order by clave limit lim + 1)
select jsonb_build_object(
  'filas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'ini', ini, 'iniTitulo', titulo, 'nombre', coalesce(j ->> 'nombre', ''), 'cat', coalesce(j ->> 'cat', ''),
             'fase', coalesce(j ->> 'fase', ''), 'fecha', j -> 'fecha', 'fechaReal', j -> 'fechaReal', 'resp', coalesce(j ->> 'resp', ''),
             'completado', coalesce(j ->> 'completado', '') = 'true', 'estado', e) order by clave) from (select * from pag order by clave limit lim) q), '[]'::jsonb),
  'cursor', case when (select count(*) from pag) > lim then (select clave from pag order by clave offset lim - 1 limit 1) end,
  'total', (select count(*) from fil),
  'totales', (select jsonb_build_object('over', count(*) filter (where e ->> 'k' = 'over'), 'soon', count(*) filter (where e ->> 'k' = 'soon'),
               'ok', count(*) filter (where e ->> 'k' = 'ok'), 'done', count(*) filter (where e ->> 'k' in ('done', 'late'))) from uni),
  'semanas', (select jsonb_agg(jsonb_build_object('desde', (d + 7 * k)::text, 'n', (select count(*) from uni u where coalesce(u.j ->> 'completado', '') <> 'true'
               and coalesce(u.j ->> 'fecha', '') collate "C" >= (d + 7 * k)::text and coalesce(u.j ->> 'fecha', '') collate "C" <= (d + 7 * k + 6)::text)) order by k)
              from hoy, generate_series(0, 9) k))
$$;

-- compara una batería de filtros, con todas las páginas, para cada perfil
create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; cur text; lim int; n int := 0; vueltas int;
begin
  foreach u in array array['adm131@test.cl', 'res131@test.cl', 'cola131@test.cl', 'colb131@test.cl', 'todo131@test.cl', 'lec131@test.cl', 'pro131@test.cl', 'ina131@test.cl', 'nadie131@test.cl', ''] loop
    perform pg_temp.como(u);
    foreach f in array array[
      '{}', '{"area":"A"}', '{"area":"B"}', '{"area":"Todas"}', '{"tipo":"prj"}', '{"tipo":"prop"}', '{"persona":"Eva"}', '{"persona":"Beto","area":"B"}',
      '{"cat":"Entrega"}', '{"cat":"—"}', '{"est":"over"}', '{"est":"soon"}', '{"est":"ok"}', '{"est":"done"}', '{"ini":"PRJ-311"}', '{"ini":"PRJ-311","est":"ok"}',
      '{"resp":"Eva"}', '{"q":"mig"}', '{"q":"ALFA hito"}', '{"q":"beta","est":"over"}', '{"q":"zzz"}', '{"area":"A","tipo":"prj","cat":"Entrega","est":"over"}']::jsonb[] loop
      foreach lim in array array[7, 200] loop
        cur := null; vueltas := 0;
        loop
          a := public.apih_lista_hitos(f, cur, lim);
          b := pg_temp.referencia(f, cur, lim);
          if a is distinct from b then
            raise exception 'FALLA (%): % % lim % cursor %: %', etapa, u, f, lim, cur,
              (select string_agg(k || ' → función ' || left((a -> k)::text, 300) || ' · referencia ' || left((b -> k)::text, 300), ' | ')
                 from jsonb_object_keys(a || b) k where a -> k is distinct from b -> k);
          end if;
          n := n + 1; vueltas := vueltas + 1;
          cur := a ->> 'cursor';
          exit when cur is null or vueltas > 3 and lim = 7 and f <> '{}';
        end loop;
      end loop;
    end loop;
  end loop;
  perform pg_temp.ok(n > 400, etapa || ': ' || n || ' páginas iguales a la referencia en 10 perfiles');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and id like 'cfg%';
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos, activo) values
 ('adm131@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}', true), ('res131@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}', true),
 ('cola131@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}', true), ('colb131@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}', true),
 ('todo131@test.cl', 'Tea', 'editor', 'Colaborador', '{}', true, '{}', true), ('lec131@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}', true),
 ('pro131@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-311,PRJ-314}', true), ('ina131@test.cl', 'Ina', 'editor', 'Colaborador', '{A}', false, '{}', false);
select pg_temp.como('adm131@test.cl');
-- iniciativas: áreas A, B, dos áreas, Transversal, sin área, Stand By, Cancelado y una propuesta
insert into public.registros(lista, id, datos)
select case when n = 8 then 'APIH_Propuestas' else 'APIH_Proyectos' end, 'PRJ-31' || n,
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'PRJ-31' || n, 'titulo', t, 'area', a, 'lider', l, 'estado', e, 'fase', 'Ejecución',
                                                    'tipo', case when n = 8 then 'Propuesta' else 'Proyecto' end))::text
from (values (1, 'Migración Alfa', 'A', 'Eva', 'En curso'), (2, 'Portal Beta', 'B', 'Beto', 'En curso'), (3, 'Red gamma', 'A, B', 'Eva', 'En curso'),
             (4, 'Común delta', 'Transversal', 'Ada', 'En curso'), (5, 'Sin área épsilon', null, null, 'En curso'), (6, 'Detenida', 'A', 'Eva', 'Stand By'),
             (7, 'Anulada', 'A', 'Eva', 'Cancelado'), (8, 'Propuesta zeta/beta', 'C', 'Beto', null), (9, 'Cerrada', 'B', 'Beto', 'Finalizado')) v(n, t, a, l, e);
insert into public.registros(lista, id, datos)
select 'APIH_Hitos', 'HIT-31' || lpad(g::text, 3, '0'),
       'p1.' || jsonb_build_object('id', 'HIT-31' || lpad(g::text, 3, '0'), 'ini', 'PRJ-31' || (1 + g % 9),
         'nombre', (array['Hito de diseño', 'Migración de datos', 'Prueba alfa', 'Entrega_final (beta)', 'Capacitación'])[1 + g % 5] || ' ' || g,
         'cat', (array['Entrega', 'Gestión', ''])[1 + g % 3], 'fase', 'Ejecución',
         'fecha', case when g % 17 = 0 then '' else (date '2026-10-28' + (g % 90) - 30)::text end,
         'fechaReal', case when g % 8 = 0 then (date '2026-10-28' + (g % 90) - 30 + (g % 3) - 1)::text end,
         'resp', (array['Eva', 'Beto', '', 'Ada'])[1 + g % 4], 'completado', g % 4 = 0)::text
  from generate_series(1, 240) g;
select pg_temp.comparar('carga inicial');

-- cambios: mover de área, detener, reactivar, renombrar, completar, mover de iniciativa y borrar
select pg_temp.como('adm131@test.cl');
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"B","titulo":"Migración movida"}')::text where id = 'PRJ-311';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Stand By"}')::text where id = 'PRJ-312';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"En curso"}')::text where id = 'PRJ-316';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"completado":true,"cat":"Gestión","nombre":"Hito renombrado omega"}')::text where lista = 'APIH_Hitos' and id like 'HIT-310%';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"ini":"PRJ-313"}')::text where lista = 'APIH_Hitos' and id like 'HIT-311%';
delete from public.registros where lista = 'APIH_Hitos' and id like 'HIT-312%';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-315';
select pg_temp.comparar('después de cambios');

create temp table antes_r on commit drop as select * from apih_idx.hitos_resumen;
create temp table antes_h on commit drop as select * from apih_idx.hitos;
create temp table antes_i on commit drop as select * from apih_idx.iniciativas;
select apih_idx.reconstruir();
select pg_temp.ok(not exists ((select * from antes_r except all select * from apih_idx.hitos_resumen) union all (select * from apih_idx.hitos_resumen except all select * from antes_r))
   and not exists ((select * from antes_h except all select * from apih_idx.hitos) union all (select * from apih_idx.hitos except all select * from antes_h))
   and not exists ((select * from antes_i except all select * from apih_idx.iniciativas) union all (select * from apih_idx.iniciativas except all select * from antes_i)),
  'las tablas mantenidas por disparador son iguales a una carga completa');

-- un hito con alcance propio distinto del de su iniciativa exige ver ambos
alter table public.registros disable trigger apih_fila;
update public.registros set area = 'C,@PRJ-313' where id = 'HIT-31002';
alter table public.registros enable trigger apih_fila;
select pg_temp.comparar('hito con alcance propio');

-- fecha imposible: no rompe la lectura
select pg_temp.como('adm131@test.cl');
alter table public.registros disable trigger apih_fila;
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"fecha":"2026-02-31","completado":false}')::text where id = 'HIT-31003';
alter table public.registros enable trigger apih_fila;
select pg_temp.ok(jsonb_array_length(public.apih_lista_hitos('{"est":"over"}', null, 200) -> 'filas') > 0, 'una fecha imposible no rompe la lectura');

-- no está expuesta: ni la función ni las tablas
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_hitos(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_hitos(jsonb,text,int)', 'execute'), 'la función no se ejecuta desde la pantalla todavía');
select pg_temp.ok(not has_schema_privilege('authenticated', 'apih_idx', 'usage') and not has_schema_privilege('anon', 'apih_idx', 'usage'), 'el esquema de apoyo es privado');
-- una persona con sesión sigue escribiendo y sus cambios llegan a las tablas de apoyo
set local role authenticated;
select pg_temp.como('cola131@test.cl');
select public.apih_guardar_hito(null, '{"ini":"PRJ-313","nombre":"Creado por sesión","fase":"Ejecución","fecha":"2026-11-20","resp":"Eva"}'::jsonb) is not null as guardado \gset
reset role;
select pg_temp.ok(:'guardado' and exists (select 1 from apih_idx.hitos where nombre #>> '{}' = 'Creado por sesión'), 'lo guardado con sesión queda indexado');
rollback;
