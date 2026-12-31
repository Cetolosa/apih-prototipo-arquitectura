-- Entrega 4.1 · importaciones y duplicados (I03, I04) y paridad de H23, H24, H25, H26, H27, H29, H30, H34
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.q(p_lista text, p_id text) returns jsonb language sql security definer as $$ select substr(datos, 4)::jsonb from public.registros where lista = p_lista and id = p_id $$;
create or replace function pg_temp.n(p_lista text) returns int language sql security definer as $$ select count(*)::int from public.registros where lista = p_lista $$;
delete from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas','APIH_Hitos','APIH_Riesgos','APIH_Bitacora','APIH_Cambios');
delete from public.registros where lista = 'APIH_Config' and id like 'cfg%';
insert into public.perfiles (email, nombre, rol, app_rol, areas) values ('adm@test.cl','Ada Administra','admin','Administra','{}') on conflict (email) do nothing;
insert into public.registros(lista, id, datos) values
 ('APIH_Config','cfg','p1.{"hoyFija":"2026-10-28","metodo":{"tipos":[{"id":"T1","nombre":"T","hitos":[{"n":"ACTA ","fase":"Ejecución","dias":1},{"n":"Otro","fase":"Ejecución","dias":2}]}]}}'),
 ('APIH_Proyectos','PRJ-001','p1.{"id":"PRJ-001","titulo":"P","area":"TI","tipo":"Proyecto","fase":"Ejecución","estado":"En curso","rag":"Verde","lider":"Ada Administra","inicioPlan":"2026-10-01","finPlan":"2027-03-31","presupuesto":1000,"deps":[]}'),
 ('APIH_Hitos','HIT-001','p1.{"id":"HIT-001","ini":"PRJ-001","nombre":"Acta","fase":"Ejecución","fecha":"2026-11-05","completado":true,"fechaReal":"2026-10-20"}');

begin; set local role authenticated; select pg_temp.como('adm@test.cl');
-- H23
select pg_temp.ok(public.apih_hito_estado('HIT-001', true) ->> 'fechaReal' = '2026-10-20', 'H23 repetir la confirmación conserva la fecha real');
-- carga por lote: vista previa = guardado
create temp table items on commit drop as select jsonb_build_array(
  '{"k":"hito","id":null,"datos":{"ini":"PRJ-001","nombre":" acta ","fase":"Ejecución","fecha":"2027-01-15"}}'::jsonb,
  '{"k":"hito","id":null,"datos":{"ini":"PRJ-001","nombre":"Piloto","fase":"Ejecución","fecha":"2027-01-15"}}'::jsonb,
  '{"k":"hito","id":null,"datos":{"ini":"PRJ-001","nombre":"PILOTO","fase":"Ejecución","fecha":"2027-01-15"}}'::jsonb,
  '{"k":"hito","id":null,"datos":{"ini":"PRJ-001","nombre":"Acta","fase":"Cierre","fecha":"2027-01-15"}}'::jsonb,
  '{"k":"riesgo","id":null,"datos":{"ini":"PRJ-001","desc":"Atraso","prob":2,"imp":2}}'::jsonb,
  '{"k":"riesgo","id":null,"datos":{"ini":"PRJ-001","desc":"atraso ","prob":2,"imp":2}}'::jsonb,
  '{"k":"hito","id":"HIT-001","datos":{"fechaReal":"2026-10-10"}}'::jsonb,
  '{"k":"hito","id":"HIT-001","datos":{"fecha":"2026-11-06"}}'::jsonb,
  '{"k":"hito","id":"HIT-001","datos":{"fecha":"2026-12-24"}}'::jsonb) j;
create temp table pre on commit drop as select public.apih_cargar_lote('x', 'PRJ-001', (select j from items), true) r;
select pg_temp.ok(pg_temp.n('APIH_Hitos') = 1 and pg_temp.n('APIH_Riesgos') = 0 and pg_temp.n('APIH_Bitacora') = 0, 'I04 la vista previa del lote no guarda nada');
create temp table res on commit drop as select public.apih_cargar_lote('x', 'PRJ-001', (select j from items)) r;
select pg_temp.ok((select r - 'vistaPrevia' from res) = (select r - 'vistaPrevia' from pre), 'I04 el lote informa igual en vista previa y guardado');
select pg_temp.ok((select (r ->> 'ok')::int = 4 and jsonb_array_length(r -> 'omitidos') = 5 from res), 'I03 repetidos en el archivo y contra lo vigente se omiten; otra fase entra');
select pg_temp.ok(pg_temp.n('APIH_Hitos') = 3 and pg_temp.n('APIH_Riesgos') = 1, 'I03 solo se crean los legítimos');
select pg_temp.ok(pg_temp.q('APIH_Hitos', 'HIT-001') ->> 'fechaReal' = '2026-10-20' and pg_temp.q('APIH_Hitos', 'HIT-001') ->> 'fecha' = '2026-11-06', 'H25 la fecha real no se importa; la primera fila manda');
select pg_temp.ok((public.apih_cargar_lote('x', 'PRJ-001', (select j from items)) ->> 'ok')::int <= 1, 'reimportar no duplica');
rollback;

-- completar con archivo
begin; set local role authenticated; select pg_temp.como('adm@test.cl');
create temp table a on commit drop as select '{"formato":"apih-proyecto-archivo","proyecto_id":"PRJ-001","proyecto":{"titulo":"Nuevo","rag":"Morado"},
  "hitos":[{"id":"HIT-001","fechaReal":"2026-10-10"},{"nombre":"Piloto","fase":"Ejecución","fecha":"2027-01-15"},{"nombre":" piloto ","fase":"Ejecución","fecha":"2027-01-15"},{"nombre":"Piloto","fase":"Cierre","fecha":"2027-01-20"},{"id":"HIT-001","nombre":"Uno"},{"id":"HIT-001","nombre":"Dos"},"basura"],
  "subfases":[{"nombre":"S","fase":"Ejecución"},{"nombre":"S","fase":"Ejecución"}]}'::jsonb j;
create temp table pre on commit drop as select public.apih_importar_proyecto('PRJ-001', (select j from a), true) r;
create temp table res on commit drop as select public.apih_importar_proyecto('PRJ-001', (select j from a), false) r;
select pg_temp.ok((select r -> 'cambios' from res) = (select r -> 'cambios' from pre) and (select (r -> 'omitidos') || (r -> 'errores') from res) = (select r -> 'omitidos' from pre), 'I04 archivo: vista previa = guardado');
select pg_temp.ok((select r ->> 'cambios' !~ 'fechaReal|rag' from res), 'H25/H27 no se anuncia lo que no se guarda');
select pg_temp.ok((select r ->> 'omitidos' from res) ~ 'fechaReal 2026-10-10 no se importa' and (select r ->> 'omitidos' from res) ~ 'Ficha rag', 'H25/H27 lo no aplicado va en omitidos');
select pg_temp.ok(pg_temp.n('APIH_Hitos') = 3, 'H26 nombre + fase: repetido una vez, otra fase es otro hito');
select pg_temp.ok((select r ->> 'omitidos' from res) ~ 'Hito HIT-001: fila repetida' and (select r ->> 'omitidos' from res) ~ 'no es un registro' and (select r ->> 'omitidos' from res) ~ 'Subfase «S»: fila repetida', 'filas repetidas o ilegibles se informan');
select pg_temp.ok(jsonb_array_length(pg_temp.q('APIH_Proyectos', 'PRJ-001') -> 'subfases') = 1, 'una sola subfase');
rollback;

-- importar iniciativas
begin; set local role authenticated; select pg_temp.como('adm@test.cl');
create temp table a on commit drop as select jsonb_build_array(x, x || '{"titulo":" nueva"}'::jsonb, '{"titulo":"p"}'::jsonb) j from (select
  ('{"tipo":"Proyecto","titulo":"Nueva","area":"TI","lider":"Ada Administra","avance":500,"deps":["PRJ-999"],"sponsor":"O''Higgins <x>","tags":["ok",5],
  "hitos":[{"nombre":"Acta","fase":"Ejecución","fecha":"2027-01-10"},{"nombre":"ACTA","fase":"Ejecución"},{"nombre":"Acta","fase":"Cierre"},{"fecha":"2027-01-01"},{"nombre":"Res","resp":"D''Angelo","dias":"muchos","fechaReal":"ayer"}],
  "riesgos":[{"desc":"Atraso"},{"desc":"atraso"},{"desc":"Atraso de red","dueno":"a<b","prob":9,"fRev":"2027-13-40"}]}')::jsonb x) s;
create temp table pre on commit drop as select public.apih_importar_iniciativas((select j from a), true) r;
select pg_temp.ok(pg_temp.n('APIH_Proyectos') = 1 and pg_temp.n('APIH_Hitos') = 1, 'I04 la vista previa de iniciativas no guarda nada');
create temp table res on commit drop as select public.apih_importar_iniciativas((select j from a)) r;
select pg_temp.ok((select r - 'vistaPrevia' from res) = (select r - 'vistaPrevia' from pre), 'I04 iniciativas: vista previa = guardado');
select pg_temp.ok((select (r ->> 'hitos')::int = 3 and (r ->> 'riesgos')::int = 2 and r -> 'omitidas' = '["nueva","p"]' from res), 'I03 repetidos dentro de la iniciativa y por título se omiten');
select pg_temp.ok((select r ->> 'avisos' from res) ~ 'repetido en Ejecución' and (select r ->> 'avisos' from res) ~ 'riesgo «atraso» repetido' and (select r ->> 'avisos' from res) ~ 'sin nombre'
  and (select r ->> 'avisos' from res) ~ '«sponsor» con un valor no válido' and (select r ->> 'avisos' from res) ~ '«tags» trae elementos' and (select r ->> 'avisos' from res) ~ 'hito «Res»: «resp»' and (select r ->> 'avisos' from res) ~ '«dias»' and (select r ->> 'avisos' from res) ~ '«dueno»' and (select r ->> 'avisos' from res) ~ '«prob»' and (select r ->> 'avisos' from res) ~ '«fRev»' and (select r ->> 'avisos' from res) ~ '«avance» con un valor no válido' and (select r ->> 'avisos' from res) ~ 'PRJ-999 no existe', 'todo valor descartado se informa (apóstrofo, <>, número o fecha inválidos)');
rollback;

-- H24, H29, H30, H34, plantillas
begin; set local role authenticated; select pg_temp.como('adm@test.cl');
do $$ begin
  begin perform public.apih_guardar_iniciativa(null, 'Proyecto', '{"titulo":"N","lider":"Ada Administra","area":"TI","motivoAlta":"u","inicioPlan":"2026-10-01","finPlan":"2026-10-02"}'); raise exception 'FALLA: H24 alta';
  exception when others then if sqlerrm !~ 'no alcanza' then raise; end if; raise notice 'ok  H24 alta con plan corto rechazada'; end;
  begin perform public.apih_guardar_iniciativa('PRJ-001', null, '{"finPlan":"2026-10-03"}'); raise exception 'FALLA: H24 edición';
  exception when others then if sqlerrm !~ 'no alcanza' then raise; end if; raise notice 'ok  H24 edición con plan corto rechazada'; end;
end $$;
reset role;   -- la plantilla es interna: la aplican el alta y la aprobación
select pg_temp.ok(public.apih_plantilla_hitos('PRJ-001', 'T', array['Ejecución'], '2026-11-01', '') = 1, 'plantilla: no duplica por mayúsculas o espacios');
set local role authenticated;
create temp table c on commit drop as select public.apih_solicitar_cambio('PRJ-001', 'Presupuesto', 'x', 'y', '', null, 1200) a, public.apih_solicitar_cambio('PRJ-001', 'Presupuesto', 'x', 'y', '', null, 1400) b;
select public.apih_resolver_cambio((select a ->> 'id' from c), 'Aprobado');
do $$ begin
  begin perform public.apih_resolver_cambio((select b ->> 'id' from c), 'Aprobado'); raise exception 'FALLA: H29';
  exception when others then if sqlerrm !~ 'era 1000 y hoy es 1200' then raise; end if; raise notice 'ok  H29 cambio obsoleto queda pendiente'; end;
end $$;
select pg_temp.ok((select string_agg(datos, ' ') from public.registros_v where lista = 'APIH_Bitacora') ~ 'línea base no se modifica', 'H30 la bitácora no afirma que cambió la línea base');
rollback;

-- H34: el cierre se evalúa con todas las filas
delete from public.registros where lista = 'APIH_Hitos';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"fase":"Cierre","resultadoNota":"Resultado alcanzado y documentado"}')::text where lista = 'APIH_Proyectos' and id = 'PRJ-001';
begin; set local role authenticated; select pg_temp.como('adm@test.cl');
select public.apih_cargar_lote('x', 'PRJ-001', '[{"k":"hito","id":null,"datos":{"ini":"PRJ-001","nombre":"Cierre","fase":"Cierre","fecha":"2026-11-05","completado":true}},{"k":"hito","id":null,"datos":{"ini":"PRJ-001","nombre":"Pendiente","fase":"Cierre","fecha":"2026-11-05"}}]');
select pg_temp.ok(pg_temp.q('APIH_Proyectos', 'PRJ-001') ->> 'estado' = 'En curso', 'H34 con filas pendientes no cierra');
rollback;
begin; set local role authenticated; select pg_temp.como('adm@test.cl');
select public.apih_guardar_hito(null, '{"ini":"PRJ-001","nombre":"Cierre","fase":"Cierre","fecha":"2026-11-05","completado":true}');
select pg_temp.ok(pg_temp.q('APIH_Proyectos', 'PRJ-001') ->> 'estado' = 'Finalizado', 'H34 crear el último hito ya completado cierra');
rollback;
begin; set local role authenticated; select pg_temp.como('adm@test.cl');
select pg_temp.ok(public.apih_importar_proyecto('PRJ-001', '{"formato":"apih-proyecto-archivo","proyecto_id":"PRJ-001","hitos":[{"nombre":"Cierre","fecha":"2026-11-05","completado":true}]}', false) ->> 'cambios' ~ 'cierre automático', 'H34 importar el último hito completado cierra');
rollback;
