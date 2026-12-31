-- Revisión independiente 04: preferencias con copia anterior (H07) y riesgos repetidos al importar (H50)
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(q text, m text, patron text) returns void language plpgsql as
$$ begin begin execute q; exception when others then if sqlerrm like patron then raise notice 'ok  %', m; return; end if; raise exception 'FALLA: % (error inesperado: %)', m, sqlerrm; end; raise exception 'FALLA: % (no falló)', m; end $$;
delete from public.registros where lista in ('APIH_Proyectos','APIH_Riesgos','APIH_Config');
delete from public.perfiles where email in ('adm@test.cl');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_montos) values ('adm@test.cl','Ada Administra','admin','Administra','{}',true);
insert into public.registros(lista, id, datos) values
 ('APIH_Config','cfg','p1.{"hoyFija":"2026-10-28"}'),
 ('APIH_Proyectos','PRJ-001','p1.{"id":"PRJ-001","titulo":"Uno","area":"A","tipo":"Proyecto","fase":"Ejecución","estado":"En curso","rag":"Verde","lider":"Ada Administra","deps":[]}'),
 ('APIH_Riesgos','RSK-001','p1.{"id":"RSK-001","ini":"PRJ-001","desc":"Corte de energía","prob":2,"imp":2,"estado":"Cerrado"}');
begin; set local role authenticated;
select pg_temp.como('adm@test.cl');
select public.apih_ajustar_paso('PRJ-001:hhHIT-X', 15);
select public.apih_guardar_ajuste('cfgU:adm@test.cl', '{"n":"Ada Administra","v":{"ui":"pro","sem":{"visita":"hoy"}}}'::jsonb, (select to_jsonb(actualizado) #>> '{}' from public.registros_v where lista = 'APIH_Config' and id = 'cfgU:adm@test.cl'));
select pg_temp.ok((select substr(datos,4)::jsonb #> '{v,sem}' from public.registros_v where id = 'cfgU:adm@test.cl') = '{"visita":"hoy","aj":{"PRJ-001:hhHIT-X":15}}'::jsonb, 'H07: una copia anterior no borra el ajuste guardado');
select public.apih_ajustar_paso('PRJ-001:hhHIT-X', 0);
select pg_temp.ok((select substr(datos,4)::jsonb #> '{v,sem,aj}' from public.registros_v where id = 'cfgU:adm@test.cl') = '{}'::jsonb, 'H07: el comando propio sí puede quitarlo');
create temp table f(a jsonb) on commit drop;
insert into f values ('{"formato":"apih-proyecto-archivo","proyecto_id":"PRJ-001","riesgos":[{"desc":"Atraso","prob":3,"imp":3},{"desc":"Atraso","prob":3,"imp":3},{"desc":"Corte de energía","prob":2,"imp":2}]}');
create temp table r on commit drop as select public.apih_importar_proyecto('PRJ-001', a, true) x from f;
select pg_temp.ok((select x #>> '{omitidos}' from r) like '%Atraso%ya existe%', 'H50: la vista previa informa el repetido');
select pg_temp.ok((select (public.apih_importar_proyecto('PRJ-001', a, false) ->> 'ok')::int from f) = 2, 'H50: entra una vez, y el que solo estaba cerrado vuelve a entrar');
select pg_temp.ok((select (public.apih_importar_proyecto('PRJ-001', a, false) ->> 'ok')::int from f) = 0, 'H50: repetir el archivo no duplica');
rollback;
