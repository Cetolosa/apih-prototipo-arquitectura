-- Rendimiento: las funciones de permisos siguen en PL/pgSQL y los cálculos no leen riesgos por iniciativa
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
select pg_temp.ok((select count(*) from pg_proc p join pg_language l on l.oid = p.prolang where p.proname in ('apih_email','apih_rol','apih_ve_area') and l.lanname = 'plpgsql' and p.prosecdef) = 3, 'permisos en PL/pgSQL, security definer');
select pg_temp.ok((select prosrc from pg_proc where proname = 'apih_calculos_base') not like '%->> ''ini'' = i.id%', 'riesgos leídos una vez');
