-- apih_contadores contra las reglas del Corporativo calculadas sobre lo que cada perfil lee.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

-- Referencia: api/src/commands/contadores.ts (filtroGlobal y contadores) sobre lo que cada perfil lee (registros_v)
create or replace function pg_temp.referencia(f jsonb) returns jsonb language sql as
$$
with l as materialized (select lista, id, substr(datos, 4)::jsonb j from public.registros_v where left(substr(datos, 4), 1) = '{'),
p as (select coalesce(nombre, '') yo from public.perfiles where email = public.apih_email() and activo),
ini as materialized (select distinct on (id) id, j, lista = 'APIH_Propuestas' or j ->> 'tipo' = 'Propuesta' prop from l where lista in ('APIH_Proyectos', 'APIH_Propuestas') order by id, lista collate "C"),
q as (select coalesce(nullif(f ->> 'persona', ''), '') persona, case when f ->> 'area' = 'Todas' then '' else coalesce(f ->> 'area', '') end area),
actas as (select e j from l cross join unnest(array['acciones', 'compromisos']) k cross join lateral jsonb_array_elements(case when jsonb_typeof(l.j -> k) = 'array' then l.j -> k else '[]' end) e where lista = 'APIH_Comites'),
suyas as (
  select i.id from ini i cross join unnest(array['lider', 'sponsor', 'negocio', 'propuestoPor', 'solicita']) k cross join lateral regexp_split_to_table(coalesce(i.j ->> k, ''), '\s+-\s+|,') x, q where btrim(x) = q.persona
  union select j ->> 'ini' from l, q where lista = 'APIH_Hitos' and j ->> 'resp' = q.persona
  union select j ->> 'ini' from l, q where lista = 'APIH_Riesgos' and j ->> 'dueno' = q.persona
  union select l.j ->> 'ini' from l left join ini i on i.id = l.j ->> 'ini', q where l.lista = 'APIH_Decisiones' and l.j ->> 'solicita' = q.persona and i.j ->> 'estado' is distinct from 'Stand By'
  union select a.j ->> 'ini' from actas a, q where a.j ->> 'resp' = q.persona),
e as (select i.id, i.prop, coalesce(i.j ->> 'estado', '') = 'Stand By' sb,
             coalesce(i.j ->> 'estado', '') <> 'Stand By' and coalesce(i.j ->> 'estado', '') <> all (case when i.prop then array['Aprobada','Rechazada','Retirada'] else array['Finalizado','Cancelado'] end) viva,
             (q.area = '' or q.area in (select btrim(x) from unnest(string_to_array(i.j ->> 'area', ',')) x)) and (q.persona = '' or i.id in (select id from suyas where id <> '')) en, i.j
        from ini i, q),
r as (select l.lista, l.j, e.id ini, e.sb, e.viva, e.en, e.prop from l left join e on e.id = l.j ->> 'ini')
select jsonb_build_object(
  'propuestas', (select count(*) from e where prop and viva and en),
  'riesgos', (select count(*) from r where lista = 'APIH_Riesgos' and not coalesce(sb, false) and j ->> 'estado' is distinct from 'Cerrado'
      and public.apih_num(j, 'prob') * public.apih_num(j, 'imp') >= coalesce((select public.apih_umbral(e.j, 'umbralCritico') from e where e.id = r.ini), public.apih_cfg_num('umbralCritico'))
      and (ini is null or (viva and en))),
  'hitos', (select count(*) from r where lista = 'APIH_Hitos' and ini is not null and not prop and not sb and j ->> 'completado' is distinct from 'true' and coalesce(j ->> 'fecha', '') collate "C" < public.apih_hoy()::text and en),
  'compromisos', (select count(*) from r, p where lista = 'APIH_Compromisos' and not coalesce(sb, false) and j ->> 'estado' = 'Abierto' and j ->> 'resp' = p.yo and j ->> 'limite' <> '' and j ->> 'limite' < public.apih_hoy()::text and (ini is null or en))
    + (select count(*) from actas a left join e on e.id = a.j ->> 'ini', p where a.j ->> 'estado' in ('Abierta', 'Abierto') and a.j ->> 'resp' = p.yo and a.j ->> 'limite' <> '' and a.j ->> 'limite' < public.apih_hoy()::text and (e.id is null or (e.en and not e.sb))),
  'cambios', (select count(*) from r where lista = 'APIH_Cambios' and j ->> 'estado' = 'Solicitado' and not coalesce(sb, false)),
  'decisiones', (select count(*) from r where lista = 'APIH_Decisiones' and j ->> 'estado' = 'Pendiente' and not coalesce(sb, false)))
$$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; n int := 0;
begin
  foreach u in array array['adm162@test.cl', 'res162@test.cl', 'cola162@test.cl', 'colb162@test.cl', 'lec162@test.cl', 'pro162@test.cl', 'nadie162@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array['{}', '{"area":"A"}', '{"area":"B"}', '{"persona":"Eva"}', '{"persona":"Beto","area":"B"}', '{"persona":"Nadie"}', '{"area":"Todas"}']::jsonb[] loop
      a := public.apih_contadores(f);
      b := case when public.apih_rol() is null then '{"propuestas":0,"riesgos":0,"hitos":0,"compromisos":0,"cambios":0,"decisiones":0}' else pg_temp.referencia(f) end;
      if a is distinct from b then raise exception 'FALLA (%): % %: función % · referencia %', etapa, u, f, a, b; end if;
      if f ? 'persona' and public.apih_rol() is not null then   -- con las iniciativas que envía la pantalla, lo mismo
        perform pg_temp.ok(public.apih_contadores(f || jsonb_build_object('inis', to_jsonb(apih_idx.suyas(f ->> 'persona')))) = a, etapa || ': ' || u || ' con inis enviadas ' || f::text);
      end if;
      n := n + 1;
    end loop;
  end loop;
  perform pg_temp.ok(n = 49, etapa || ': ' || n || ' contadores iguales a la referencia en 7 perfiles');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and (id like 'cfg%');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos) values
 ('adm162@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res162@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola162@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb162@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec162@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro162@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-601,PRJ-604}');
select pg_temp.como('adm162@test.cl');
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
select pg_temp.comparar('carga');
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Cancelado"}')::text where id = 'PRJ-603';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Stand By"}')::text where id = 'PRJ-607';
insert into public.registros(lista, id, datos) values ('APIH_Propuestas', 'PRP-621', 'p1.{"id":"PRP-621","titulo":"p","area":"A","lider":"Eva","tipo":"Propuesta","sponsor":"Ada - Beto"}');
select pg_temp.comparar('después de cambios');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_contadores(jsonb)', 'execute') and not has_function_privilege('anon', 'public.apih_contadores(jsonb)', 'execute'),
  'contadores: no se ejecuta desde la pantalla todavía');
rollback;
