-- Las lecturas por pantalla quedan publicadas y el arranque deja fuera las listas marcadas con «~»
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
begin; set local role authenticated;
select pg_temp.como('tolosa-christian@aramark.cl');
select pg_temp.ok((public.apih_arranque('{APIH_Proyectos}') ->> 'paginas')::boolean, 'arranque: avisa que hay lectura por página');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(public.apih_arranque('{APIH_Proyectos,APIH_Hitos,~APIH_Hitos}') -> 'filas') f where f ->> 'lista' = 'APIH_Hitos'), 'arranque: la lista marcada no viaja');
select pg_temp.ok(public.apih_arranque('{APIH_Proyectos,~APIH_Hitos}') -> 'filas' = public.apih_arranque('{APIH_Proyectos}') -> 'filas', 'arranque: las demás viajan igual');
select pg_temp.ok(public.apih_contadores('{}'::jsonb) is not null and public.apih_inicio('{}'::jsonb) is not null, 'una sesión ejecuta las lecturas publicadas');
select pg_temp.ok(public.apih_tenedores_cartera('{}'::jsonb, null, 100) = public.apih_tenedores_cartera('{}'::jsonb) and not has_function_privilege('anon', 'public.apih_tenedores_cartera(jsonb,text,int)', 'execute'), 'tenedores: la llamada de la pantalla (con cursor y límite) responde igual');
rollback;
