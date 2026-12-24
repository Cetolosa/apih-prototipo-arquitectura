-- SEC-01, 02, 05, 06, 07: pruebas negativas por rol (datos sintéticos)
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(sql text, m text, patron text) returns void language plpgsql as
$$ declare e boolean := false; msg text; begin begin execute sql; exception when others then e := true; msg := sqlerrm; end;
   if not e then raise exception 'FALLA (debía rechazarse): %', m; end if;
   if msg !~* patron then raise exception 'FALLA (motivo distinto): % → %', m, msg; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.ve(p_lista text, p_patron text) returns int language sql as
$$ select count(*)::int from public.registros_v where lista = p_lista and datos like p_patron $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and id like 'cfg%';
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_montos, gobierna) values
 ('adm129@test.cl', 'Ada', 'admin', 'Administra', '{}', true, false), ('eda129@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, true),
 ('lea129@test.cl', 'Lia', 'lector', 'Invitado', '{A}', false, false), ('edb129@test.cl', 'Beto', 'editor', 'Colaborador', '{B}', true, false);
select pg_temp.como('adm129@test.cl');
insert into public.registros(lista, id, datos) values
 ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}'),
 ('APIH_Proyectos', 'PRJ-801', 'p1.{"id":"PRJ-801","titulo":"Propio","area":"A","lider":"Eva","tipo":"Proyecto","fase":"Ejecución","estado":"En curso","rag":"Verde","presupuesto":123456,"gastado":11111,"deps":[],"base":{"pres":123456,"fecha":"2026-01-01"},"baseHist":[{"pres":98765}]}'),
 ('APIH_Proyectos', 'PRJ-802', 'p1.{"id":"PRJ-802","titulo":"SECRETO-B","area":"B","lider":"Beto","tipo":"Proyecto","fase":"Ejecución","estado":"En curso","rag":"Verde","deps":[]}'),
 ('APIH_Comites', 'COM-9', 'p1.{"id":"COM-9","estado":"Programado","fecha":"2026-11-05","acciones":[]}');
select public.apih_guardar_hito(null, '{"ini":"PRJ-801","nombre":"Hito movible","fase":"Ejecución","fecha":"2026-11-20","resp":"Eva"}'::jsonb);
select public.apih_comentar('PRJ-802', 'nota SECRETO-B');
select public.apih_guardar_iniciativa('PRJ-801', null, '{"presupuesto":222222}'::jsonb);
select public.apih_registrar_consumo('PRJ-801', 33333);
create temp table h129 as select id from public.registros where lista = 'APIH_Hitos';
grant select on h129 to authenticated;

set local role authenticated;
-- SEC-01
select pg_temp.como('lea129@test.cl');
select pg_temp.ok(pg_temp.ve('APIH_Bitacora', '%SECRETO-B%') = 0, 'SEC-01: la bitácora de otra área no se ve');
select pg_temp.ok(pg_temp.ve('APIH_Bitacora', '%PRJ-801%') > 0, 'SEC-01: la bitácora propia sí se ve');
-- SEC-02
select pg_temp.como('eda129@test.cl');
select pg_temp.ok(not exists (select 1 from public.registros_v where datos ~ '123456|222222|33333|11111|98765|123\.456|222\.222|33\.333|11\.111'), 'SEC-02: ningún monto en lo que lee quien no tiene permiso');
select pg_temp.ok(pg_temp.ve('APIH_Bitacora', '%Presupuesto: (reservado)%') = 1, 'SEC-02: se sabe que hubo un cambio, sin cifras');
select pg_temp.falla($$select public.apih_confirmar_consumo('PRJ-801')$$, 'SEC-02: confirmar consumo exige permiso de montos', 'montos');
select pg_temp.ok((public.apih_importar_proyecto('PRJ-801', '{"formato":"apih-proyecto-archivo","proyecto_id":"PRJ-801","proyecto":{"presupuesto":8,"gastado":9}}'::jsonb, true))::text !~ '222222|33333|222\.222|33\.333', 'SEC-02: la vista previa no muestra montos anteriores');
select public.apih_guardar_iniciativa('PRJ-801', null, '{"presupuesto":42,"titulo":"Propio"}'::jsonb);
select pg_temp.como('adm129@test.cl');
select pg_temp.ok((select substr(datos, 4)::jsonb ->> 'presupuesto' from public.registros_v where id = 'PRJ-801') = '222222', 'SEC-02: sin permiso no se escriben montos');
select pg_temp.ok(pg_temp.ve('APIH_Bitacora', '%→ 42%') = 0 and pg_temp.ve('APIH_Bitacora', '%123456 → 222222%') = 1, 'SEC-02: con permiso se conserva el detalle y no hay cambios que no ocurrieron');
-- SEC-05
select pg_temp.como('lea129@test.cl');
select pg_temp.falla($$select public.apih_guardar_compromiso(null, '{"texto":"x","resp":"y","limite":"2026-11-10"}'::jsonb)$$, 'SEC-05: un lector no crea compromisos sin iniciativa', 'sin permiso');
select pg_temp.falla($$select public.apih_guardar_decision(null, '{"titulo":"x","tipo":"Mantener","limite":"2026-11-10"}'::jsonb)$$, 'SEC-05: un lector no crea decisiones sin iniciativa', 'sin permiso');
select pg_temp.como('eda129@test.cl');
select pg_temp.ok((public.apih_guardar_compromiso(null, '{"texto":"global","resp":"y","limite":"2026-11-10"}'::jsonb)) is not null, 'SEC-05: un editor sí');
-- SEC-07
select pg_temp.falla($$select public.apih_recordar_avance('PRJ-802')$$, 'SEC-07: recordatorio fuera de alcance', 'no existe');
select pg_temp.falla($$select public.apih_accion_recuperacion('PRJ-802')$$, 'SEC-07: acción fuera de alcance', 'no existe');
reset role;
update public.registros set datos = 'p1.{"hoyFija":"2026-10-28","readOnly":true}' where lista = 'APIH_Config' and id = 'cfg';
set local role authenticated;
select pg_temp.falla($$select public.apih_recordar_avance('PRJ-801')$$, 'SEC-07: congelado no registra recordatorios', 'solo lectura');
reset role;
update public.registros set datos = 'p1.{"hoyFija":"2026-10-28"}' where lista = 'APIH_Config' and id = 'cfg';
set local role authenticated;
-- SEC-06
select pg_temp.como('adm129@test.cl');
select public.apih_guardar_iniciativa('PRJ-801', null, '{"titulo":"Propio","areaArr":["B"]}'::jsonb);
select pg_temp.como('eda129@test.cl');
select pg_temp.ok(pg_temp.ve('APIH_Hitos', '%Hito movible%') = 0 and pg_temp.ve('APIH_Bitacora', '%PRJ-801%') = 0, 'SEC-06: al cambiar de área, el anterior deja de ver hitos y bitácora');
select pg_temp.falla($$select public.apih_hito_estado((select id from h129), true)$$, 'SEC-06: ni modificarlos', 'sin permiso');
select pg_temp.como('edb129@test.cl');
select pg_temp.ok(pg_temp.ve('APIH_Hitos', '%Hito movible%') = 1, 'SEC-06: el área nueva sí los ve');
select pg_temp.ok((public.apih_hito_estado((select id from h129), true)) is not null, 'SEC-06: y los edita');
-- eliminación: el título no queda en la bitácora común
select pg_temp.como('adm129@test.cl');
select public.apih_eliminar_iniciativa('PRJ-802');
select pg_temp.como('lea129@test.cl');
select pg_temp.ok(pg_temp.ve('APIH_Bitacora', '%SECRETO-B%') = 0, 'SEC-01: eliminar una iniciativa no publica su bitácora ni su título');
rollback;
