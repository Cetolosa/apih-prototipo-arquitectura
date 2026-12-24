-- Rendimiento: una sola consulta de indicadores y lectura de solo lo que cambió
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
select pg_temp.ok(not has_function_privilege('authenticated', 'public.apih_cielo_de(jsonb)', 'execute') and not has_function_privilege('authenticated', 'public.apih_trabajo_de(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public.apih_calculos_de(jsonb)', 'execute'), 'las partes no se pueden llamar desde fuera');
select pg_temp.ok(not has_function_privilege('anon', 'public.apih_indicadores()', 'execute') and not has_function_privilege('anon', 'public.apih_cambios(text[], timestamptz)', 'execute'), 'sin acceso anónimo');
begin; select set_config('request.jwt.claims', '{"email":"tolosa-christian@aramark.cl"}', true);
select pg_temp.ok(public.apih_indicadores() = jsonb_build_object('calculos', public.apih_calculos(), 'cielo', public.apih_cielo(), 'trabajo', public.apih_trabajo()), 'la consulta única entrega lo mismo que las tres');
select pg_temp.ok(public.apih_cambios(array['APIH_Proyectos'], now() + interval '1 day') -> 'filas' = '[]'::jsonb, 'sin cambios no viajan filas');
select pg_temp.ok(jsonb_array_length(coalesce(public.apih_cambios(array['APIH_Proyectos'], now()) #> '{ids,APIH_Proyectos}', '[]'::jsonb)) = (select count(*) from public.registros_v where lista = 'APIH_Proyectos'), 'la lista de visibles viene completa');
select pg_temp.ok(jsonb_array_length(public.apih_cambios(array['APIH_Proyectos'], '2000-01-01') -> 'filas') = (select count(*) from public.registros_v where lista = 'APIH_Proyectos'), 'desde el principio vienen todas');
rollback;
