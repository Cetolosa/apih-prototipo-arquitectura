-- H07 / I05: dos personas sobre la misma versión; la segunda recibe conflicto y no sobrescribe
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.conflicto(q text, m text) returns void language plpgsql as
$$ declare e boolean := false; begin begin execute q; exception when sqlstate 'PT409' then e := true; end; if not e then raise exception 'FALLA: % (no hubo conflicto)', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.j(p_id text) returns jsonb language sql as
$$ select substr(datos,4)::jsonb from public.registros_v where id = p_id $$;
create or replace function pg_temp.ver(p_id text) returns text language sql as
$$ select to_jsonb(actualizado) #>> '{}' from public.registros_v where lista = 'APIH_Config' and id = p_id $$;
delete from public.registros where lista in ('APIH_Proyectos','APIH_Riesgos','APIH_Hitos','APIH_Comites','APIH_Config');
delete from public.perfiles where email in ('adm@test.cl','otro@test.cl');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_montos) values ('adm@test.cl','Ada Administra','admin','Administra','{}',true), ('otro@test.cl','Omar Otro','admin','Administra','{}',true);
insert into public.registros(lista, id, datos) values
 ('APIH_Config','cfg','p1.{"hoyFija":"2026-10-28"}'),
 ('APIH_Proyectos','PRJ-001','p1.{"id":"PRJ-001","titulo":"Uno","area":"A","tipo":"Proyecto","fase":"Ejecución","estado":"En curso","rag":"Verde","lider":"Ada Administra","deps":[],"gastado":100,"presupuesto":1000,"inicioPlan":"2026-10-01","finPlan":"2027-03-31"}'),
 ('APIH_Riesgos','RSK-001','p1.{"id":"RSK-001","ini":"PRJ-001","desc":"Corte","cat":"Técnico","mit":"Plan","prob":2,"imp":2,"estado":"Abierto"}'),
 ('APIH_Comites','COM-001','p1.{"id":"COM-001","nombre":"C","fecha":"2026-11-01","estado":"Programado","participantes":[{"n":"Ada","asistio":false}],"temas":[{"t":"Uno","ini":null,"notas":""},{"t":"Dos","ini":null,"notas":""}],"acciones":[],"compromisos":[],"decisiones":[]}');
begin; set local role authenticated;
select pg_temp.como('adm@test.cl');
-- registro: campo distinto entra, el mismo campo no
select public.apih_guardar_riesgo('RSK-001', '{"prob":4}'::jsonb, '{"prob":2}'::jsonb);
select pg_temp.como('otro@test.cl');
select public.apih_guardar_riesgo('RSK-001', '{"imp":5}'::jsonb, '{"imp":2}'::jsonb);
select pg_temp.conflicto($$select public.apih_guardar_riesgo('RSK-001', '{"prob":1}'::jsonb, '{"prob":2}'::jsonb)$$, 'riesgo: la segunda no sobrescribe');
select pg_temp.ok(pg_temp.j('RSK-001') @> '{"prob":4,"imp":5}', 'riesgo: quedan los dos cambios que no chocan');
select public.apih_guardar_iniciativa('PRJ-001', null, '{"titulo":"Dos"}'::jsonb, '{"titulo":"Uno"}'::jsonb);
select pg_temp.conflicto($$select public.apih_guardar_iniciativa('PRJ-001', null, '{"titulo":"Tres"}'::jsonb, '{"titulo":"Uno"}'::jsonb)$$, 'ficha: conflicto');
select pg_temp.conflicto($$select public.apih_cargar_lote('x', 'PRJ-001', '[{"k":"riesgo","id":"RSK-001","datos":{"prob":3},"antes":{"prob":2}}]'::jsonb) where false
  union all select public.apih_guardar_riesgo('RSK-001', '{"prob":3}'::jsonb, '{"prob":2}'::jsonb)$$, 'riesgo: repetir sigue en conflicto');
select pg_temp.ok((public.apih_cargar_lote('x', 'PRJ-001', '[{"k":"riesgo","id":"RSK-001","datos":{"prob":3},"antes":{"prob":2}}]'::jsonb) ->> 'ok')::int = 0 and pg_temp.j('RSK-001') ->> 'prob' = '4', 'carga: la fila atrasada se informa y no entra');
-- consumo
select public.apih_registrar_consumo('PRJ-001', 200, null, '{"gastado":100}'::jsonb);
select pg_temp.conflicto($$select public.apih_registrar_consumo('PRJ-001', 300, null, '{"gastado":100}'::jsonb)$$, 'consumo: conflicto');
select pg_temp.conflicto($$select public.apih_confirmar_consumo('PRJ-001', '{"gastado":100,"presupuesto":1000}'::jsonb)$$, 'confirmar consumo: no confirma otra cifra');
select pg_temp.ok(pg_temp.j('PRJ-001') ->> 'gastado' = '200', 'consumo: intacto');
-- comité
select public.apih_comite_quitar('COM-001', 'temas', '0', '{"t":"Uno","ini":"","notas":""}'::jsonb);
select pg_temp.conflicto($$select public.apih_comite_quitar('COM-001', 'temas', '0', '{"t":"Uno","ini":"","notas":""}'::jsonb)$$, 'comité: no quita otro tema');
select public.apih_comite_marcar('COM-001', 'participantes', '0', true);
create temp table v on commit drop as select actualizado a from public.registros_v where id = 'COM-001';
select public.apih_comite_marcar('COM-001', 'participantes', '0', true);
select pg_temp.ok((select actualizado from public.registros_v where id = 'COM-001') = (select a from v), 'casilla ya marcada: no reescribe');
-- hoja de ruta
select public.apih_hoja_ruta_guardar('PRJ-001', '{"generado":{"foco":"nuevo"}}'::jsonb, '{"gen":{"foco":null}}'::jsonb);
select pg_temp.conflicto($$select public.apih_hoja_ruta_guardar('PRJ-001', '{"generado":{"foco":"viejo"}}'::jsonb, '{"gen":{"foco":null}}'::jsonb)$$, 'texto generado: no reemplaza uno más nuevo');
select public.apih_hoja_ruta_guardar('PRJ-001', '{"final":{"foco":"a mano"}}'::jsonb, '{"final":{"foco":"nuevo"}}'::jsonb);
select pg_temp.conflicto($$select public.apih_hoja_ruta_guardar('PRJ-001', '{"final":{"foco":"otro"}}'::jsonb, '{"final":{"foco":"nuevo"}}'::jsonb)$$, 'texto editado: conflicto');
select pg_temp.ok(pg_temp.j('PRJ-001') #>> '{ruta,fin,foco}' = 'a mano', 'texto editado: intacto');
-- fechas de fases y «fijar fechas» con pantalla atrasada
create temp table ff on commit drop as select public.apih_fases_fechas('PRJ-001') x;
select public.apih_fases_fechas('PRJ-001');
select pg_temp.ok(pg_temp.j('PRJ-001') -> 'fasesFechas' = (select x -> 'fasesFechas' from ff), 'fijar fechas: repetirlo conserva las explícitas');
select pg_temp.conflicto($$select public.apih_fases_fechas('PRJ-001', (select x -> 'fasesFechas' from ff) || '{"Cierre":{"ini":"2027-03-20","fin":"2027-04-30"}}'::jsonb, '{"fasesFechas":null,"inicioPlan":"2026-10-01","finPlan":"2027-03-31"}'::jsonb)$$, 'fechas de fases: conflicto');
-- usuario
select public.apih_guardar_usuario('otro@test.cl', '{"appRol":"Administra","cargo":"Jefe"}'::jsonb, '{"cargo":""}'::jsonb);
select pg_temp.conflicto($$select public.apih_guardar_usuario('otro@test.cl', '{"appRol":"Administra","cargo":"Gerente"}'::jsonb, '{"cargo":""}'::jsonb)$$, 'usuario: conflicto');
-- ajustes compartidos: versión obligatoria al reemplazar
select public.apih_guardar_ajuste('eventos', '[1]'::jsonb, '');
create temp table e on commit drop as select pg_temp.ver('eventos') v;
select pg_temp.como('adm@test.cl');
select public.apih_guardar_ajuste('eventos', '[2]'::jsonb, (select v from e));
select pg_temp.como('otro@test.cl');
select pg_temp.conflicto($$select public.apih_guardar_ajuste('eventos', '[3]'::jsonb, (select v from e))$$, 'ajuste: versión atrasada');
select pg_temp.conflicto($$select public.apih_guardar_ajuste('eventos', '[3]'::jsonb)$$, 'ajuste: sin versión no reemplaza');
select pg_temp.conflicto($$select public.apih_guardar_ajuste('eventos', '[3]'::jsonb, '')$$, 'ajuste: creado por otra persona entretanto');
select public.apih_guardar_ajuste('eventos', '[2]'::jsonb);
select pg_temp.ok(pg_temp.j('eventos') = '[2]'::jsonb, 'ajuste: intacto, y repetir lo mismo no es conflicto');
select public.apih_guardar_ajuste('psnap:PRS-1', '{"a":1}'::jsonb, '');
select pg_temp.conflicto($$select public.apih_guardar_ajuste('psnap:PRS-1', '{"a":2}'::jsonb, '')$$, 'copia de presentación: no se pisa');
select public.apih_ajustar_paso('PRJ-001:x', 15);
select public.apih_ajustar_paso('PRJ-001:y', 30);
select pg_temp.ok(pg_temp.j('cfgU:otro@test.cl') #> '{v,sem,aj}' = '{"PRJ-001:x":15,"PRJ-001:y":30}'::jsonb, 'comandos propios de preferencias: sin versión, se conservan');
select pg_temp.ok(not has_function_privilege('public.apih_guardar_riesgo__i(text,jsonb)', 'execute'), 'la función sin control no queda expuesta');
rollback;

-- R4: completar con archivo no pisa lo escrito después de la vista previa
begin; set local role authenticated;
select pg_temp.como('adm@test.cl');
create temp table ar on commit drop as select '{"formato":"apih-proyecto-archivo","proyecto_id":"PRJ-001","proyecto":{"resumen":"del archivo"}}'::jsonb a;
create temp table pv on commit drop as select public.apih_importar_proyecto('PRJ-001', a, true) x from ar;
select public.apih_guardar_iniciativa('PRJ-001', null, '{"resumen":"de otra persona"}'::jsonb);
select pg_temp.conflicto($$select public.apih_importar_proyecto('PRJ-001', (select a from ar), false, (select x ->> 'version' from pv))$$, 'archivo: cambió tras la vista previa');
select pg_temp.ok(pg_temp.j('PRJ-001') ->> 'resumen' = 'de otra persona', 'archivo: lo escrito entretanto se conserva');
select pg_temp.ok((select (public.apih_importar_proyecto('PRJ-001', a, false, public.apih_importar_proyecto('PRJ-001', a, true) ->> 'version') ->> 'ok')::int from ar) = 1 and pg_temp.j('PRJ-001') ->> 'resumen' = 'del archivo', 'archivo: con vista previa vigente entra');
rollback;
