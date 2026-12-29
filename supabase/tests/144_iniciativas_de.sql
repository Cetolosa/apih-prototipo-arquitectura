-- apih_iniciativas_de: igual que calcular sobre lo que cada perfil lee (registros_v), con el nombre exacto.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(f jsonb) returns text language plpgsql as
$$ begin perform public.apih_iniciativas_de(f); return null; exception when sqlstate '22023' then return sqlerrm; end $$;

-- Referencia: api/src/commands/contadores.ts, iniciativasDe
create or replace function pg_temp.referencia(persona text) returns jsonb language sql as
$$
with v as (select lista, substr(datos, 4)::jsonb j from public.registros_v
            where lista in ('APIH_Proyectos', 'APIH_Propuestas', 'APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones')),
sb as (select j ->> 'id' id from v where lista in ('APIH_Proyectos', 'APIH_Propuestas') and j ->> 'estado' = 'Stand By'),
u as (select j ->> 'ini' ini from v
       where j ->> 'ini' <> '' and case lista when 'APIH_Hitos' then j ->> 'resp' when 'APIH_Riesgos' then j ->> 'dueno'
                                             when 'APIH_Decisiones' then j ->> 'solicita' end = persona
         and not (lista = 'APIH_Decisiones' and j ->> 'ini' in (select id from sb)))
select coalesce(jsonb_agg(ini order by ini collate "C"), '[]') from (select distinct ini from u) z
$$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; s text; a jsonb; b jsonb; n int := 0; con int := 0;
begin
  foreach u in array array['adm144@test.cl', 'res144@test.cl', 'cola144@test.cl', 'colb144@test.cl', 'lec144@test.cl', 'pro144@test.cl', 'nadie144@test.cl'] loop
    perform pg_temp.como(u);
    foreach s in array array['Eva', 'Beto', 'Ada', 'eva', 'Nueva', 'Nadie'] loop
      a := public.apih_iniciativas_de(jsonb_build_object('persona', s)); b := pg_temp.referencia(s);
      if a is distinct from b then raise exception 'FALLA (%): % %: función % · referencia %', etapa, u, s, a, b; end if;
      n := n + 1; if a <> '[]'::jsonb then con := con + 1; end if;
    end loop;
  end loop;
  perform pg_temp.ok(n = 42 and con >= 18, etapa || ': ' || n || ' consultas iguales a la referencia (' || con || ' con iniciativas)');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos) values
 ('adm144@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res144@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola144@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb144@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec144@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro144@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-441,PRJ-444}');
select pg_temp.como('adm144@test.cl');
insert into public.registros(lista, id, datos)
select 'APIH_Proyectos', 'PRJ-44' || n, 'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'PRJ-44' || n, 'titulo', 'T' || n, 'area', a, 'estado', e, 'tipo', 'Proyecto'))::text
from (values (1, 'A', 'En curso'), (2, 'B', 'En curso'), (3, 'C', 'En curso'), (4, 'A', 'Stand By'), (5, null, 'En curso')) v(n, a, e);
insert into public.registros(lista, id, datos)
select l, pre || '-44' || lpad(g::text, 3, '0'),
       'p1.' || (jsonb_strip_nulls(jsonb_build_object('id', pre || '-44' || lpad(g::text, 3, '0'), 'ini', case when g % 9 = 0 then null else 'PRJ-44' || (1 + g % 5) end,
                                                      campo, (array['Eva', 'Beto', 'Ada', 'eva'])[1 + (g / 2) % 4])) || x)::text
from (values ('APIH_Hitos', 'HIT', 'resp', '{"nombre":"h"}'::jsonb), ('APIH_Riesgos', 'RSG', 'dueno', '{"desc":"r"}'), ('APIH_Decisiones', 'DEC', 'solicita', '{"titulo":"d"}')) v(l, pre, campo, x),
     generate_series(1, 45) g;
select pg_temp.comparar('carga inicial');

update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"B"}')::text where id = 'PRJ-441';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Stand By"}')::text where id = 'PRJ-442';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || jsonb_build_object('ini', 'PRJ-443', case lista when 'APIH_Hitos' then 'resp' when 'APIH_Riesgos' then 'dueno' else 'solicita' end, 'Nueva'))::text
 where lista <> 'APIH_Proyectos' and id ~ '-4400[0-6]$';
delete from public.registros where lista <> 'APIH_Proyectos' and id ~ '-4401';
select pg_temp.comparar('después de cambios');

select pg_temp.como('adm144@test.cl');
select pg_temp.ok(pg_temp.falla('{}') like '%falta la persona' and pg_temp.falla('{"persona":""}') like '%falta la persona'
   and pg_temp.falla(jsonb_build_object('persona', repeat('x', 201))) like '%falta la persona', 'iniciativas_de: exige una persona de hasta 200 caracteres');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_iniciativas_de(jsonb)', 'execute')
   and not has_function_privilege('anon', 'public.apih_iniciativas_de(jsonb)', 'execute'), 'iniciativas_de: la función no se ejecuta desde la pantalla todavía');
rollback;
