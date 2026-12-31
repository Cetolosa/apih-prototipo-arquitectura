-- Hallazgos R1, R2, R3, R5, R7 (I01, I02, I04, I05)
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.rechaza(q text, patron text, m text) returns void language plpgsql as
$$ declare e text; begin begin execute q; exception when others then e := sqlerrm; end; if e is null or e !~ patron then raise exception 'FALLA: % (%)', m, coalesce(e, 'sin error'); end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.j(p_id text) returns jsonb language sql as
$$ select substr(datos,4)::jsonb from public.registros_v where id = p_id $$;
create or replace function pg_temp.cfg(p jsonb) returns text language sql as
$$ select format('select public.apih_guardar_ajuste(''cfg'', %L::jsonb, %L)', p, (select to_jsonb(actualizado) #>> '{}' from public.registros_v where lista = 'APIH_Config' and id = 'cfg')) $$;
delete from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas','APIH_Riesgos','APIH_Hitos','APIH_Cambios','APIH_Comites','APIH_Config');
delete from public.perfiles where email in ('adm@test.cl','otro@test.cl','per@test.cl');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_montos) values ('adm@test.cl','Ada Administra','admin','Administra','{}',true), ('otro@test.cl','Omar Otro','admin','Administra','{}',false),
  ('per@test.cl','Pía Perfil','editor','Colaborador','{Solo,BISE,Zeta}',false);
insert into public.registros(lista, id, datos) values
 ('APIH_Config','cfg','p1.{"hoyFija":"2026-10-28","areas":["BISE","Zeta","Solo","Libre","Transversal"],"metodo":{"fasesProp":["Recepción","Evaluación","Caso de Negocio","Aprobación"],"fasesPrj":["Planificación","Diseño","Ejecución","Transición","Cierre"],"tipos":[]}}'),
 ('APIH_Proyectos','PRJ-001','p1.{"id":"PRJ-001","titulo":"Uno","area":"BISE,Zeta","tipo":"Proyecto","fase":"Ejecución","estado":"En curso","rag":"Verde","lider":"Ada Administra","deps":[],"presupuesto":1000,"inicioPlan":"2026-10-01","finPlan":"2027-03-31","subfases":[{"id":"PRJ-001-SF1","nombre":"Pruebas","fase":"Planificación","inicio":"2026-10-01","fin":"2026-10-02","resp":""},{"id":"PRJ-001-SF2","nombre":"pruebas ","fase":"Diseño","inicio":"2026-10-03","fin":"2026-10-04","resp":""}]}'),
 ('APIH_Hitos','HIT-001','p1.{"id":"HIT-001","ini":"PRJ-001","nombre":"H","fase":"Ejecución","fecha":"2026-11-05","completado":false}');
begin; set local role authenticated; select pg_temp.como('adm@test.cl');
-- R3
select pg_temp.rechaza(pg_temp.cfg(pg_temp.j('cfg') || '{"areas":["BISE","Solo","Libre","Transversal"]}'), 'no se puede quitar el área «Zeta»', 'R3: área usada dentro de «BISE,Zeta»');
select pg_temp.rechaza(pg_temp.cfg(pg_temp.j('cfg') || '{"areas":["BISE","Zeta","Libre","Transversal"]}'), 'persona\(s\) con esa área', 'R3: área asignada a un perfil');
-- R5
select pg_temp.rechaza($$select public.apih_fase_cascada('eliminar', 'Diseño', 'Planificación')$$, 'renombra una antes', 'R5: eliminar fase no fusiona subfases homónimas');
select pg_temp.ok(pg_temp.j('PRJ-001') -> 'subfases' -> 1 ->> 'fase' = 'Diseño' and pg_temp.j('cfg') #> '{metodo,fasesPrj}' ? 'Diseño', 'R5: nada cambió');
-- R7
select pg_temp.ok((r ->> 'ok')::int = 1 and r ->> 'omitidos' ~ 'fila repetida' and jsonb_array_length(r -> 'errores') = 0, 'R7: fila repetida informada como repetida: ' || r::text)
  from (select public.apih_cargar_lote('x', null, '[{"k":"hito","id":"HIT-001","datos":{"fecha":"2026-11-08"},"antes":{"fecha":"2026-11-05"}},{"k":"hito","id":"HIT-001","datos":{"fecha":"2026-11-09"},"antes":{"fecha":"2026-11-05"}}]'::jsonb, true) r) q;
-- R2
create temp table imp on commit drop as select public.apih_importar_iniciativas($$[
 {"titulo":"Pausada sin motivo","estado":"Pausado"},
 {"titulo":"Finalizada","estado":"Finalizado"},
 {"titulo":"Pausada","estado":"Pausado","estadoMotivo":"Presupuesto","estadoRev":"2026-12-01","clasif":"Estratégico","gasto":"CAPEX","contrato":"Con contrato","ahorroReal":40,"problema":"Lento","objetivos":"Rápido","usuarios":"Operación","solicitante":"Ana","score":{"valor":3},"tipoIni":"Nada","raro":1,
  "hitos":[{"nombre":"H","peso":20,"extra":"x","completado":"si"}],"riesgos":[{"desc":"R","otro":"y"}]}]$$::jsonb) r;
select pg_temp.ok(jsonb_array_length(r -> 'creadas') = 1 and r ->> 'avisos' ~ 'Pausada sin motivo: no se importó' and r ->> 'avisos' ~ 'Finalizada: no se importó', 'R2: estado que no se puede fijar no entra') from imp;
select pg_temp.ok(j @> '{"estado":"Pausado","estadoMotivo":"Presupuesto","estadoRev":"2026-12-01","clasif":"Estratégico","gasto":"CAPEX","contrato":"Con contrato","ahorroReal":40,"problema":"Lento","objetivos":"Rápido","usuarios":"Operación","solicitante":"Ana","score":{"valor":3}}', 'R2: estado y ficha se conservan: ' || j::text)
  from (select pg_temp.j(r -> 'creadas' -> 0 ->> 'id') j from imp) q;
select pg_temp.ok(r ->> 'avisos' ~ '«raro» no se importa' and r ->> 'avisos' ~ '«extra» no se importa' and r ->> 'avisos' ~ '«otro» no se importa' and r ->> 'avisos' ~ '«tipoIni» con un valor no válido' and r ->> 'avisos' ~ '«completado» con un valor', 'R2: lo descartado se informa') from imp;
select pg_temp.ok(exists (select 1 from public.registros_v where lista = 'APIH_Hitos' and substr(datos,4)::jsonb @> '{"nombre":"H","peso":20}' and substr(datos,4)::jsonb ->> 'ini' = r -> 'creadas' -> 0 ->> 'id'), 'R2: peso del hito') from imp;
-- R1
select public.apih_solicitar_cambio('PRJ-001', 'Presupuesto', 'original', 'm', '', null, 2000);
select public.apih_guardar_cambio('CHG-001', '{"desc":" corregida "}', '{"desc":"original"}');
select pg_temp.ok(pg_temp.j('CHG-001') @> '{"desc":"corregida","pNue":2000,"estado":"Solicitado"}', 'R1: la edición queda guardada');
select pg_temp.ok(pg_temp.j('CHG-001') ->> 'moneda' = 'CLP', 'integración: la solicitud conserva la moneda de su iniciativa');
reset role;
insert into public.registros(lista, id, datos) values ('APIH_Proyectos','PRJ-090','p1.{"id":"PRJ-090","titulo":"En dólares","area":"Solo","tipo":"Proyecto","fase":"Ejecución","estado":"En curso","rag":"Verde","lider":"Ada Administra","deps":[],"moneda":"USD","presupuesto":100,"inicioPlan":"2026-10-01","finPlan":"2027-03-31"}');
set local role authenticated; select pg_temp.como('adm@test.cl');
select pg_temp.rechaza($$select public.apih_guardar_cambio('CHG-001', '{"ini":"PRJ-090"}')$$, 'ingresa el monto en USD', 'S1: un monto en CLP no pasa a USD');
select pg_temp.ok((public.apih_finanzas(array['PRJ-090'], '') #>> '{items,PRJ-090,ejec}') is null, 'S4: sin gasto registrado no hay ejecución');
select pg_temp.como('per@test.cl');   -- sin montos: conserva el monto propuesto
select public.apih_guardar_cambio('CHG-001', '{"motivo":"otro","pNue":0}', '{"motivo":"m","pNue":0}');
select pg_temp.ok(pg_temp.j('CHG-001') ->> 'motivo' = 'otro', 'R1: edita quien no ve montos');
select pg_temp.rechaza($$select public.apih_guardar_cambio('CHG-001', '{"pNue":5}')$$, 'sin permiso para proponer montos', 'R1: sin montos no propone');
select pg_temp.como('adm@test.cl');
select pg_temp.ok((pg_temp.j('CHG-001') ->> 'pNue')::numeric = 2000, 'R1: monto intacto');
select pg_temp.rechaza($$select public.apih_guardar_cambio('CHG-001', '{"desc":"x"}', '{"desc":"original"}')$$, 'otra persona cambió «desc»', 'R1: edición sobre versión vieja');
select pg_temp.rechaza($$select public.apih_guardar_cambio('CHG-001', '{"desc":""}')$$, 'indica qué cambia', 'R1: mismas reglas que al registrar');
select pg_temp.rechaza($$select public.apih_guardar_cambio('CHG-001', '{"fNue":"2026-09-01"}')$$, 'anterior al inicio plan', 'R1: fecha inválida');
select pg_temp.rechaza($$select public.apih_resolver_cambio('CHG-001', 'Aprobado', '', '{"desc":"original"}')$$, 'otra persona cambió «desc»', 'R1: no se resuelve algo distinto de lo visto');
select public.apih_resolver_cambio('CHG-001', 'Rechazado', 'no', '{"desc":"corregida"}');
select pg_temp.rechaza($$select public.apih_guardar_cambio('CHG-001', '{"desc":"x"}')$$, 'ya resuelta', 'R1: resuelta no se edita');
select public.apih_solicitar_cambio('PRJ-001', 'Fecha', 'f', 'm', '', '2027-04-30', 0);
select public.apih_guardar_cambio('CHG-002', '{"fNue":"2027-05-31"}');
select pg_temp.ok(pg_temp.j('CHG-002') @> '{"fNue":"2027-05-31","fAnt":"2027-03-31"}', 'R1: nueva fecha toma la referencia vigente');
rollback;
