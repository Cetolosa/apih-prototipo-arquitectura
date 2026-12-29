-- apih_lista_iniciativas: igual que filtrar lo que cada perfil lee (registros_v).
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

create or replace function pg_temp.referencia(f jsonb, cur text, lim int) returns jsonb language sql as
$$
with t as (select distinct on (id) id, lista, substr(datos, 4)::jsonb j from public.registros_v where lista in ('APIH_Proyectos', 'APIH_Propuestas') order by id, lista collate "C"),
tab as (select id, j ->> 'titulo' titulo, (lista = 'APIH_Propuestas' or coalesce(j ->> 'tipo', '') = 'Propuesta') prop from t
   where (f -> 'sb' is not distinct from 'true'::jsonb or j ->> 'estado' is distinct from 'Stand By')
     and (coalesce(f ->> 'area', '') in ('', 'Todas') or f ->> 'area' in (select btrim(a) from unnest(string_to_array(j ->> 'area', ',')) a))
     and (coalesce(f ->> 'tipo', '') not in ('prj', 'prop') or (f ->> 'tipo' = 'prop') = (lista = 'APIH_Propuestas' or coalesce(j ->> 'tipo', '') = 'Propuesta'))
     and (coalesce(f ->> 'persona', '') = '' or j ->> 'lider' = f ->> 'persona')
     and not exists (select 1 from unnest(apih_idx.palabras_de(f ->> 'q')) w
                      where not exists (select 1 from unnest(apih_idx.palabras_de(concat_ws(' ', id, j ->> 'titulo'))) p where p like w || '%'))),
pag as (select * from tab where coalesce(cur, '') = '' or id collate "C" > cur order by id collate "C" limit lim + 1)
select jsonb_build_object('filas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'titulo', titulo, 'prop', prop) order by id collate "C") from (select * from pag order by id collate "C" limit lim) q), '[]'),
  'cursor', case when (select count(*) from pag) > lim then (select id from pag order by id collate "C" offset lim - 1 limit 1) end, 'total', (select count(*) from tab))
$$;
begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and (id like 'cfg%');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, ve_montos, proyectos) values
 ('adm15@test.cl', 'Ada', 'admin', 'Administra', '{}', false, true, '{}'), ('res15@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, false, '{}'),
 ('col15@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, false, '{}'), ('mon15@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, true, '{}'),
 ('pro15@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, false, '{PRJ-151,PRJ-154}');
select pg_temp.como('adm15@test.cl');
insert into public.registros(lista, id, datos)
select case when n % 7 = 0 then 'APIH_Propuestas' else 'APIH_Proyectos' end, (case when n % 7 = 0 then 'PRP-15' else 'PRJ-15' end) || n,
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', (case when n % 7 = 0 then 'PRP-15' else 'PRJ-15' end) || n, 'titulo', (array['Corredor', 'Portal', 'Red'])[1 + n % 3] || ' ' || n,
         'area', (array['A', 'B', 'A, B', 'C'])[1 + n % 4], 'lider', (array['Eva', 'Beto', 'Ada'])[1 + n % 3], 'sponsor', case when n % 4 = 0 then 'Sofía' end,
         'estado', case when n % 7 = 0 then null else (array['En curso', 'En curso', 'Pausado', 'Stand By', 'Finalizado', 'Cancelado'])[1 + n % 6] end,
         'fase', case when n % 7 = 0 then 'Evaluación' else (array['Planificación', 'Ejecución', 'Transición', 'Cierre'])[1 + n % 4] end, 'tipo', case when n % 7 = 0 then 'Propuesta' else 'Proyecto' end,
         'rag', (array['Verde', 'Rojo'])[1 + n % 2], 'inicioPlan', (date '2026-06-01' + n)::text, 'finPlan', (date '2026-09-01' + n * 9)::text, 'presupuesto', n * 1000, 'beneficio', n * 1500))::text
  from generate_series(1, 30) n;
insert into public.registros(lista, id, datos)
select 'APIH_Hitos', 'HIT-15' || lpad(g::text, 3, '0'),
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'HIT-15' || lpad(g::text, 3, '0'), 'ini', 'PRJ-15' || (1 + g % 30), 'nombre', 'Hito ' || g, 'fase', (array['Planificación', 'Ejecución', 'Transición', 'Cierre'])[1 + g % 4],
         'resp', (array['Eva', 'Beto', null])[1 + g % 3], 'fecha', case when g % 9 <> 0 then (date '2026-09-01' + (g * 7) % 150)::text end, 'completado', g % 3 = 0))::text
  from generate_series(1, 200) g where (1 + g % 30) % 7 <> 0;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; cur text; lim int; n int := 0; vueltas int;
begin
  foreach u in array array['adm15@test.cl', 'res15@test.cl', 'col15@test.cl', 'mon15@test.cl', 'pro15@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array['{}', '{"area":"A"}', '{"area":"B","tipo":"prj"}', '{"tipo":"prop"}', '{"persona":"Eva"}', '{"sb":true}', '{"q":"cor"}', '{"q":"portal 1"}', '{"q":"PRJ-15"}', '{"q":"zzz"}']::jsonb[] loop
      foreach lim in array array[4, 200] loop
        cur := null; vueltas := 0;
        loop
          a := public.apih_lista_iniciativas(f, cur, lim); b := pg_temp.referencia(f, cur, lim);
          if a is distinct from b then raise exception 'FALLA (%): % % lim % cursor %: función % · referencia %', etapa, u, f, lim, cur, left(a::text, 500), left(b::text, 500); end if;
          n := n + 1; vueltas := vueltas + 1; cur := a ->> 'cursor';
          exit when cur is null or vueltas > 3;
        end loop;
      end loop;
    end loop;
  end loop;
  perform pg_temp.ok(n >= 100, etapa || ': ' || n || ' páginas iguales a la referencia en 5 perfiles');
end $$;
select pg_temp.comparar('carga inicial');
select pg_temp.como('nadie@test.cl');
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"C","titulo":"Corredor movido","estado":"Stand By"}')::text where id = 'PRJ-151';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-152';
select pg_temp.comparar('después de cambios');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_iniciativas(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_iniciativas(jsonb,text,int)', 'execute'), 'iniciativas: la función no se ejecuta desde la pantalla todavía');
rollback;
