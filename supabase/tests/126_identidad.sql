-- Rendimiento: identidad resuelta una vez y mantener sin el cálculo completo
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
select pg_temp.ok(not exists (select 1 from pg_proc where proname in ('apih_rol','apih_ve_montos','apih_ve_area','apih_edita_area','apih_escribe','apih_solo_lectura','apih_gobierna','apih_puede_config','apih_contexto','apih_perfil') and prosrc ~ 'email = (public\.)?apih_email\(\)'), 'identidad una vez por consulta');
select pg_temp.ok((select prosrc from pg_proc where proname = 'apih_mantener') not like '%apih_calculos()%', 'mantener usa solo la base');
begin; select set_config('request.jwt.claims', '{"email":"tolosa-christian@aramark.cl"}', true);
select pg_temp.ok(public.apih_calculos() -> 'ini' = public.apih_calculos_base() -> 'ini', 'la base trae el mismo «ini» que el cálculo completo');
rollback;
