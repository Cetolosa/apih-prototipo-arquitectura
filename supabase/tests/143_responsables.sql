-- apih_responsables: igual que calcular sobre lo que cada perfil lee (registros_v), y conteos mantenidos iguales a una carga completa.
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;

-- Referencia: api/src/commands/contadores.ts, responsables
create or replace function pg_temp.referencia() returns jsonb language sql as
$$
with v as (select lista, substr(datos, 4)::jsonb j from public.registros_v
            where lista in ('APIH_Proyectos', 'APIH_Propuestas', 'APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones')),
sb as (select j ->> 'id' id from v where lista in ('APIH_Proyectos', 'APIH_Propuestas') and j ->> 'estado' = 'Stand By'),
u as (select case lista when 'APIH_Hitos' then j ->> 'resp' when 'APIH_Riesgos' then j ->> 'dueno' else j ->> 'solicita' end n
        from v where lista in ('APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones') and j ->> 'ini' <> ''
         and not (lista = 'APIH_Decisiones' and j ->> 'ini' in (select id from sb)))
select coalesce(jsonb_agg(n order by n collate "C"), '[]') from (select distinct n from u where n <> '') z
$$;

create or replace function pg_temp.comparar(etapa text) returns void language plpgsql as
$$
declare u text; a jsonb; b jsonb; con int := 0;
begin
  foreach u in array array['adm143@test.cl', 'res143@test.cl', 'cola143@test.cl', 'colb143@test.cl', 'lec143@test.cl', 'pro143@test.cl', 'nadie143@test.cl'] loop
    perform pg_temp.como(u);
    a := public.apih_responsables(); b := pg_temp.referencia();
    if a is distinct from b then raise exception 'FALLA (%): %: función % · referencia %', etapa, u, a, b; end if;
    if a <> '[]'::jsonb then con := con + 1; end if;
  end loop;
  perform pg_temp.ok(con >= 6, etapa || ': responsables iguales a la referencia en 7 perfiles');
end $$;

begin;
delete from public.registros where lista like 'APIH\_%' and lista not in ('APIH_Config', 'APIH_Roles');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_todo, proyectos) values
 ('adm143@test.cl', 'Ada', 'admin', 'Administra', '{}', false, '{}'), ('res143@test.cl', 'Rene', 'editor', 'Responsable', '{B}', false, '{}'),
 ('cola143@test.cl', 'Eva', 'editor', 'Colaborador', '{A}', false, '{}'), ('colb143@test.cl', 'Beto', 'editor', 'Colaborador', '{B,C}', false, '{}'),
 ('lec143@test.cl', 'Lia', 'lector', 'Invitado', '{B}', false, '{}'), ('pro143@test.cl', 'Pia', 'editor', 'Colaborador', '{A}', true, '{PRJ-431,PRJ-434}');
select pg_temp.como('adm143@test.cl');
insert into public.registros(lista, id, datos)
select 'APIH_Proyectos', 'PRJ-43' || n, 'p1.' || jsonb_strip_nulls(jsonb_build_object('id', 'PRJ-43' || n, 'titulo', 'T' || n, 'area', a, 'estado', e, 'tipo', 'Proyecto'))::text
from (values (1, 'A', 'En curso'), (2, 'B', 'En curso'), (3, 'C', 'En curso'), (4, 'A', 'Stand By'), (5, null, 'En curso')) v(n, a, e);
insert into public.registros(lista, id, datos)
select l, pre || '-43' || lpad(g::text, 3, '0'),
       'p1.' || jsonb_strip_nulls(jsonb_build_object('id', pre || '-43' || lpad(g::text, 3, '0'), 'ini', case when g % 9 = 0 then null else 'PRJ-43' || (1 + g % 5) end, 'nombre', case when l = 'APIH_Hitos' then 'h' end,
                                                     'desc', case when l = 'APIH_Riesgos' then 'r' end, 'titulo', case when l = 'APIH_Decisiones' then 'd' end,
                                                     campo, pre || ' de ' || (1 + g % 5) || '-' || (g % 3)))::text
from (values ('APIH_Hitos', 'HIT', 'resp'), ('APIH_Riesgos', 'RSG', 'dueno'), ('APIH_Decisiones', 'DEC', 'solicita')) v(l, pre, campo), generate_series(1, 45) g;
select pg_temp.comparar('carga inicial');

update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"area":"B"}')::text where id = 'PRJ-431';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || '{"estado":"Stand By"}')::text where id = 'PRJ-432';
update public.registros set datos = 'p1.' || (substr(datos, 4)::jsonb || jsonb_build_object('ini', 'PRJ-433', case lista when 'APIH_Hitos' then 'resp' when 'APIH_Riesgos' then 'dueno' else 'solicita' end, 'Nueva'))::text where lista <> 'APIH_Proyectos' and id ~ '-4300[0-6]$';
delete from public.registros where id ~ '-4301' and lista <> 'APIH_Proyectos';
select pg_temp.comparar('después de cambios');

create temp table antes_p on commit drop as select * from apih_idx.personas;
select apih_idx.reconstruir();
select pg_temp.ok(not exists ((select * from antes_p except all select * from apih_idx.personas) union all (select * from apih_idx.personas except all select * from antes_p)),
  'personas: lo mantenido por disparador es igual a una carga completa');
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_responsables()', 'execute')
   and not has_function_privilege('anon', 'public.apih_responsables()', 'execute'), 'responsables: la función no se ejecuta desde la pantalla todavía');
rollback;
