-- apih_lista_tablero: columnas y tarjetas iguales a agrupar lo que cada perfil lee.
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
declare u text; f jsonb; a jsonb; b jsonb; lim int; n int := 0;
begin
  foreach u in array array['adm15@test.cl', 'res15@test.cl', 'col15@test.cl', 'mon15@test.cl', 'pro15@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array['{}', '{"area":"A"}', '{"tipo":"prop"}', '{"tipo":"prj","hideDone":true}', '{"resp":"Eva"}', '{"q":"portal"}']::jsonb[] loop
      foreach lim in array array[2, 50] loop
        a := public.apih_lista_tablero(f || jsonb_build_object('limites', jsonb_build_object('Planificación', lim, 'Ejecución', lim, 'Transición', lim, 'Cierre', lim, 'Evaluación', lim)));
        with t as (select v.id, substr(v.datos, 4)::jsonb j, (v.lista = 'APIH_Propuestas' or substr(v.datos, 4)::jsonb ->> 'tipo' = 'Propuesta') prop
                     from public.registros_v v where v.lista in ('APIH_Proyectos', 'APIH_Propuestas')),
        u1 as (select * from t where j ->> 'estado' is distinct from 'Stand By'
                  and (f ->> 'area' is null or f ->> 'area' in (select btrim(x) from unnest(string_to_array(j ->> 'area', ',')) x))
                  and (f ->> 'tipo' is null or (f ->> 'tipo' = 'prop') = coalesce(prop, false))
                  and (f ->> 'resp' is null or j ->> 'lider' = f ->> 'resp')
                  and (f -> 'hideDone' is null or not coalesce(case when prop then j ->> 'estado' in ('Aprobada', 'Rechazada', 'Retirada') else j ->> 'estado' in ('Finalizado', 'Cancelado') end, false))
                  and (f ->> 'q' is null or lower(j ->> 'titulo') like 'portal%')),
        o as (select *, row_number() over (partition by j ->> 'fase' order by id collate "C") k, array_position(array['Evaluación', 'Planificación', 'Ejecución', 'Transición', 'Cierre'], j ->> 'fase') p from u1)
        select jsonb_build_object('total', count(*), 'propuestas', count(*) filter (where prop),
                 'columnas', (select jsonb_object_agg(fase, m) from (select j ->> 'fase' fase, jsonb_build_object('total', count(*), 'propuestas', count(*) filter (where prop)) m from u1 group by 1) g),
                 'ids', coalesce(jsonb_agg(id order by p, id collate "C") filter (where k <= lim), '[]'))
          into b from o;
        if (a ->> 'total') <> (b ->> 'total') or (a ->> 'propuestas') <> (b ->> 'propuestas')
           or (select coalesce(jsonb_object_agg(key, value - 'afase'), '{}') from jsonb_each(a -> 'columnas')) <> coalesce(nullif(b -> 'columnas', 'null'), '{}')
           or (select coalesce(jsonb_agg(e -> 'id' order by o), '[]') from jsonb_array_elements(a -> 'filas') with ordinality x(e, o)) <> b -> 'ids'
           or exists (select 1 from jsonb_array_elements(a -> 'filas') e join public.registros_v v on v.id = e ->> 'id' and v.lista in ('APIH_Proyectos', 'APIH_Propuestas') where e -> 'registro' <> substr(v.datos, 4)::jsonb) then
          raise exception 'FALLA (%): % % %: función % · referencia %', etapa, u, f, lim, left(a::text, 600), b;
        end if;
        n := n + 1;
      end loop;
    end loop;
  end loop;
  perform pg_temp.ok(n = 60, etapa || ': ' || n || ' tableros iguales a la referencia en 5 perfiles');
end $$;
select pg_temp.comparar('carga inicial');
select pg_temp.como('nadie@test.cl');
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"C","titulo":"Portal movido","estado":"Stand By"}')::text where id = 'PRJ-151';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"completado":true}')::text where lista = 'APIH_Hitos' and id like 'HIT-150%';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-152';
select pg_temp.comparar('después de cambios');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_tablero(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_tablero(jsonb,text,int)', 'execute'), 'tablero: la función no se ejecuta desde la pantalla todavía');
rollback;
