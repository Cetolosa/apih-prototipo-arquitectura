-- apih_lista_calendario: eventos, conteos por día y páginas iguales a armarlos con lo que cada perfil lee.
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
insert into public.registros(lista, id, datos)
select 'APIH_Decisiones', 'DEC-15' || lpad(g::text, 3, '0'), 'p1.' || jsonb_build_object('id', 'DEC-15' || lpad(g::text, 3, '0'), 'ini', 'PRJ-15' || (1 + g % 6), 'titulo', 'Decidir ' || g,
       'estado', (array['Pendiente', 'Aprobada'])[1 + g % 2], 'solicita', 'Eva', 'limite', (date '2026-10-20' + g % 30)::text)::text from generate_series(1, 40) g;
insert into public.registros(lista, id, datos)
select 'APIH_Riesgos', 'RSG-15' || lpad(g::text, 3, '0'), 'p1.' || jsonb_build_object('id', 'RSG-15' || lpad(g::text, 3, '0'), 'ini', 'PRJ-15' || (1 + g % 6), 'desc', 'Riesgo ' || g, 'prob', 2, 'imp', 3,
       'estado', (array['Abierto', 'Cerrado'])[1 + g % 2], 'dueno', 'Beto', 'fRev', (date '2026-10-15' + g % 40)::text)::text from generate_series(1, 40) g;
insert into public.registros(lista, id, datos) values ('APIH_Comites', 'COM-15', 'p1.{"id":"COM-15","fecha":"2026-10-20","acciones":[{"id":"ACC-151","texto":"Revisar","estado":"Abierta","resp":"Eva","ini":"PRJ-153","limite":"2026-10-28"},{"texto":"Cerrada","estado":"Cerrada","limite":"2026-10-28"}],"compromisos":[{"texto":"Entregar","estado":"Abierto","resp":"Beto","limite":"2026-10-29"}]}');

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; cur text; n int := 0; esperado text[]; visto text[]; lim int;
begin
  foreach u in array array['adm15@test.cl', 'res15@test.cl', 'col15@test.cl', 'mon15@test.cl', 'pro15@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array['{}', '{"area":"A"}', '{"tipos":["Hito"]}', '{"tipos":["Entrega"]}', '{"tipos":["Vencimiento"]}', '{"ini":"PRJ-153"}', '{"listaDesde":"2026-10-28","listaHasta":"2026-10-28"}']::jsonb[] loop
      f := f || '{"desde":"2026-10-01","hasta":"2026-11-30"}';
      with calc as materialized (select public.apih_calculos_base() -> 'ini' c),
      reg as materialized (select v.lista, v.id, substr(v.datos, 4)::jsonb j from public.registros_v v where v.lista in ('APIH_Proyectos', 'APIH_Propuestas', 'APIH_Hitos', 'APIH_Decisiones', 'APIH_Riesgos', 'APIH_Comites')),
      ini as (select id, j, lista = 'APIH_Propuestas' or coalesce(j ->> 'tipo', '') = 'Propuesta' prop from reg where lista in ('APIH_Proyectos', 'APIH_Propuestas')),
      ev as (select h.j ->> 'fecha' fe, 0 o, h.id, '' reg, h.j ->> 'ini' ini from reg h join ini i on i.id = h.j ->> 'ini' where h.lista = 'APIH_Hitos' and i.j ->> 'estado' is distinct from 'Stand By'
             union all select coalesce(c -> i.id ->> 'forecast', nullif(i.j ->> 'finEst', ''), i.j ->> 'finPlan'), 1, i.id, '', i.id from ini i, calc
               where i.j ->> 'fase' in ('Planificación', 'Ejecución', 'Transición', 'Cierre') and not coalesce(case when prop then i.j ->> 'estado' in ('Aprobada', 'Rechazada', 'Retirada') else i.j ->> 'estado' in ('Finalizado', 'Cancelado') end, false)
             union all select d.j ->> case when d.lista = 'APIH_Decisiones' then 'limite' else 'fRev' end, case when d.lista = 'APIH_Decisiones' then 2 else 3 end, d.id, '', d.j ->> 'ini'
               from reg d left join ini i on i.id = d.j ->> 'ini'
              where (d.lista = 'APIH_Decisiones' and d.j ->> 'estado' = 'Pendiente' or d.lista = 'APIH_Riesgos' and d.j ->> 'estado' <> 'Cerrado') and i.j ->> 'estado' is distinct from 'Stand By'
             union all select x ->> 'limite', 4, coalesce(x ->> 'id', k.id || '-' || col || '-' || (o - 1)), k.id, coalesce(x ->> 'ini', '') from reg k, unnest(array['acciones', 'compromisos']) col,
                     jsonb_array_elements(k.j -> col) with ordinality y(x, o) where k.lista = 'APIH_Comites' and x ->> 'estado' in ('Abierta', 'Abierto')),
      tipo as (select * from ev where coalesce(fe, '') <> '' and (case o when 0 then 'Hito' when 1 then 'Entrega' else 'Vencimiento' end) in (select jsonb_array_elements_text(coalesce(f -> 'tipos', '["Hito","Entrega","Vencimiento"]')))),
      fil as (select t.*, fe || '|' || o || '|' || id || '|' || reg k from tipo t where (f ->> 'ini' is null or ini = f ->> 'ini')
                 and (f ->> 'area' is null or exists (select 1 from ini i, unnest(string_to_array(i.j ->> 'area', ',')) x where i.id = t.ini and btrim(x) = f ->> 'area'))),
      det as (select * from fil where fe >= coalesce(f ->> 'listaDesde', '2026-10-01') and fe <= coalesce(f ->> 'listaHasta', '2026-11-30'))
      select jsonb_build_object('universo', (select count(*) from tipo), 'filtrados', (select count(*) from fil),
               'dias', coalesce((select jsonb_object_agg(fe, c) from (select fe, count(*) c from fil where fe between '2026-10-01' and '2026-11-30' group by fe) d), '{}'),
               'claves', coalesce((select jsonb_agg(k order by fe collate "C", o, id collate "C", reg collate "C") from det), '[]')) into b;
      esperado := array(select jsonb_array_elements_text(b -> 'claves'));
      foreach lim in array array[4, 500] loop
        visto := '{}'; cur := null;
        loop
          a := public.apih_lista_calendario(f, cur, lim);
          visto := visto || array(select concat_ws('|', e ->> 'f', case e ->> 'k' when 'hito' then 0 when 'ent' then 1 when 'dec' then 2 when 'rsk' then 3 else 4 end, e ->> 'id', coalesce(e ->> 'comite', ''))
                                    from jsonb_array_elements(a -> 'filas') with ordinality x(e, o) order by o);
          n := n + 1; cur := a ->> 'cursor'; exit when cur is null;
        end loop;
        if visto is distinct from esperado or (a ->> 'total')::int <> cardinality(esperado) or a -> 'universo' <> b -> 'universo' or a -> 'filtrados' <> b -> 'filtrados'
           or (select coalesce(jsonb_object_agg(key, value -> 'n'), '{}') from jsonb_each(a -> 'dias')) <> b -> 'dias'
           or exists (select 1 from jsonb_each(a -> 'dias') d where jsonb_array_length(d.value -> 'top') <> least(4, (d.value ->> 'n')::int)) then
          raise exception 'FALLA (%): % % %: % universo % filtrados % · referencia %', etapa, u, f, lim, visto, a -> 'universo', a -> 'filtrados', b;
        end if;
      end loop;
    end loop;
  end loop;
  perform pg_temp.ok(n > 70, etapa || ': ' || n || ' páginas iguales a la referencia en 5 perfiles');
end $$;
select pg_temp.comparar('carga inicial');
select pg_temp.como('nadie@test.cl');
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"C","titulo":"Portal movido","estado":"Stand By"}')::text where id = 'PRJ-151';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"completado":true}')::text where lista = 'APIH_Hitos' and id like 'HIT-150%';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-152';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"fRev":"2026-11-02"}')::text where lista = 'APIH_Riesgos' and id like 'RSG-1500%';
select pg_temp.comparar('después de cambios');
create temp table antes_rev on commit drop as select * from apih_idx.riesgo_rev;
select apih_idx.reconstruir_revision();
select pg_temp.ok(not exists ((select * from antes_rev except all select * from apih_idx.riesgo_rev) union all (select * from apih_idx.riesgo_rev except all select * from antes_rev)),
  'revisiones de riesgos: lo mantenido por disparador es igual a una carga completa');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_calendario(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_calendario(jsonb,text,int)', 'execute'), 'calendario: la función no se ejecuta desde la pantalla todavía');
rollback;
