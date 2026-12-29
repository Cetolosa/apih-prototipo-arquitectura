-- apih_lista_riesgos: igual que calcular sobre lo que cada perfil lee (registros_v), y conteos mantenidos iguales a una carga completa.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

-- Referencia: api/src/commands/listas.ts, riesgosDeReferencia + contarRiesgos
create or replace function pg_temp.referencia(f jsonb, cur text, lim int) returns jsonb language sql as
$$
with rol as (select public.apih_rol() r),
ini as (select distinct on (id) id, substr(datos, 4)::jsonb j, (lista = 'APIH_Propuestas' or substr(datos, 4)::jsonb ->> 'tipo' = 'Propuesta') es_prop
          from public.registros_v where lista in ('APIH_Proyectos', 'APIH_Propuestas') order by id, lista collate "C"),
todos as (select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Riesgos'),
uni as (
  select t.id, coalesce(t.x ->> 'ini', '') ini, i.j ->> 'titulo' titulo, coalesce(t.x ->> 'desc', '') d, coalesce(t.x ->> 'cat', '') cat,
         coalesce((t.x ->> 'prob')::numeric, 0) prob, coalesce((t.x ->> 'imp')::numeric, 0) imp,
         case when i.id is not null then public.apih_umbral(i.j, 'umbralCritico') else public.apih_cfg_num('umbralCritico') end u,
         coalesce(t.x ->> 'mit', '') mit, coalesce(t.x ->> 'dueno', '') dueno, coalesce(t.x ->> 'estado', '') estado
    from todos t left join ini i on i.id = t.x ->> 'ini'
   where (i.id is null or (i.j ->> 'estado' is distinct from 'Stand By'
          and (coalesce(f ->> 'area', '') in ('', 'Todas') or f ->> 'area' in (select btrim(a) from unnest(string_to_array(i.j ->> 'area', ',')) a))
          and (coalesce(f ->> 'tipo', '') not in ('prj', 'prop') or (f ->> 'tipo' = 'prop') = coalesce(i.es_prop, false))))
     and (coalesce(f ->> 'persona', '') = '' or coalesce(nullif(t.x ->> 'dueno', ''), i.j ->> 'lider', '') = f ->> 'persona')),
n as (select *, prob * imp e, public.apih_nivel_riesgo(prob * imp, u) ->> 'n' nivel, trim_scale(200000 - prob * imp)::text || '|' || id clave from uni),
tab as (
  select * from n
   where (f -> 'ocultarCerrados' is not distinct from 'false'::jsonb or estado <> 'Cerrado')
     and (coalesce(f ->> 'ini', '') = '' or ini = f ->> 'ini') and (coalesce(f ->> 'estado', '') = '' or estado = f ->> 'estado')
     and (coalesce(f ->> 'cat', '') = '' or cat = f ->> 'cat') and (coalesce(f ->> 'dueno', '') = '' or dueno = f ->> 'dueno')
     and (coalesce(f ->> 'nivel', '') = '' or nivel = f ->> 'nivel')
     and ((f -> 'prob' is null and f -> 'imp' is null) or (prob = coalesce((f ->> 'prob')::numeric, 0) and imp = coalesce((f ->> 'imp')::numeric, 0)))
     and not exists (select 1 from unnest(apih_idx.palabras_de(f ->> 'q')) w
                      where not exists (select 1 from unnest(apih_idx.palabras_de(concat_ws(' ', d, id, dueno, titulo))) p where p like w || '%'))),
pag as (select * from tab where coalesce(cur, '') = '' or clave collate "C" > cur order by clave collate "C" limit lim + 1),
ab as (select * from n where estado <> 'Cerrado')
select case when (select r from rol) is null then
  '{"filas":[],"cursor":null,"total":0,"totales":{"abiertos":0,"cerrados":0,"criticos":0,"altos":0,"medios":0,"bajos":0,"exposicion":0,"mitigacion":0},"matriz":[],"porCategoria":[],"porIniciativa":[],"duenos":[]}'::jsonb
else jsonb_build_object(
  'filas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'ini', ini, 'iniTitulo', titulo, 'desc', d, 'cat', cat, 'prob', prob, 'imp', imp, 'mit', mit, 'dueno', dueno, 'estado', estado,
             'expo', e, 'nivel', nivel, 'critico', estado <> 'Cerrado' and e >= u) order by clave collate "C") from (select * from pag order by clave collate "C" limit lim) q), '[]'),
  'cursor', case when (select count(*) from pag) > lim then (select clave from pag order by clave collate "C" offset lim - 1 limit 1) end,
  'total', (select count(*) from tab),
  'totales', (select jsonb_build_object('abiertos', count(*) filter (where estado <> 'Cerrado'), 'cerrados', count(*) filter (where estado = 'Cerrado'),
      'criticos', count(*) filter (where estado <> 'Cerrado' and nivel = 'Crítico'), 'altos', count(*) filter (where estado <> 'Cerrado' and nivel = 'Alto'),
      'medios', count(*) filter (where estado <> 'Cerrado' and nivel = 'Medio'), 'bajos', count(*) filter (where estado <> 'Cerrado' and nivel = 'Bajo'),
      'exposicion', coalesce(sum(e) filter (where estado <> 'Cerrado'), 0), 'mitigacion', count(*) filter (where estado = 'En mitigación')) from n),
  'matriz', coalesce((select jsonb_agg(jsonb_build_object('prob', prob, 'imp', imp, 'n', c) order by prob, imp) from (select prob, imp, count(*) c from ab group by 1, 2) m), '[]'),
  'porCategoria', coalesce((select jsonb_agg(jsonb_build_object('cat', cat, 'n', c) order by cat collate "C") from (select cat, count(*) c from ab where cat <> '' group by 1) m), '[]'),
  'porIniciativa', coalesce((select jsonb_agg(jsonb_build_object('ini', m.ini, 'titulo', i.j ->> 'titulo', 'v', m.v) order by m.v desc, m.ini collate "C")
                     from (select ini, sum(e) v from ab where ini <> '' group by 1 order by 2 desc, ini collate "C" limit 6) m left join ini i on i.id = m.ini), '[]'),
  'duenos', coalesce((select jsonb_agg(d2 order by d2 collate "C") from (select distinct x ->> 'dueno' d2 from todos where coalesce(x ->> 'dueno', '') <> '') z), '[]'))
end
$$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; cur text; lim int; n int := 0; vueltas int;
begin
  foreach u in array array['adm132@test.cl', 'res132@test.cl', 'cola132@test.cl', 'colb132@test.cl', 'lec132@test.cl', 'pro132@test.cl', 'nadie132@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array[
      '{}', '{"area":"A"}', '{"area":"B","tipo":"prj"}', '{"tipo":"prop"}', '{"persona":"Eva"}', '{"persona":"Beto","area":"B"}', '{"estado":"Cerrado"}',
      '{"estado":"Cerrado","ocultarCerrados":false}', '{"cat":"Legal"}', '{"nivel":"Crítico"}', '{"nivel":"Alto","dueno":"Eva"}', '{"prob":3,"imp":4}', '{"ini":"PRJ-321"}',
      '{"q":"cor"}', '{"q":"riesgo alfa"}', '{"q":"RSG-3201"}', '{"q":"zzz"}']::jsonb[] loop
      foreach lim in array array[7, 200] loop
        cur := null; vueltas := 0;
        loop
          a := public.apih_lista_riesgos(f, cur, lim);
          b := pg_temp.referencia(f, cur, lim);
          if a is distinct from b then
            raise exception 'FALLA (%): % % lim % cursor %: %', etapa, u, f, lim, cur,
              (select string_agg(k || ' → función ' || left((a -> k)::text, 300) || ' · referencia ' || left((b -> k)::text, 300), ' | ')
                 from jsonb_object_keys(a || b) k where a -> k is distinct from b -> k);
          end if;
          n := n + 1; vueltas := vueltas + 1;
          cur := a ->> 'cursor';
          exit when cur is null or vueltas > 3;
        end loop;
      end loop;
    end loop;
  end loop;
  perform pg_temp.ok(n >= 238, etapa || ': ' || n || ' páginas iguales a la referencia en 7 perfiles');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and (id like 'cfg%');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos) values
 ('adm132@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res132@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola132@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb132@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec132@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro132@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-321,PRJ-324}');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfgU:cola132@test.cl', 'p1.{"v":{"cfg":{"umbralCritico":6}}}');
select pg_temp.como('adm132@test.cl');
insert into public.registros(lista, id, datos)
select case when n = 8 then 'APIH_Propuestas' else 'APIH_Proyectos' end, 'PRJ-32' || n,
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'PRJ-32' || n, 'titulo', t, 'area', a, 'lider', l, 'estado', e, 'fase', 'Ejecución',
                                                    'tipo', case when n = 8 then 'Propuesta' else 'Proyecto' end))::text
from (values (1, 'Corredor Alfa', 'A', 'Eva', 'En curso'), (2, 'Portal Beta', 'B', 'Beto', 'En curso'), (3, 'Red gamma', 'A, B', 'Eva', 'En curso'),
             (4, 'Común delta', 'Transversal', 'Ada', 'En curso'), (5, 'Sin área', null, null, 'En curso'), (6, 'Detenida', 'A', 'Eva', 'Stand By'),
             (7, 'Anulada', 'A', 'Eva', 'Cancelado'), (8, 'Propuesta zeta', 'C', 'Beto', null)) v(n, t, a, l, e);
insert into public.registros(lista, id, datos)
select 'APIH_Riesgos', 'RSG-32' || lpad(g::text, 3, '0'),
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'RSG-32' || lpad(g::text, 3, '0'), 'ini', case when g % 11 = 0 then null else 'PRJ-32' || (1 + g % 8) end,
         'desc', (array['Riesgo de corte', 'Atraso de proveedor', 'Riesgo alfa', 'Falta de datos'])[1 + g % 4] || ' ' || g, 'cat', (array['Técnico', 'Legal', ''])[1 + g % 3],
         'prob', 1 + g % 5, 'imp', 1 + (g / 5) % 5, 'mit', case when g % 3 = 0 then 'plan' end, 'dueno', (array['Eva', 'Beto', '', 'Ada'])[1 + (g / 2) % 4],
         'estado', (array['Abierto', 'Abierto', 'En mitigación', 'Cerrado'])[1 + (g / 3) % 4]))::text
  from generate_series(1, 200) g;
select pg_temp.comparar('carga inicial');

update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"B","titulo":"Corredor movido","lider":"Beto"}')::text where id = 'PRJ-321';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Stand By"}')::text where id = 'PRJ-322';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"En curso"}')::text where id = 'PRJ-326';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Cerrado","prob":5,"imp":5}')::text where lista = 'APIH_Riesgos' and id like 'RSG-3200%';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"ini":"PRJ-323","dueno":"Rene"}')::text where lista = 'APIH_Riesgos' and id like 'RSG-3201%';
delete from public.registros where lista = 'APIH_Riesgos' and id like 'RSG-3202%';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-325';
select pg_temp.comparar('después de cambios');

create temp table antes_r on commit drop as select * from apih_idx.riesgos;
create temp table antes_n on commit drop as select * from apih_idx.riesgos_n;
create temp table antes_i on commit drop as select * from apih_idx.riesgos_ini;
create temp table antes_d on commit drop as select * from apih_idx.riesgos_duenos;
select apih_idx.reconstruir();
select pg_temp.ok(not exists ((select * from antes_r except all select * from apih_idx.riesgos) union all (select * from apih_idx.riesgos except all select * from antes_r))
   and not exists ((select * from antes_n except all select * from apih_idx.riesgos_n) union all (select * from apih_idx.riesgos_n except all select * from antes_n))
   and not exists ((select * from antes_i except all select * from apih_idx.riesgos_ini) union all (select * from apih_idx.riesgos_ini except all select * from antes_i))
   and not exists ((select * from antes_d except all select * from apih_idx.riesgos_duenos) union all (select * from apih_idx.riesgos_duenos except all select * from antes_d)),
  'riesgos: lo mantenido por disparador es igual a una carga completa');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_riesgos(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_riesgos(jsonb,text,int)', 'execute'), 'riesgos: la función no se ejecuta desde la pantalla todavía');
rollback;
