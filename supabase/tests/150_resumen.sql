-- Resumen por iniciativa: mantenido por disparador = carga completa, y avance y desviación iguales a apih_calculos_base().
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

create or replace function pg_temp.verificar(etapa text) returns void language plpgsql as
$$
declare hoy text; calc jsonb; mal text;
begin
  create temp table antes_res on commit drop as select * from apih_idx.resumen;
  perform apih_idx.reconstruir_resumen();
  perform pg_temp.ok(not exists ((select * from antes_res except all select * from apih_idx.resumen) union all (select * from apih_idx.resumen except all select * from antes_res)),
    etapa || ': lo mantenido por disparador es igual a una carga completa (' || (select count(*) from antes_res) || ' iniciativas)');
  drop table antes_res;
  hoy := public.apih_hoy()::text; calc := public.apih_calculos_base() -> 'ini';
  select string_agg(r.id || ' avance ' || r.avance || '/' || (calc -> r.id ->> 'avance') || ' desv ' || apih_idx.desv(r.fc, r.sube, r.fin_plan, hoy) || '/' || (calc -> r.id ->> 'desv'), '; ')
    into mal from apih_idx.resumen r where calc ? r.id and r.id like 'PR_-15%'
     and (r.avance <> (calc -> r.id ->> 'avance')::float8 or apih_idx.desv(r.fc, r.sube, r.fin_plan, hoy) <> (calc -> r.id ->> 'desv')::int);
  perform pg_temp.ok(mal is null, etapa || ': avance y desviación iguales al cálculo completo ' || coalesce(mal, ''));
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and (id like 'cfg%');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas) values ('adm150@test.cl', 'Ada', 'admin', 'Administra', '{}'), ('col150@test.cl', 'Eva', 'editor', 'Colaborador', '{A}');
select pg_temp.como('adm150@test.cl');
insert into public.registros(lista, id, datos)
select case when n % 7 = 0 then 'APIH_Propuestas' else 'APIH_Proyectos' end, (case when n % 7 = 0 then 'PRP-15' else 'PRJ-15' end) || n,
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', (case when n % 7 = 0 then 'PRP-15' else 'PRJ-15' end) || n, 'titulo', 'Iniciativa ' || n, 'area', (array['A', 'B', 'A, B'])[1 + n % 3], 'lider', (array['Eva', 'Beto'])[1 + n % 2],
         'estado', case when n % 7 = 0 then null else (array['En curso', 'En curso', 'Pausado', 'Stand By', 'Finalizado', 'Cancelado'])[1 + n % 6] end,
         'fase', case when n % 7 = 0 then 'Evaluación' else (array['Planificación', 'Ejecución', 'Transición', 'Cierre'])[1 + n % 4] end, 'tipo', case when n % 7 = 0 then 'Propuesta' else 'Proyecto' end,
         'inicioPlan', '2026-07-01', 'finPlan', (date '2026-09-01' + n * 5)::text, 'presupuesto', n * 1000,
         'fasesFechas', case when n % 5 = 0 then '{"Planificación":{"ini":"2026-07-01","fin":"2026-07-10"},"Ejecución":{"ini":"2026-07-11","fin":"2026-09-10"},"Transición":{"ini":"2026-09-11","fin":"2026-09-20"},"Cierre":{"ini":"2026-09-21","fin":"2026-09-30"}}'::jsonb end,
         'subfases', case when n % 4 = 1 and n % 7 <> 0 then '[{"id":"S1","fase":"Ejecución","nombre":"a"},{"id":"S2","fase":"Ejecución","nombre":"b"}]'::jsonb end))::text
  from generate_series(1, 30) n;
insert into public.registros(lista, id, datos)
select 'APIH_Hitos', 'HIT-15' || lpad(g::text, 3, '0'),
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'HIT-15' || lpad(g::text, 3, '0'), 'ini', 'PRJ-15' || (1 + g % 30), 'nombre', 'Hito ' || g, 'fase', (array['Planificación', 'Ejecución', 'Transición', 'Cierre'])[1 + g % 4],
         'subfase', case when g % 3 = 0 then 'S' || (1 + g % 2) end, 'fecha', case when g % 9 <> 0 then (date '2026-09-01' + (g * 7) % 150)::text end, 'completado', g % 3 = 0))::text
  from generate_series(1, 200) g where (1 + g % 30) % 7 <> 0;
select pg_temp.verificar('carga inicial');

update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"completado":true}')::text where lista = 'APIH_Hitos' and id like 'HIT-150%';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"ini":"PRJ-152"}')::text where lista = 'APIH_Hitos' and id like 'HIT-151%';
delete from public.registros where lista = 'APIH_Hitos' and id like 'HIT-152%';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"B","estado":"Finalizado","finReal":"2026-10-01"}')::text where id = 'PRJ-151';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-153';
select pg_temp.verificar('después de cambios');

update public.registros set datos = 'p1.{"hoyFija":"2026-10-28","metodo":{"fasesPrj":["Planificación","Ejecución","Cierre"]}}' where lista = 'APIH_Config' and id = 'cfg';
select pg_temp.ok((select fases from apih_idx.resumen_config) = array['Planificación', 'Ejecución', 'Cierre'], 'cambiar la metodología recalcula el resumen');
select pg_temp.verificar('otra metodología');

-- un hito con alcance propio: quien no lo ve no lo cuenta
update public.registros set datos = 'p1.{"hoyFija":"2026-10-28"}' where lista = 'APIH_Config' and id = 'cfg';
alter table public.registros disable trigger apih_fila;
update public.registros set area = 'Z,@x' where lista = 'APIH_Hitos' and id = (select min(id) from public.registros where lista = 'APIH_Hitos' and substr(datos, 4)::jsonb ->> 'ini' = 'PRJ-156');
alter table public.registros enable trigger apih_fila;
select pg_temp.como('col150@test.cl');
select pg_temp.ok((select raro from apih_idx.resumen where id = 'PRJ-156')
  and (select total_hitos from apih_idx.resumen_visible('PRJ-156')) = (select total_hitos - 1 from apih_idx.resumen where id = 'PRJ-156'), 'el hito de alcance ajeno no se cuenta');
select pg_temp.ok(not has_table_privilege('authenticated', 'apih_idx.resumen', 'select'), 'el resumen no se lee desde la pantalla');
rollback;
