-- apih_lista_bitacora: igual que calcular sobre lo que cada perfil lee (registros_v), y conteos mantenidos iguales a una carga completa.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

-- Referencia: api/src/commands/listas.ts, listaBitacora
create or replace function pg_temp.referencia(f jsonb, cur text, lim int) returns jsonb language sql as
$$
with ini as (select distinct on (id) id, substr(datos, 4)::jsonb j from public.registros_v
              where lista in ('APIH_Proyectos', 'APIH_Propuestas') order by id, lista collate "C"),
todos as (select id, substr(datos, 4)::jsonb b from public.registros_v where lista = 'APIH_Bitacora'),
uni as (select id, b, coalesce(b ->> 'ini', '') ini, coalesce(b ->> 'ts', '') || '|' || id clave from todos),
tab as (
  select u.* from uni u left join ini i on i.id = u.ini
   where coalesce(b ->> 'tipo', '') in (select jsonb_array_elements_text(coalesce(f -> 'tipos', '["Cambio","Actualización","Riesgo","Comentario","Decisión"]'::jsonb)))
     and (coalesce(f ->> 'area', '') in ('', 'Todas') or i.id is null or f ->> 'area' in (select btrim(a) from unnest(string_to_array(i.j ->> 'area', ',')) a))
     and (coalesce(f ->> 'ini', '') = '' or case when f ->> 'ini' = '__gen' then u.ini = '' else u.ini = f ->> 'ini' end)
     and (f -> 'inis' is null or u.ini = '' or u.ini in (select jsonb_array_elements_text(f -> 'inis')))
     and (coalesce(f ->> 'tema', '') = '' or b ->> 'tema' = f ->> 'tema')
     and not exists (select 1 from unnest(apih_idx.palabras_de(f ->> 'q')) w
                      where not exists (select 1 from unnest(apih_idx.palabras_de(concat_ws(' ', b ->> 'texto', b ->> 'autor', b ->> 'tema', i.j ->> 'titulo'))) p where p like w || '%'))),
pag as (select * from tab where coalesce(cur, '') = '' or clave collate "C" < cur order by clave collate "C" desc limit lim + 1)
select case when public.apih_rol() is null then '{"filas":[],"cursor":null,"total":0,"temas":[]}'::jsonb
else jsonb_build_object(
  'filas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'ini', nullif(ini, ''), 'tipo', coalesce(b -> 'tipo', '""'), 'tema', coalesce(b -> 'tema', '""'), 'autor', coalesce(b -> 'autor', '""'),
             'ts', coalesce(b -> 'ts', '""'), 'texto', coalesce(b -> 'texto', '""'), 'meta', b -> 'meta', 'inPres', (b -> 'inPres') is distinct from 'false'::jsonb) order by clave collate "C" desc)
           from (select * from pag order by clave collate "C" desc limit lim) q), '[]'),
  'cursor', case when (select count(*) from pag) > lim then (select clave from pag order by clave collate "C" desc offset lim - 1 limit 1) end,
  'total', (select count(*) from tab),
  'temas', coalesce((select jsonb_agg(t order by t collate "C") from (select distinct b ->> 'tema' t from todos where coalesce(b ->> 'tema', '') <> '') z), '[]'))
end
$$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; cur text; lim int; n int := 0; vueltas int;
begin
  foreach u in array array['adm140@test.cl', 'res140@test.cl', 'cola140@test.cl', 'colb140@test.cl', 'lec140@test.cl', 'pro140@test.cl', 'nadie140@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array[
      '{}', '{"area":"A"}', '{"area":"B"}', '{"ini":"PRJ-401"}', '{"ini":"__gen"}', '{"inis":["PRJ-402","PRJ-404"]}', '{"inis":[]}', '{"tema":"red"}', '{"tipos":["Riesgo"]}',
      '{"tipos":["Cambio","Comentario"],"area":"A","tema":"portal"}', '{"tipos":[]}', '{"q":"cor"}', '{"q":"nota alfa"}', '{"q":"4500"}', '{"q":"reservado"}', '{"q":"movido"}', '{"q":"zzz"}']::jsonb[] loop
      foreach lim in array array[7, 200] loop
        cur := null; vueltas := 0;
        loop
          a := public.apih_lista_bitacora(f, cur, lim);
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
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, ve_montos, proyectos) values
 ('adm140@test.cl', 'Ada', 'admin', 'Administra', '{}', false, true, '{}'), ('res140@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, false, '{}'),
 ('cola140@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, false, '{}'), ('colb140@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, true, '{}'),
 ('lec140@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, false, '{}'), ('pro140@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, false, '{PRJ-401,PRJ-404}');
select pg_temp.como('adm140@test.cl');
insert into public.registros(lista, id, datos)
select 'APIH_Proyectos', 'PRJ-40' || n, 'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'PRJ-40' || n, 'titulo', t, 'area', a, 'lider', 'Eva', 'estado', e, 'fase', 'Ejecución', 'tipo', 'Proyecto'))::text
from (values (1, 'Corredor Alfa', 'A', 'En curso'), (2, 'Portal Beta', 'B', 'En curso'), (3, 'Red gamma', 'A, B', 'En curso'),
             (4, 'Común delta', 'Transversal', 'En curso'), (5, 'Sin área', null, 'En curso'), (6, 'Detenida', 'A', 'Stand By')) v(n, t, a, e);
insert into public.registros(lista, id, datos)
select 'APIH_Bitacora', 'BIT-40' || lpad(g::text, 3, '0'),
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'BIT-40' || lpad(g::text, 3, '0'), 'ini', case when g % 11 = 0 then null else 'PRJ-40' || (1 + g % 6) end,
         'tipo', (array['Cambio', 'Actualización', 'Riesgo', 'Comentario', 'Decisión', 'Otro'])[1 + (g / 2) % 6], 'tema', (array['red', 'portal', ''])[1 + g % 3],
         'autor', (array['Eva', 'Beto', 'Ada'])[1 + g % 3], 'ts', '2026-10-' || lpad((1 + g % 27)::text, 2, '0') || 'T10:' || lpad((g % 60)::text, 2, '0'),
         'texto', (array['Nota de corte', 'Presupuesto: 4500; plazo', 'Nota alfa', 'Cambia presupuesto 4500 hoy'])[1 + (g / 3) % 4] || ' ' || g,
         'meta', case when g % 5 = 0 then 'dato' end, 'inPres', case when g % 7 = 0 then false end))::text
  from generate_series(1, 240) g;
select pg_temp.comparar('carga inicial');

update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"B","titulo":"Corredor movido"}')::text where id = 'PRJ-401';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"tema":"red","tipo":"Riesgo","texto":"Nota movida"}')::text where lista = 'APIH_Bitacora' and id like 'BIT-4000%';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"ini":"PRJ-403"}')::text where lista = 'APIH_Bitacora' and id like 'BIT-4001%';
delete from public.registros where lista = 'APIH_Bitacora' and id like 'BIT-4002%';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-405';
select pg_temp.comparar('después de cambios');

create temp table antes_b on commit drop as select * from apih_idx.bitacora;
create temp table antes_n on commit drop as select * from apih_idx.bitacora_n;
create temp table antes_f on commit drop as select * from apih_idx.bitacora_f;
select apih_idx.reconstruir();
select pg_temp.ok(not exists ((select * from antes_b except all select * from apih_idx.bitacora) union all (select * from apih_idx.bitacora except all select * from antes_b))
   and not exists ((select * from antes_n except all select * from apih_idx.bitacora_n) union all (select * from apih_idx.bitacora_n except all select * from antes_n))
   and not exists ((select * from antes_f except all select * from apih_idx.bitacora_f) union all (select * from apih_idx.bitacora_f except all select * from antes_f)),
  'bitácora: lo mantenido por disparador es igual a una carga completa');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_bitacora(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_bitacora(jsonb,text,int)', 'execute'), 'bitácora: la función no se ejecuta desde la pantalla todavía');
rollback;
