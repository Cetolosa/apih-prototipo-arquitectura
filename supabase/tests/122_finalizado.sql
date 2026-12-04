-- Estado final «Finalizado» y Mi cocina con proyectos en Cierre
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(q text, m text, patron text) returns void language plpgsql as
$$ begin begin execute q; exception when others then if sqlerrm like patron then raise notice 'ok  %', m; return; end if; raise exception 'FALLA: % (error inesperado: %)', m, sqlerrm; end; raise exception 'FALLA: % (no falló)', m; end $$;
delete from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas','APIH_Hitos','APIH_Bitacora');
delete from public.registros where lista = 'APIH_Config';
delete from public.perfiles where email in ('adm@test.cl');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_montos) values ('adm@test.cl','Ada Administra','admin','Administra','{}',true);
insert into public.registros(lista, id, datos) values
 ('APIH_Config','cfg','p1.{"hoyFija":"2026-10-28"}'),
 ('APIH_Proyectos','PRJ-001','p1.{"id":"PRJ-001","titulo":"En cierre","area":"A","tipo":"Proyecto","fase":"Cierre","estado":"En curso","avance":100,"rag":"Verde","lider":"Ada Administra","creada":"2026-01-01","deps":[]}'),
 ('APIH_Proyectos','PRJ-002','p1.{"id":"PRJ-002","titulo":"Pausado en cierre","area":"A","tipo":"Proyecto","fase":"Cierre","estado":"Pausado","avance":90,"rag":"Verde","lider":"Ada Administra","creada":"2026-01-01","deps":[]}'),
 ('APIH_Proyectos','PRJ-003','p1.{"id":"PRJ-003","titulo":"Antiguo","area":"A","tipo":"Proyecto","fase":"Cierre","estado":"Completado","avance":100,"rag":"Verde","lider":"Ada Administra","creada":"2026-01-01","deps":[]}');
select pg_temp.ok((select substr(datos,4)::jsonb ->> 'estado' from public.registros where id = 'PRJ-003') = 'Finalizado', 'una entrada antigua «Completado» se guarda como «Finalizado»');
begin; set local role authenticated;
select pg_temp.como('adm@test.cl');
create temp table cie as select public.apih_cielo() j;
select pg_temp.ok((select j -> 'proy' ? 'PRJ-001' from cie), 'en Cierre y En curso: tiene tenedores en Mi cocina');
select pg_temp.ok(not (select j -> 'proy' ? 'PRJ-002' from cie), 'en Cierre pero Pausado: no entra');
select pg_temp.ok(not (select j -> 'proy' ? 'PRJ-003' from cie), 'finalizado: sale de Mi cocina');
select pg_temp.ok((select x ->> 't' from jsonb_array_elements(public.apih_etapas('PRJ-001')) x where x ->> 'id' = 'e:Finalizado') = 'Finalizar proyecto', 'desde Cierre se ofrece «Finalizar proyecto»');
select public.apih_transicion('PRJ-001', null, 'Finalizado', '', null, true, 'prueba', false);
select pg_temp.ok((select substr(datos,4)::jsonb ->> 'estado' = 'Finalizado' and substr(datos,4)::jsonb ->> 'finReal' = '2026-10-28' from public.registros_v where id = 'PRJ-001'), 'queda Finalizado con fin real');
select pg_temp.ok(not (public.apih_cielo() -> 'proy' ? 'PRJ-001'), 'al finalizar sale de Mi cocina');
select pg_temp.ok(jsonb_array_length(public.apih_etapas('PRJ-001')) = 0, 'es un estado definitivo: no ofrece más movimientos');
rollback;
