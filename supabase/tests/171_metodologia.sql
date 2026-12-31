-- Metodología y catálogos (H33.a/H33.b, I01, I02, I08)
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(q text, m text, patron text) returns void language plpgsql as
$$ begin begin execute q; exception when others then if sqlerrm like patron then raise notice 'ok  %', m; return; end if; raise exception 'FALLA: % (error inesperado: %)', m, sqlerrm; end; raise exception 'FALLA: % (no falló)', m; end $$;
create or replace function pg_temp.q(p_lista text, p_id text) returns jsonb language sql security definer as $$ select substr(datos, 4)::jsonb from public.registros where lista = p_lista and id = p_id $$;
delete from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas','APIH_Hitos','APIH_Config');
delete from public.perfiles where email = 'adm@test.cl';
update public.perfiles set areas = '{}' where areas && '{A,B,Libre}';   -- perfiles de pruebas anteriores: un área asignada a una persona también está en uso (R3)
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_montos) values ('adm@test.cl','Ada Administra','admin','Administra','{}',true);
insert into public.registros(lista, id, datos) values
 ('APIH_Config','cfg','p1.{"hoyFija":"2026-10-28","areas":["A","B","Libre"],"metodo":{"fasesProp":["Recepción","Pre-estudio","Evaluación","Caso de Negocio","Aprobación"],"fasesPrj":["Planificación","Piloto","Ejecución","Transición","Cierre"],"tipos":[{"id":"T-1","nombre":"Uno","hitos":[{"n":"a","fase":"Pre-estudio","dias":1},{"n":"b","fase":"Piloto","dias":2}]}]}}'),
 ('APIH_Proyectos','PRJ-001','p1.{"id":"PRJ-001","titulo":"P","area":"A","tipo":"Proyecto","tipoIni":"Uno","fase":"Ejecución","estado":"En curso","rag":"Verde","lider":"Ada Administra","deps":[],"faseNota":{"Piloto":"nota piloto"},"subfases":[{"id":"PRJ-001-SF1","nombre":"s","fase":"Piloto","inicio":"2026-10-01","fin":"2026-10-05"}],"fasesFechas":{"Piloto":{"ini":"2026-10-01","fin":"2026-10-10"},"Ejecución":{"ini":"2026-10-11","fin":"2026-11-10"}},"inicioPlan":"2026-10-01","finPlan":"2026-11-10"}'),
 ('APIH_Hitos','HIT-001','p1.{"id":"HIT-001","ini":"PRJ-001","nombre":"h","fase":"Piloto","fecha":"2026-10-05","completado":false,"subfase":"PRJ-001-SF1"}');

-- H33.b: notas que juntas no caben bloquean sin cambiar nada
begin;
update public.registros set datos = 'p1.' || (substr(datos,4)::jsonb || jsonb_build_object('faseNota', jsonb_build_object('Piloto', repeat('a',400), 'Ejecución', repeat('b',400))))::text where lista = 'APIH_Proyectos' and id = 'PRJ-001';
set local role authenticated; select pg_temp.como('adm@test.cl');
select pg_temp.falla($$select public.apih_fase_cascada('eliminar','Piloto','Ejecución')$$, 'H33.b: no recorta notas', '%500 caracteres%');
rollback;

begin; set local role authenticated; select pg_temp.como('adm@test.cl');
select pg_temp.falla($$select public.apih_guardar_ajuste('cfg', pg_temp.q('APIH_Config','cfg') || '{"areas":["B","Libre"]}')$$, 'I01: no se quita un área en uso', '%la usan%');
select pg_temp.falla($$select public.apih_guardar_ajuste('cfg', jsonb_set(pg_temp.q('APIH_Config','cfg'), '{metodo,fasesPrj}', '["Planificación","Ejecución","Transición","Cierre"]'))$$, 'I01: no se quita una fase en uso guardando la configuración', '%Eliminar fase%');
select public.apih_guardar_ajuste('cfg', pg_temp.q('APIH_Config','cfg') || '{"areas":["A"]}', (select to_jsonb(actualizado) #>> '{}' from public.registros_v where lista = 'APIH_Config' and id = 'cfg'));
select public.apih_fase_cascada('renombrar_tipo','Uno','Dos');
select pg_temp.ok(pg_temp.q('APIH_Proyectos','PRJ-001') ->> 'tipoIni' = 'Dos' and pg_temp.q('APIH_Config','cfg') #>> '{metodo,tipos,0,nombre}' = 'Dos', 'I01: renombrar tipo arrastra las iniciativas');
select public.apih_fase_cascada('eliminar','Piloto','Planificación');
select pg_temp.ok((select j -> 'faseNota' = '{"Planificación":"nota piloto"}'::jsonb and j #>> '{subfases,0,fase}' = 'Planificación' and not (j -> 'fasesFechas') ? 'Piloto' and j -> 'fasesFechas' ? 'Planificación' from (select pg_temp.q('APIH_Proyectos','PRJ-001') j) x), 'H33: eliminar migra notas, subfases y fechas');
select pg_temp.ok(pg_temp.q('APIH_Hitos','HIT-001') ->> 'fase' = 'Planificación' and not (pg_temp.q('APIH_Config','cfg') #> '{metodo,fasesPrj}') ? 'Piloto' and pg_temp.q('APIH_Config','cfg') #>> '{metodo,tipos,0,hitos,1,fase}' = 'Planificación', 'H33: eliminar migra hito, configuración y plantilla');
rollback;

begin; set local role authenticated; select pg_temp.como('adm@test.cl');
select public.apih_fase_cascada('restablecer','',null);
select pg_temp.ok(pg_temp.q('APIH_Config','cfg') #>> '{metodo,tipos,0,hitos,0,fase}' = 'Evaluación' and pg_temp.q('APIH_Config','cfg') #>> '{metodo,tipos,0,hitos,1,fase}' = 'Ejecución', 'H33.a: la plantilla de propuesta queda en fase de propuesta');
select pg_temp.ok((select j -> 'faseNota' = '{"Ejecución":"nota piloto"}'::jsonb and j #>> '{subfases,0,fase}' = 'Ejecución' from (select pg_temp.q('APIH_Proyectos','PRJ-001') j) x) and pg_temp.q('APIH_Hitos','HIT-001') ->> 'fase' = 'Ejecución', 'H33: restablecer migra notas, subfases e hitos');
rollback;

begin; set local role authenticated; select pg_temp.como('tolosa-christian@aramark.cl');
create temp table r on commit drop as select public.apih_importar_iniciativas(jsonb_build_array(
  jsonb_build_object('titulo','Larga','area','A','desc',repeat('x',501)),
  jsonb_build_object('titulo','Subfase larga','area','A','subfases', jsonb_build_array(jsonb_build_object('nombre',repeat('s',121),'fase','Ejecución'))),
  jsonb_build_object('titulo','Justa','area','A','desc',repeat('x',500)))) j;
select pg_temp.ok((select jsonb_array_length(j -> 'creadas') = 1 and (j ->> 'avisos') like '%Larga: no se importó%501%' and (j ->> 'avisos') like '%subfase tiene 121%' from r), 'I02: la importación no recorta: informa y no importa');
rollback;
