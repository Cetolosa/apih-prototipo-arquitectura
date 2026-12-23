-- Hoja de ruta: permisos de la marca, mezcla generado/final, escritura directa bloqueada
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(sql text, m text, patron text default null) returns void language plpgsql as
$$ declare e boolean := false; msg text; begin begin execute sql; exception when others then e := true; msg := sqlerrm; end;
   if not e then raise exception 'FALLA (debía rechazarse): %', m; end if;
   if patron is not null and msg not like patron then raise exception 'FALLA (otra causa): % -> %', m, msg; end if; raise notice 'ok  % (rechazado)', m; end $$;
create or replace function pg_temp.j() returns jsonb language sql as
$$ select substr(datos, 4)::jsonb from public.registros_v where lista = 'APIH_Proyectos' and id = 'PRJ-010' $$;

delete from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas');
delete from public.registros where lista = 'APIH_Config' and id = 'cfg';
insert into public.registros(lista, id, datos) values
 ('APIH_Proyectos','PRJ-010','p1.{"id":"PRJ-010","titulo":"Base","area":"A","tipo":"Proyecto","fase":"Ejecución","estado":"En curso","lider":"L","deps":[]}');
insert into public.perfiles (email, rol, app_rol, areas) values ('colab-a@test.cl','editor','Colaborador','{"A"}') on conflict do nothing;

begin; set local role authenticated;
select pg_temp.como('colab-a@test.cl');
select pg_temp.falla($$select public.apih_hoja_ruta_guardar('PRJ-010', '{"prioritaria":true}')$$, 'colaborador no marca', '%solo el rol Administra%');
select pg_temp.falla($$update public.registros set datos = 'p1.' || (substr(datos,4)::jsonb || '{"prioritaria":true}')::text where lista = 'APIH_Proyectos' and id = 'PRJ-010'$$, 'escritura directa (sin permiso de lectura o por la guarda)');
select pg_temp.ok((public.apih_hoja_ruta_guardar('PRJ-010', '{"final":{"foco":"mío"}}') ->> 'id') = 'PRJ-010', 'colaborador edita el texto de su área');

select pg_temp.como('tolosa-christian@aramark.cl');
select public.apih_hoja_ruta_guardar('PRJ-010', '{"prioritaria":true,"atencion":"Urgencia actual"}');
select pg_temp.ok(pg_temp.j() ->> 'prioritaria' = 'true' and pg_temp.j() ->> 'atencion' = 'Urgencia actual', 'Administra marca y define el nivel');
select pg_temp.falla($$select public.apih_hoja_ruta_guardar('PRJ-010', '{"atencion":"Otra"}')$$, 'nivel fuera de la lista', '%no válido%');
select public.apih_hoja_ruta_guardar('PRJ-010', '{"generado":{"foco":"A","avance":"10%","barras":[{"t":"Piloto","de":"2026-12","a":"2027-01","e":"actual"}]}}');
select pg_temp.ok(pg_temp.j() #>> '{ruta,fin,foco}' = 'mío' and pg_temp.j() #>> '{ruta,fin,avance}' = '10%' and pg_temp.j() #>> '{ruta,gen,foco}' = 'A' and pg_temp.j() #> '{ruta,nuevo}' = '["foco"]'::jsonb, 'generar no pisa lo editado; lo vacío se copia');
select public.apih_hoja_ruta_guardar('PRJ-010', '{"generado":{"avance":"20%"}}');
select pg_temp.ok(pg_temp.j() #>> '{ruta,fin,avance}' = '20%', 'lo no editado sigue a lo generado');
select public.apih_hoja_ruta_guardar('PRJ-010', '{"usar":["foco"]}');
select pg_temp.ok(pg_temp.j() #>> '{ruta,fin,foco}' = 'A' and pg_temp.j() #> '{ruta,nuevo}' = '[]'::jsonb, 'usar lo generado');
select public.apih_hoja_ruta_guardar('PRJ-010', '{"final":{"barras":[{"t":"Discovery","de":"2026-12","a":"2027-01","e":"inicio"}]}}');
select pg_temp.falla($$select public.apih_hoja_ruta_guardar('PRJ-010', '{"generado":{"barras":[{"t":"x","de":"2027-02","a":"2027-01","e":"actual"}]}}')$$, 'tramo al revés', '%en orden%');
select public.apih_guardar_iniciativa('PRJ-010', null, '{"titulo":"Base 2","prioritaria":false,"atencion":"","ruta":{}}');
select pg_temp.ok(pg_temp.j() ->> 'titulo' = 'Base 2' and pg_temp.j() ->> 'prioritaria' = 'true' and pg_temp.j() #>> '{ruta,fin,foco}' = 'A', 'el formulario de la iniciativa no toca la hoja de ruta');
select pg_temp.falla($$select public.apih_guardar_ajuste('cfg', '{"atencion":[{"n":"","c":"rojo"}]}')$$, 'niveles mal formados', '%niveles de atención%');
rollback;
