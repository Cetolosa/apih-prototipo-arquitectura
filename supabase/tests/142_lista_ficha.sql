-- apih_lista_ficha: la iniciativa, lo que cuelga de ella y sus dependencias, igual que leyendo registros_v, perfil por perfil.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(f jsonb) returns text language plpgsql as
$$ begin perform public.apih_lista_ficha(f); return null; exception when sqlstate '22023' then return sqlerrm; end $$;

-- Referencia: api/src/commands/listaRegistros.ts, listaFicha e hijasDe
create or replace function pg_temp.referencia(f jsonb) returns jsonb language sql as
$$
with v as (select lista, id, substr(datos, 4)::jsonb j, puede_editar from public.registros_v
            where lista in ('APIH_Proyectos', 'APIH_Propuestas', 'APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones', 'APIH_Cambios', 'APIH_Compromisos', 'APIH_Bitacora')),
l(lista, o) as (values ('APIH_Proyectos', 1), ('APIH_Propuestas', 2), ('APIH_Hitos', 3), ('APIH_Riesgos', 4), ('APIH_Decisiones', 5), ('APIH_Cambios', 6), ('APIH_Compromisos', 7), ('APIH_Bitacora', 8)),
inis(id, o) as (select x, o from jsonb_array_elements_text(coalesce(f -> 'inis', jsonb_build_array(f ->> 'ini'))) with ordinality a(x, o)),
cab as (select v.*, l.o from v join l using (lista) where l.o <= 2 and v.id = f ->> 'ini' and not f ? 'inis'),
hijas as (
  select v.*, i.o oi, l.o ol, row_number() over (partition by v.lista, i.id order by
           case when v.lista = 'APIH_Bitacora' and not f ? 'inis' then v.j ->> 'ts' end collate "C" desc,
           case when v.lista = 'APIH_Bitacora' and not f ? 'inis' then v.id end collate "C" desc, v.id collate "C") n
    from inis i join v on v.j ->> 'ini' = i.id join l on l.lista = v.lista and l.o > 2
   where case when f ? 'inis' then exists (select 1 from v p where p.lista in ('APIH_Proyectos', 'APIH_Propuestas') and p.id = i.id)
                                    and (v.lista <> 'APIH_Bitacora' or v.j ->> 'ts' >= f ->> 'desde' collate "C")
              else exists (select 1 from cab) end),
dep as (select v.*, l.o ol, c.o * 1000 + y.ox od from cab c cross join lateral jsonb_array_elements_text(c.j -> 'deps') with ordinality y(x, ox)
          join v on v.id = y.x join l on l.lista = v.lista and l.o <= 2 where y.x <> f ->> 'ini'),
todo as (
  select 1 g, o::bigint a, 0::bigint b, 0::bigint c, id, lista, j, puede_editar from cab
  union all select 2, oi, ol, n, id, lista, j, puede_editar from hijas where not (lista = 'APIH_Bitacora' and not f ? 'inis' and n > 25)
  union all select 3, ol, od, 0, id, lista, j, puede_editar from dep)
select jsonb_build_object('filas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'lista', lista, 'registro', j, 'puedeEditar', puede_editar) order by g, a, b, c) from todo), '[]'), 'cursor', null)
$$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; f jsonb; a jsonb; b jsonb; n int := 0; con int := 0;
begin
  foreach u in array array['adm142@test.cl', 'res142@test.cl', 'cola142@test.cl', 'lec142@test.cl', 'pro142@test.cl', 'nadie142@test.cl'] loop
    perform pg_temp.como(u);
    foreach f in array array['{"ini":"PRJ-421"}', '{"ini":"PRJ-422"}', '{"ini":"PRJ-423"}', '{"ini":"PRJ-424"}', '{"ini":"no-existe"}', '{"inis":["PRJ-421","PRJ-422","no-existe"]}',
                             '{"inis":["PRJ-423","PRJ-421"],"desde":"2026-10-20"}', '{"inis":[]}']::jsonb[] loop
      a := public.apih_lista_ficha(f);
      b := pg_temp.referencia(f);
      if a is distinct from b then
        raise exception 'FALLA (%): % %: función % · referencia %', etapa, u, f,
          (select jsonb_agg(e ->> 'id') from jsonb_array_elements(a -> 'filas') e), (select jsonb_agg(e ->> 'id') from jsonb_array_elements(b -> 'filas') e);
      end if;
      n := n + 1; if a -> 'filas' <> '[]'::jsonb then con := con + 1; end if;
    end loop;
  end loop;
  perform pg_temp.ok(n = 48 and con >= 15, etapa || ': ' || n || ' lecturas iguales a la referencia (' || con || ' con filas)');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, ve_montos, proyectos) values
 ('adm142@test.cl', 'Ada', 'admin', 'Administra', '{}', false, true, '{}'), ('res142@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, false, '{}'),
 ('cola142@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, false, '{}'), ('lec142@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, false, '{}'),
 ('pro142@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, false, '{PRJ-421,PRJ-423}');
select pg_temp.como('adm142@test.cl');
insert into public.registros(lista, id, datos)
select 'APIH_Proyectos', 'PRJ-42' || n, 'p1.' || jsonb_build_object('id', 'PRJ-42' || n, 'titulo', 'T' || n, 'area', a, 'tipo', 'Proyecto', 'estado', 'En curso', 'presupuesto', 100, 'deps', d)::text
from (values (1, 'A', '["PRJ-422","PRJ-424","PRJ-421","no-existe"]'::jsonb), (2, 'B', '[]'), (3, 'A, B', '["PRJ-421"]'), (4, 'Transversal', '[]')) v(n, a, d);
insert into public.registros(lista, id, datos)
select l, pre || '-42' || lpad(g::text, 3, '0'),
       'p1.' || (jsonb_build_object('id', pre || '-42' || lpad(g::text, 3, '0'), 'ini', 'PRJ-42' || (1 + g % 3)) || x)::text
from (values ('APIH_Hitos', 'HIT', '{"nombre":"h"}'::jsonb), ('APIH_Riesgos', 'RSG', '{"desc":"r"}'), ('APIH_Decisiones', 'DEC', '{"titulo":"d"}'),
             ('APIH_Cambios', 'CAM', '{"desc":"c"}'), ('APIH_Compromisos', 'CMP', '{"texto":"c"}')) v(l, pre, x), generate_series(1, 9) g;
insert into public.registros(lista, id, datos)
select 'APIH_Bitacora', 'BIT-42' || lpad(g::text, 3, '0'),
       'p1.' || jsonb_build_object('id', 'BIT-42' || lpad(g::text, 3, '0'), 'ini', 'PRJ-42' || (1 + g % 3), 'tipo', 'Cambio',
                                   'ts', '2026-10-' || lpad((1 + g / 4)::text, 2, '0') || 'T10:00', 'texto', 'Presupuesto: 4500; nota ' || g)::text
  from generate_series(1, 100) g;
select pg_temp.comparar('carga inicial');

update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"B"}')::text where id = 'PRJ-421';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"ini":"PRJ-422"}')::text where lista <> 'APIH_Proyectos' and id ~ '-4200[0-4]$';
delete from public.registros where lista = 'APIH_Hitos' and id = 'HIT-42006';
select pg_temp.comparar('después de cambios');

select pg_temp.como('adm142@test.cl');
select pg_temp.ok(pg_temp.falla('{}') like '%falta la iniciativa' and pg_temp.falla(jsonb_build_object('inis', (select jsonb_agg('x' || g) from generate_series(1, 51) g))) like '%50%',
  'ficha: exige la iniciativa y admite hasta 50');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_lista_ficha(jsonb,text,int)', 'execute')
   and not has_function_privilege('anon', 'public.apih_lista_ficha(jsonb,text,int)', 'execute'), 'ficha: la función no se ejecuta desde la pantalla todavía');
rollback;
