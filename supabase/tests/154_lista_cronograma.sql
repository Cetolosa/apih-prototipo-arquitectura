-- apih_lista_cronograma: orden, páginas y total iguales a filtrar lo que cada perfil lee.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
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
declare u text; f jsonb; a jsonb; cur text; n int := 0; esperado text[]; visto text[]; lim int;
begin
  foreach u in array array['adm15@test.cl', 'res15@test.cl', 'col15@test.cl', 'mon15@test.cl', 'pro15@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array['{}', '{"area":"A"}', '{"tipo":"prj","fases":"live"}', '{"fases":"act"}', '{"fases":"pipe"}', '{"group":"area"}', '{"group":"fase"}', '{"q":"portal"}']::jsonb[] loop
      with t as (select v.id, substr(v.datos, 4)::jsonb j, (v.lista = 'APIH_Propuestas' or substr(v.datos, 4)::jsonb ->> 'tipo' = 'Propuesta') prop
                   from public.registros_v v where v.lista in ('APIH_Proyectos', 'APIH_Propuestas')),
      z as (select *, array_position(array['Recepción', 'Evaluación', 'Caso de Negocio', 'Aprobación', 'Planificación', 'Ejecución', 'Transición', 'Cierre'], j ->> 'fase') - 1 fn,
                   coalesce(case when prop then j ->> 'estado' in ('Aprobada', 'Rechazada', 'Retirada') else j ->> 'estado' in ('Finalizado', 'Cancelado') end, false) hecho from t)
      select coalesce(array_agg(id order by case when f ->> 'group' = 'area' then j ->> 'area' end collate apih_idx.es_sin_mayusculas, case when f ->> 'group' = 'fase' then fn end,
                                  j ->> 'inicioPlan' collate "C", id collate "C"), '{}') into esperado
        from z where coalesce(j ->> 'estado', '') not in ('Stand By', 'Cancelado') and coalesce(j ->> 'inicioPlan', '') <> '' and coalesce(j ->> 'finPlan', '') <> ''
         and (f ->> 'area' is null or f ->> 'area' in (select btrim(x) from unnest(string_to_array(j ->> 'area', ',')) x))
         and (f ->> 'tipo' is null or not prop) and (f ->> 'q' is null or lower(j ->> 'titulo') like 'portal%')
         and case coalesce(f ->> 'fases', '') when 'act' then fn between 4 and 6 and not hecho when 'pipe' then fn between 0 and 3 when 'live' then not hecho else true end;
      foreach lim in array array[3, 200] loop
        visto := '{}'; cur := null;
        loop
          a := public.apih_lista_cronograma(f, cur, lim);
          visto := visto || array(select e ->> 'id' from jsonb_array_elements(a -> 'filas') with ordinality x(e, o) order by o);
          n := n + 1; cur := a ->> 'cursor'; exit when cur is null;
        end loop;
        if visto is distinct from esperado or (a ->> 'total')::int <> cardinality(esperado) then raise exception 'FALLA (%): % % %: % · referencia %', etapa, u, f, lim, visto, esperado; end if;
      end loop;
    end loop;
  end loop;
  perform pg_temp.ok(n > 80, etapa || ': ' || n || ' páginas iguales a la referencia en 5 perfiles');
end $$;
select pg_temp.comparar('carga inicial');
select pg_temp.como('nadie@test.cl');
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"C","titulo":"Portal movido","estado":"Stand By"}')::text where id = 'PRJ-151';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"completado":true}')::text where lista = 'APIH_Hitos' and id like 'HIT-150%';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-152';
select pg_temp.comparar('después de cambios');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_cronograma(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_cronograma(jsonb,text,int)', 'execute'), 'cronograma: la función no se ejecuta desde la pantalla todavía');
rollback;
