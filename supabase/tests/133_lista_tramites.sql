-- apih_lista_decisiones, _cambios y _compromisos: igual que calcular sobre lo que cada perfil lee, y conteos iguales a una carga completa.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
-- las iniciativas reales (para filtrar) se leen sin permisos; los títulos, solo de lo visible
create or replace function pg_temp.inis() returns table (id text, j jsonb) language sql security definer as
$$ select distinct on (r.id) r.id, substr(r.datos, 4)::jsonb from public.registros r where r.lista in ('APIH_Proyectos', 'APIH_Propuestas') order by r.id, r.lista collate "C" $$;

-- Referencia: api/src/commands/listasTramites.ts, deReferencia + contar
create or replace function pg_temp.referencia(clase text, f jsonb, cur text, lim int) returns jsonb language sql as
$$
with p as (select public.apih_rol() rol, coalesce((select nombre from public.perfiles where email = public.apih_email()), '') yo, public.apih_hoy()::text hoy, (public.apih_hoy() + 7)::text semana,
                  case clase when 'dec' then 'Pendiente' when 'cam' then 'Solicitado' else 'Abierto' end def,
                  case when clase <> 'acu' then '' when f ->> 'vista' in ('deben', 'todos') then f ->> 'vista' else 'debo' end vista),
vis as (select id, substr(datos, 4)::jsonb j from (select distinct on (id) id, datos from public.registros_v where lista in ('APIH_Proyectos', 'APIH_Propuestas') order by id, lista collate "C") z),
crudo as (
  select r.lista origen, r.id reg, '' k, 0 pos, r.id, substr(r.datos, 4)::jsonb j, substr(r.datos, 4)::jsonb x
    from public.registros_v r where r.lista = case clase when 'dec' then 'APIH_Decisiones' when 'cam' then 'APIH_Cambios' else 'APIH_Compromisos' end
  union all
  select r.lista, r.id, k, (o - 1)::int, coalesce(e ->> 'id', ''), substr(r.datos, 4)::jsonb, e
    from public.registros_v r, unnest(array['acciones', 'compromisos']) k,
         lateral jsonb_array_elements(case when jsonb_typeof(substr(r.datos, 4)::jsonb -> k) = 'array' then substr(r.datos, 4)::jsonb -> k else '[]' end) with ordinality z(e, o)
   where clase = 'acu' and r.lista = 'APIH_Comites'),
base as (
  select c.*, coalesce(c.x ->> 'ini', '') ini, coalesce(c.x ->> 'tipo', '') tipo,
         case when c.origen = 'APIH_Comites' then case when c.x ->> 'estado' in ('Abierta', 'Abierto') then 'Abierto' else 'Cumplido' end else coalesce(c.x ->> 'estado', '') end estado,
         coalesce(case when clase = 'acu' then c.x ->> 'resp' else c.x ->> 'solicita' end, '') persona,
         coalesce(case when clase = 'acu' and c.origen <> 'APIH_Comites' then c.x ->> 'de' end, '') de,
         coalesce(case when clase = 'cam' then c.x ->> 'creada' else c.x ->> 'limite' end, '') fecha,
         concat_ws(' ', variadic case when c.origen = 'APIH_Comites' then array[c.x ->> 'texto', c.x ->> 'resp'] when clase = 'dec' then array[c.x ->> 'titulo', c.x ->> 'recomendacion']
                                      when clase = 'cam' then array[c.x ->> 'desc', c.x ->> 'motivo', c.x ->> 'solicita'] else array[c.x ->> 'texto', c.x ->> 'resp', c.x ->> 'de', c.x ->> 'tema'] end) texto
    from crudo c),
items as (
  select b.*, b.estado = p.def abierto, r.j ij, v.j ->> 'titulo' titulo,
         ((case when b.estado = p.def then '0|' else '1|' end) || case when b.fecha = '' and clase <> 'cam' then '9' else b.fecha end || '|' || b.id || '|' || b.reg || '|' || b.k || '|' || b.pos) collate "C" clave
    from base b cross join p left join pg_temp.inis() r on r.id = b.ini left join vis v on v.id = b.ini),
vivos as (select * from items where ij ->> 'estado' is distinct from 'Stand By'),
uni as (select * from vivos where (ij is null or coalesce(f ->> 'area', '') in ('', 'Todas') or f ->> 'area' in (select btrim(a) from unnest(string_to_array(ij ->> 'area', ',')) a))
                              and (coalesce(f ->> 'persona', '') = '' or coalesce(nullif(persona, ''), ij ->> 'lider', '') = f ->> 'persona')),
tab as (
  select u.* from uni u, p
   where (p.vista in ('', 'todos') or p.vista = 'debo' and u.persona = p.yo or p.vista = 'deben' and u.de = p.yo and u.persona <> p.yo)
     and (coalesce(f ->> 'estado', p.def) = '' or case when clase = 'acu' then (coalesce(f ->> 'estado', p.def) = 'Abierto') = u.abierto else u.estado = coalesce(f ->> 'estado', p.def) end)
     and (coalesce(f ->> 'tipo', '') = '' or u.tipo = f ->> 'tipo')
     and (coalesce(f ->> 'ini', '') = '' or case when f ->> 'ini' = '__gen' then u.ini = '' else u.ini = f ->> 'ini' end)
     and not exists (select 1 from unnest(apih_idx.palabras_de(f ->> 'q')) w where not exists (select 1 from unnest(apih_idx.palabras_de(concat_ws(' ', u.texto, u.titulo))) t where t like w || '%'))),
pag as (select * from tab where coalesce(cur, '') = '' or clave > cur order by clave limit lim + 1),
vst as (select 'todos' v, * from uni union all select 'debo', u.* from uni u, p where u.persona = p.yo union all select 'deben', u.* from uni u, p where u.de = p.yo and u.persona <> p.yo)
select jsonb_build_object(
  'filas', coalesce((select jsonb_agg(case when origen <> 'APIH_Comites' then x || jsonb_build_object('id', id, 'iniTitulo', titulo, 'src', 'acu')
              else jsonb_build_object('id', id, 'texto', coalesce(x ->> 'texto', ''), 'resp', coalesce(x ->> 'resp', ''), 'de', '', 'limite', x -> 'limite', 'ini', case when ini <> '' then ini end,
                     'estado', estado, 'tema', '', 'iniTitulo', titulo, 'src', 'com', 'c', reg, 'k', k, 'comiteFecha', j -> 'fecha') end order by clave) from (select * from pag order by clave limit lim) q), '[]'),
  'cursor', case when (select count(*) from pag) > lim then (select clave from pag order by clave offset lim - 1 limit 1) end,
  'total', (select count(*) from tab))
  || case clase
     when 'dec' then jsonb_build_object('porTipo', coalesce((select jsonb_agg(jsonb_build_object('tipo', tipo, 'pendientes', a, 'resueltas', c) order by tipo collate "C")
                        from (select tipo, count(*) filter (where abierto) a, count(*) filter (where not abierto) c from vivos group by 1) t), '[]'))
     when 'cam' then (select jsonb_build_object('totales', jsonb_build_object('Solicitado', count(*) filter (where estado = 'Solicitado'), 'Aprobado', count(*) filter (where estado = 'Aprobado'),
                        'Rechazado', count(*) filter (where estado = 'Rechazado'), 'todos', count(*))) from vivos)
     else jsonb_build_object(
        'totales', (select jsonb_build_object('abiertos', count(*) filter (where abierto), 'vencidos', count(*) filter (where abierto and fecha <> '' and fecha collate "C" < p.hoy),
                      'semana', count(*) filter (where abierto and fecha collate "C" >= p.hoy and fecha collate "C" <= p.semana), 'cumplidos', count(*) filter (where not abierto))
                    from p left join vst on vst.v = p.vista where vst.v is not null or p.rol is null group by p.hoy, p.semana),
        'vistas', (select jsonb_build_object('debo', count(*) filter (where v = 'debo' and abierto), 'deben', count(*) filter (where v = 'deben' and abierto), 'todos', count(*) filter (where v = 'todos' and abierto)) from vst))
     end
$$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; cur text; lim int; n int := 0; vueltas int; cl text; vacio jsonb := '{"abiertos":0,"vencidos":0,"semana":0,"cumplidos":0}';
begin
  foreach u in array array['adm133@test.cl', 'res133@test.cl', 'cola133@test.cl', 'colb133@test.cl', 'lec133@test.cl', 'pro133@test.cl'] loop
    perform pg_temp.como(u);
    foreach cl in array array['dec', 'cam', 'acu'] loop
      foreach f in array array['{}', '{"area":"A"}', '{"persona":"Eva"}', '{"estado":""}', '{"estado":"Aprobado"}', '{"estado":"Cerrado","vista":"todos"}', '{"vista":"deben"}',
                               '{"vista":"todos","area":"B"}', '{"tipo":"Fecha","estado":""}', '{"ini":"__gen","vista":"todos"}', '{"ini":"PRJ-331","estado":""}',
                               '{"q":"cor","estado":"","vista":"todos"}', '{"q":"punto alfa","vista":"todos"}']::jsonb[] loop
        foreach lim in array array[7, 200] loop
          cur := null; vueltas := 0;
          loop
            a := case cl when 'dec' then public.apih_lista_decisiones(f, cur, lim) when 'cam' then public.apih_lista_cambios(f, cur, lim) else public.apih_lista_compromisos(f, cur, lim) end;
            b := pg_temp.referencia(cl, f, cur, lim);
            if cl = 'acu' and b -> 'totales' = 'null'::jsonb then b := b || jsonb_build_object('totales', vacio); end if;
            if a is distinct from b then
              raise exception 'FALLA (%): % % % lim % cursor %: %', etapa, u, cl, f, lim, cur,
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
  end loop;
  perform pg_temp.ok(n >= 468, etapa || ': ' || n || ' páginas iguales a la referencia en 6 perfiles');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
delete from public.registros where lista = 'APIH_Config' and (id like 'cfg%');
insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.{"hoyFija":"2026-10-28"}');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos) values
 ('adm133@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res133@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola133@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb133@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec133@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro133@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-331,PRJ-334}');
select pg_temp.como('adm133@test.cl');
insert into public.registros(lista, id, datos)
select 'APIH_Proyectos', 'PRJ-33' || n, 'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'PRJ-33' || n, 'titulo', t, 'area', a, 'lider', l, 'estado', e, 'fase', 'Ejecución'))::text
from (values (1, 'Corredor Alfa', 'A', 'Eva', 'En curso'), (2, 'Portal Beta', 'B', 'Beto', 'En curso'), (3, 'Red gamma', 'A, B', 'Eva', 'En curso'),
             (4, 'Común delta', 'Transversal', 'Ada', 'En curso'), (5, 'Sin área', null, null, 'En curso'), (6, 'Detenida', 'A', 'Eva', 'Stand By')) v(n, t, a, l, e);
alter table public.registros disable trigger apih_campos;   -- datos libres, sin el catálogo de campos de los formularios
insert into public.registros(lista, id, datos)
select l, pre || lpad(g::text, 3, '0'), 'p1.' || jsonb_strip_nulls(jsonb_build_object('id', pre || lpad(g::text, 3, '0'), 'ini', case when g % 9 = 0 then null else 'PRJ-33' || (1 + g % 6) end,
         'tipo', case l when 'APIH_Decisiones' then (array['Mantener', 'Pausar', null])[1 + g % 3] else (array['Alcance', 'Fecha', null])[1 + g % 3] end, 'titulo', 'Cortar alcance ' || g, 'desc', 'Correr plazo ' || g, 'texto', 'Punto de control ' || g,
         'estado', (case l when 'APIH_Decisiones' then array['Pendiente', 'Aprobada', 'Pendiente'] when 'APIH_Cambios' then array['Solicitado', 'Aprobado', 'Rechazado'] else array['Abierto', 'Cumplido', 'Abierto'] end)[1 + g % 3],
         'solicita', (array['Eva', 'Beto', '', 'Lia'])[1 + g % 4], 'resp', (array['Eva', 'Beto', '', 'Lia'])[1 + g % 4], 'de', (array['Ada', 'Eva', 'Beto'])[1 + g % 3],
         'limite', case when g % 7 <> 0 then (date '2026-10-28' + g % 40 - 15)::text end, 'creada', (date '2026-10-28' - g % 30)::text, 'monto', case when g % 5 = 0 then 100 end))::text
  from (values ('APIH_Decisiones', 'DEC-33'), ('APIH_Cambios', 'CAM-33'), ('APIH_Compromisos', 'CMP-33')) v(l, pre), generate_series(1, 90) g;
insert into public.registros(lista, id, datos)
select 'APIH_Comites', 'COM-33' || c, 'p1.' || jsonb_build_object('id', 'COM-33' || c, 'fecha', '2026-10-20', 'estado', 'Realizado',
   'acciones', (select jsonb_agg(jsonb_build_object('id', 'ACC-' || c || '-' || g, 'texto', 'Punto alfa ' || g, 'resp', (array['Eva', 'Beto', 'Ada'])[1 + g % 3], 'ini', 'PRJ-33' || (1 + (g + c) % 6),
                        'estado', case when g % 3 = 0 then 'Cerrada' else 'Abierta' end, 'limite', (date '2026-10-28' + g - 3)::text)) from generate_series(1, 6) g))::text
  from generate_series(1, 3) c;
select pg_temp.comparar('carga inicial');
select pg_temp.como('adm133@test.cl');

update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"B","titulo":"Corredor movido","lider":"Beto"}')::text where id = 'PRJ-331';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Stand By"}')::text where id = 'PRJ-332';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"En curso"}')::text where id = 'PRJ-336';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Aprobado","resp":"Rene"}')::text where id like 'CMP-3300%';
update public.registros set datos = 'p1.' || jsonb_set(substr(datos, 4)::jsonb, '{acciones,0,estado}', '"Cerrada"')::text where id = 'COM-331';
delete from public.registros where id like 'DEC-3301%' or id = 'COM-332';
delete from public.registros where lista = 'APIH_Proyectos' and id = 'PRJ-335';
select pg_temp.comparar('después de cambios');

create temp table antes_t on commit drop as select * from apih_idx.tramites;
create temp table antes_n on commit drop as select * from apih_idx.tramites_n;
select apih_idx.reconstruir();
select pg_temp.ok(not exists ((select * from antes_t except all select * from apih_idx.tramites) union all (select * from apih_idx.tramites except all select * from antes_t))
   and not exists ((select * from antes_n except all select * from apih_idx.tramites_n) union all (select * from apih_idx.tramites_n except all select * from antes_n)),
  'trámites: lo mantenido por disparador es igual a una carga completa');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_decisiones(jsonb,text,int)', 'execute')
   and not has_function_privilege('authenticated', 'public.apih_lista_cambios(jsonb,text,int)', 'execute')
   and not has_function_privilege('authenticated', 'public.apih_lista_compromisos(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_compromisos(jsonb,text,int)', 'execute'), 'trámites: las funciones no se ejecutan desde la pantalla todavía');
rollback;
