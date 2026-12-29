-- apih_lista_portafolio: orden, filas, cifras y pie iguales a calcular sobre lo que cada perfil lee.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

-- cartera visible con sus cifras: registros_v + apih_calculos_base()
create or replace function pg_temp.cartera() returns table (id text, j jsonb, prop boolean, avance float8, desv float8, forecast text, atrasado boolean, listos int, total int, proximo jsonb)
language sql as $$
with calc as materialized (select public.apih_calculos_base() -> 'ini' c),
ini as (select distinct on (v.id) v.id, v.lista, substr(v.datos, 4)::jsonb j from public.registros_v v where v.lista in ('APIH_Proyectos', 'APIH_Propuestas') order by v.id, v.lista collate "C"),
h as (select v.id, substr(v.datos, 4)::jsonb x from public.registros_v v where v.lista = 'APIH_Hitos')
select i.id, i.j, (i.lista = 'APIH_Propuestas' or coalesce(i.j ->> 'tipo', '') = 'Propuesta'), (c -> i.id ->> 'avance')::float8, (c -> i.id ->> 'desv')::float8, c -> i.id ->> 'forecast',
       coalesce((c -> i.id ->> 'atrasado')::boolean, false),
       (select count(*) filter (where x ->> 'completado' = 'true')::int from h where x ->> 'ini' = i.id), (select count(*)::int from h where x ->> 'ini' = i.id),
       (select jsonb_build_object('id', h.id, 'nombre', coalesce(x -> 'nombre', '""'), 'fecha', x -> 'fecha') from h
         where x ->> 'ini' = i.id and x ->> 'completado' is distinct from 'true' and coalesce(x ->> 'fecha', '') <> '' order by x ->> 'fecha', h.id collate "C" limit 1)
  from ini i, calc $$;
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

-- tabla: filtros, orden y páginas de apih_lista_portafolio
create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; cur text; n int := 0; esperado text[]; visto text[]; pie jsonb; o text; dir int; col text;
begin
  foreach u in array array['adm15@test.cl', 'res15@test.cl', 'col15@test.cl', 'mon15@test.cl', 'pro15@test.cl'] loop
    perform pg_temp.como(u);
    create temp table c on commit drop as select * from pg_temp.cartera();
    foreach f in array array['{}', '{"area":"A"}', '{"tipo":"prj","hideDone":true}', '{"resp":"Eva"}', '{"q":"portal"}', '{"estado":"En curso","rag":"Rojo"}']::jsonb[] loop
      foreach o in array array['id', 'titulo', 'desv', 'avance', 'presupuesto', 'hitosn', 'finPlan'] loop
        dir := case when o in ('desv', 'presupuesto') then -1 else 1 end;
        col := case o when 'id' then 'id collate "C"' when 'titulo' then 'lower(j ->> ''titulo'') collate "C"' when 'desv' then 'desv' when 'avance' then 'avance'
                 when 'presupuesto' then 'coalesce((j ->> ''presupuesto'')::float8, 0)' when 'hitosn' then 'case when total > 0 then listos::float8 / total else -1 end' else 'coalesce(j ->> ''finPlan'', '''') collate "C"' end;
        execute 'select coalesce(array_agg(id order by ' || col || case when dir = -1 then ' desc' else '' end || ', id collate "C"), ''{}'') from c where
              (coalesce($1 ->> ''area'', '''') = '''' or $1 ->> ''area'' in (select btrim(a) from unnest(string_to_array(j ->> ''area'', '','')) a))
          and ($1 ->> ''tipo'' is null or not prop) and (not coalesce(($1 ->> ''hideDone'')::boolean, false) or not coalesce(case when prop then j ->> ''estado'' in (''Aprobada'', ''Rechazada'', ''Retirada'') else j ->> ''estado'' in (''Finalizado'', ''Cancelado'') end, false))
          and ($1 ->> ''resp'' is null or j ->> ''lider'' = $1 ->> ''resp'') and ($1 ->> ''estado'' is null or j ->> ''estado'' = $1 ->> ''estado'') and ($1 ->> ''rag'' is null or j ->> ''rag'' = $1 ->> ''rag'')
          and ($1 ->> ''q'' is null or lower(j ->> ''titulo'') like ''portal%'')' into esperado using f;
        visto := '{}'; cur := null;
        loop
          a := public.apih_lista_portafolio(f || jsonb_build_object('orden', o, 'dir', dir), cur, 7);
          visto := visto || array(select e ->> 'id' from jsonb_array_elements(a -> 'filas') with ordinality x(e, n) order by x.n);
          n := n + 1; cur := a ->> 'cursor'; exit when cur is null;
        end loop;
        if visto is distinct from esperado or (a ->> 'total')::int <> cardinality(esperado) then raise exception 'FALLA (%): % % %: % · referencia %', etapa, u, f, o, visto, esperado; end if;
      end loop;
      -- cifras de cada fila y del pie
      a := public.apih_lista_portafolio(f, null, 200);
      if exists (select 1 from jsonb_array_elements(a -> 'filas') e join c on c.id = e ->> 'id' where (e -> 'calc' ->> 'avance')::float8 <> c.avance or (e -> 'calc' ->> 'desv')::float8 <> c.desv
                    or e -> 'registro' is distinct from c.j or (e -> 'hitos' ->> 'listos')::int <> c.listos or (e -> 'hitos' ->> 'total')::int <> c.total or e -> 'hitos' -> 'proximo' is distinct from coalesce(c.proximo, 'null')) then
        raise exception 'FALLA (%): % %: cifras de fila distintas', etapa, u, f;
      end if;
      select jsonb_build_object('p', coalesce(sum((c.j ->> 'presupuesto')::float8), 0), 'a', count(*) filter (where c.atrasado and not c.prop)) into pie
        from c where c.id in (select e ->> 'id' from jsonb_array_elements(a -> 'filas') e);
      if coalesce((a -> 'totales' -> 'presupuesto' ->> 'CLP')::float8, 0) <> (pie ->> 'p')::float8 or (a -> 'totales' ->> 'atrasados')::int <> (pie ->> 'a')::int then
        raise exception 'FALLA (%): % %: pie % · referencia %', etapa, u, f, a -> 'totales', pie;
      end if;
    end loop;
    drop table c;
  end loop;
  perform pg_temp.ok(n >= 350, etapa || ': ' || n || ' páginas con el mismo orden, filas y pie en 5 perfiles');
end $$;
select pg_temp.comparar('carga inicial');
select pg_temp.como('nadie@test.cl');
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"C","titulo":"Portal movido","estado":"Stand By"}')::text where id = 'PRJ-151';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"completado":true}')::text where lista = 'APIH_Hitos' and id like 'HIT-150%';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-152';
select pg_temp.comparar('después de cambios');

select pg_temp.como('adm15@test.cl');
select pg_temp.ok((select sum((g ->> 'n')::int) from jsonb_array_elements(public.apih_lista_portafolio('{"group":"fase"}') -> 'grupos') g) = (public.apih_lista_portafolio('{}') ->> 'total')::int,
  'los grupos suman el total');
select pg_temp.como('col15@test.cl');
select pg_temp.ok(public.apih_lista_portafolio('{}') #> '{totales,presupuesto}' = '{}'::jsonb and public.apih_lista_portafolio('{}', null, 200)::text !~ '"(presupuesto|beneficio|gastado)": *[1-9]',
  'sin permiso de montos no llegan cifras');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_portafolio(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_portafolio(jsonb,text,int)', 'execute'), 'portafolio: la función no se ejecuta desde la pantalla todavía');
rollback;
