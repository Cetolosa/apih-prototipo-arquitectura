-- apih_cielo(p_filtros) y apih_trabajo(p_filtros) contra las publicadas sin argumentos.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

-- Lo acotado es la función publicada restringida a lo pedido (el orden entre empates de fecha no está definido en ella).
create or replace function pg_temp.solo(o jsonb, k text[]) returns jsonb language sql as
$$ select coalesce(jsonb_object_agg(key, value), '{}') from jsonb_each(o) where key = any (k) $$;
create or replace function pg_temp.ordenar(a jsonb) returns jsonb language sql as
$$ select coalesce(jsonb_agg(e order by e::text), '[]') from jsonb_array_elements(a) e $$;
create or replace function pg_temp.pasos(o jsonb) returns jsonb language sql as
$$ select coalesce(jsonb_object_agg(key, pg_temp.ordenar(value)), '{}') from jsonb_each(o) $$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; full_c jsonb; full_t jsonb; n int := 0; me text; inis text[]; quienes text[];
begin
  foreach u in array array['adm161@test.cl', 'res161@test.cl', 'cola161@test.cl', 'colb161@test.cl', 'lec161@test.cl', 'pro161@test.cl', 'nadie161@test.cl'] loop
    perform pg_temp.como(u);
    full_c := public.apih_cielo(); full_t := public.apih_trabajo(); me := full_c #>> '{yo,nombre}';
    perform pg_temp.ok(public.apih_cielo('{}') = full_c and public.apih_trabajo('{}') = full_t, u || ': sin filtros, lo mismo que la publicada');
    foreach f in array array['{"inis":[],"senales":[]}', '{"inis":["PRJ-601","PRJ-603","PRJ-603","NO"],"persona":"Beto","senales":["PRJ-601","PRJ-604","NO"]}',
                             '{"inis":["PRJ-604"],"persona":"Eva","senales":["PRJ-602","PRJ-605","PRJ-607"]}']::jsonb[] loop
      a := public.apih_cielo(f); b := full_c;
      if me is not null then
        quienes := array[me, coalesce(f ->> 'persona', '')];
        inis := array(select jsonb_array_elements_text(f -> 'inis')
                      union select id from public.registros where lista = 'APIH_Proyectos' and substr(datos, 4)::jsonb ->> 'lider' = any (quienes));
        b := b || jsonb_build_object('proy', pg_temp.solo(b -> 'proy', inis), 'hist', pg_temp.solo(b -> 'hist', inis), 'impecables', pg_temp.solo(b -> 'impecables', inis),
                                     'pasos', pg_temp.solo(b -> 'pasos', inis), 'personas', pg_temp.solo(b -> 'personas', quienes));
      end if;
      if (a - 'pasos') is distinct from (b - 'pasos') or pg_temp.pasos(a -> 'pasos') is distinct from pg_temp.pasos(b -> 'pasos') then
        raise exception 'FALLA cielo (%): % %: %', etapa, u, f, (select string_agg(k || ' → ' || left((a -> k)::text, 300) || ' · ' || left((b -> k)::text, 300), ' | ') from jsonb_object_keys(a || b) k where a -> k is distinct from b -> k);
      end if;
      a := public.apih_trabajo(f);
      b := jsonb_build_object('senales', pg_temp.solo(full_t -> 'senales', array(select jsonb_array_elements_text(f -> 'senales'))), 'trabajo', full_t -> 'trabajo');
      if (a -> 'senales') is distinct from (b -> 'senales') or pg_temp.ordenar(a -> 'trabajo') is distinct from pg_temp.ordenar(b -> 'trabajo') then
        raise exception 'FALLA trabajo (%): % %: % · %', etapa, u, f, left(a::text, 500), left(b::text, 500);
      end if;
      n := n + 1;
    end loop;
  end loop;
  perform pg_temp.ok(n = 21, etapa || ': ' || n || ' pedidos iguales a la función publicada en 7 perfiles');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and (id like 'cfg%');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos) values
 ('adm161@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res161@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola161@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb161@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec161@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro161@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-601,PRJ-604}');
select pg_temp.como('adm161@test.cl');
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
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"lider":"Beto"}')::text where id = 'PRJ-601';
delete from public.registros where lista = 'APIH_Hitos' and id like 'HIT-6001%';
select pg_temp.comparar('después de cambios');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_cielo(jsonb)', 'execute') and not has_function_privilege('anon', 'public.apih_cielo(jsonb)', 'execute')
   and not has_function_privilege('authenticated', 'public.apih_trabajo(jsonb)', 'execute') and not has_function_privilege('anon', 'public.apih_trabajo(jsonb)', 'execute')
   and has_function_privilege('authenticated', 'public.apih_cielo()', 'execute'), 'cielo y trabajo: las versiones con filtros no se ejecutan desde la pantalla todavía');
rollback;
