-- apih_inicio contra las reglas del Corporativo calculadas sobre lo que cada perfil lee.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

-- Referencia: api/src/commands/inicio.ts, con los cálculos publicados (apih_calculos_base) sobre lo que cada perfil lee
create or replace function pg_temp.referencia(f jsonb) returns jsonb language sql as
$$
with c as materialized (select public.apih_calculos_base() c),
l as materialized (select lista, id, substr(datos, 4)::jsonb j from public.registros_v where left(substr(datos, 4), 1) = '{'),
q as (select case when f ->> 'area' = 'Todas' then '' else coalesce(f ->> 'area', '') end area, coalesce(f ->> 'persona', '') persona),
ini as materialized (select distinct on (id) id, j, lista = 'APIH_Propuestas' or j ->> 'tipo' = 'Propuesta' prop from l where lista in ('APIH_Proyectos', 'APIH_Propuestas') order by id, lista collate "C"),
e as materialized (select i.id, i.prop, i.j, coalesce(i.j ->> 'estado', '') est, coalesce(i.j ->> 'fase', '') fase, coalesce(i.j ->> 'estado', '') = 'Stand By' sb,
             coalesce(i.j ->> 'estado', '') <> 'Stand By' and coalesce(i.j ->> 'estado', '') <> all (case when i.prop then array['Aprobada','Rechazada','Retirada'] else array['Finalizado','Cancelado'] end) viva,
             (q.area = '' or q.area in (select btrim(x) from unnest(string_to_array(i.j ->> 'area', ',')) x)) and (q.persona = '' or i.id = any (apih_idx.suyas(q.persona))) en,
             c.c -> 'ini' -> i.id ci,
             case when i.j ->> 'moneda' in ('CLP','USD','UF') then i.j ->> 'moneda' else 'CLP' end mon
        from ini i, q, c),
live as (select * from e where not sb and en and not prop and viva), pl as (select * from e where not sb and en and prop and viva),
lt as (select * from e where not sb and en and not prop),
r as materialized (select l.id, l.j, e.id ini, c.c -> 'riesgos' -> l.id rr, coalesce(e.sb, false) sb, e.viva, e.en, public.apih_num(l.j, 'prob') * public.apih_num(l.j, 'imp') expo from l cross join c left join e on e.id = l.j ->> 'ini' where l.lista = 'APIH_Riesgos'),
cr as (select * from r where not sb and (rr ->> 'critico')::boolean and (ini is null or (viva and en))),
-- abiertos y top: el mismo alcance que los críticos (filtro de pantalla, sin finalizados ni cancelados)
ab as (select * from r where not sb and j ->> 'estado' is distinct from 'Cerrado' and (ini is null or (viva and en))),
top as (select id from ab order by expo desc, id collate "C" limit 6),
h as (select l.id, l.j ->> 'fecha' f from l join live v on v.id = l.j ->> 'ini' where l.lista = 'APIH_Hitos' and l.j ->> 'completado' is distinct from 'true'),
d as (select l.id, coalesce(l.j ->> 'limite', '') lim from l left join e on e.id = l.j ->> 'ini' where l.lista = 'APIH_Decisiones' and l.j ->> 'estado' = 'Pendiente' and not coalesce(e.sb, false))
select jsonb_build_object(
  'kpis', jsonb_build_object('total', (select count(*) from lt), 'activos', (select count(*) from lt where fase in ('Planificación','Ejecución','Transición') and est = 'En curso'),
     'atrasados', (select count(*) from live where (ci ->> 'atrasado')::boolean), 'riesgosCrit', (select count(*) from cr),
     'ontrack', (select count(*) from lt where fase in ('Planificación','Ejecución','Transición') and est = 'En curso' and j ->> 'rag' = 'Verde' and not (ci ->> 'atrasado')::boolean),
     'live', (select count(*) from live), 'pipe', (select count(*) from pl), 'propAprob', (select count(*) from pl where fase = 'Aprobación' and est = 'Vigente'),
     'cerradas', (select count(*) from lt where est = 'Finalizado')),
  'pres', (select coalesce(jsonb_object_agg(mon, s), '{}') from (select mon, sum(public.apih_num(j, 'presupuesto')) s from lt where est <> 'Cancelado' and public.apih_num(j, 'presupuesto') <> 0 group by mon) z),
  'riesgos', jsonb_build_object('abiertos', (select count(*) from ab), 'top', (select coalesce(jsonb_agg(id order by id collate "C"), '[]') from top)),
  'vencidos', (select count(*) from h where coalesce(f, '') collate "C" < public.apih_hoy()::text),
  'proximos', (select coalesce(jsonb_agg(id order by f collate "C", id collate "C"), '[]') from (select * from h where f collate "C" >= public.apih_hoy()::text order by f collate "C", id collate "C" limit 6) z),
  'decisiones', jsonb_build_object('pendientes', (select count(*) from d), 'primeras', (select coalesce(jsonb_agg(id order by lim = '', lim collate "C", id collate "C"), '[]') from (select * from d order by lim = '', lim collate "C", id collate "C" limit 5) z)),
  'salud', (select count(*) from live),
  'criticos', (select coalesce(jsonb_agg(id order by (ci ->> 'crit')::numeric desc, id collate "C"), '[]') from (select * from live where fase in ('Planificación','Ejecución','Transición','Cierre') order by (ci ->> 'crit')::numeric desc, id collate "C" limit 6) z))
$$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; n int := 0;
begin
  foreach u in array array['adm163@test.cl', 'res163@test.cl', 'cola163@test.cl', 'colb163@test.cl', 'lec163@test.cl', 'pro163@test.cl', 'nadie163@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array['{}', '{"area":"A"}', '{"area":"B"}', '{"persona":"Eva"}', '{"persona":"Beto","area":"B"}', '{"area":"Todas"}']::jsonb[] loop
      a := public.apih_inicio(f);
      if public.apih_rol() is null then
        b := '{}';
      else
        b := pg_temp.referencia(f);
        a := jsonb_build_object('kpis', a -> 'kpis', 'pres', a -> 'montos' -> 'pres',
          'riesgos', jsonb_build_object('abiertos', a -> 'riesgos' -> 'abiertos', 'top', (select coalesce(jsonb_agg(x order by x collate "C"), '[]') from jsonb_array_elements_text(a -> 'riesgos' -> 'top') x)),
          'vencidos', a -> 'hitos' -> 'vencidos', 'proximos', a -> 'hitos' -> 'proximos', 'decisiones', a -> 'decisiones', 'salud', a -> 'salud' -> 'total', 'criticos', a -> 'criticos');
      end if;
      if a is distinct from b then raise exception 'FALLA (%): % %: %', etapa, u, f, (select string_agg(k || ' → ' || (a -> k)::text || ' · ' || (b -> k)::text, ' | ') from jsonb_object_keys(a || b) k where a -> k is distinct from b -> k); end if;
      n := n + 1;
    end loop;
  end loop;
  perform pg_temp.ok(n = 42, etapa || ': ' || n || ' Inicios iguales a la referencia en 7 perfiles');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and (id like 'cfg%');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos) values
 ('adm163@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res163@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola163@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb163@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec163@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro163@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-601,PRJ-604}');
select pg_temp.como('adm163@test.cl');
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
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Stand By"}')::text where id = 'PRJ-603';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"lider":"Eva","rag":"Verde","presupuesto":500,"moneda":"USD","finPlan":"2027-01-01"}')::text where id = 'PRJ-602';
select pg_temp.comparar('después de cambios');
select pg_temp.ok(has_function_privilege('authenticated', 'public.apih_inicio(jsonb)', 'execute') and not has_function_privilege('anon', 'public.apih_inicio(jsonb)', 'execute'),
  'inicio: se ejecuta con sesión y no como anon');
rollback;
