-- I06 / H49: indicadores financieros por moneda, cohorte y ausencia de datos; línea base y control de cambios en otra moneda
\set ON_ERROR_STOP on
create or replace function pg_temp.como(p_email text) returns void language plpgsql as
$$ begin perform set_config('request.jwt.claims', json_build_object('email', p_email)::text, true); end $$;
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as
$$ begin if not coalesce(c, false) then raise exception 'FALLA: %', m; end if; raise notice 'ok  %', m; end $$;
create or replace function pg_temp.falla(q text, m text, patron text) returns void language plpgsql as
$$ begin begin execute q; exception when others then if sqlerrm like patron then raise notice 'ok  %', m; return; end if; raise exception 'FALLA: % (error inesperado: %)', m, sqlerrm; end; raise exception 'FALLA: % (no falló)', m; end $$;
delete from public.registros where lista in ('APIH_Proyectos','APIH_Riesgos','APIH_Config');
delete from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas','APIH_Hitos','APIH_Riesgos','APIH_Cambios','APIH_Config');
delete from public.perfiles where email in ('adm@test.cl','sm@test.cl');
insert into public.perfiles (email, nombre, rol, app_rol, areas, ve_montos, ve_todo) values
 ('adm@test.cl','Ada Administra','admin','Administra','{}',true,true), ('sm@test.cl','Sin Montos','editor','Colaborador','{A}',false,false);
insert into public.registros(lista, id, datos)
select 'APIH_Proyectos', x.id, 'p1.' || (jsonb_build_object('id', x.id, 'titulo', x.id, 'area', 'A', 'tipo', 'Proyecto', 'fase', 'Ejecución', 'estado', x.estado, 'rag', 'Verde', 'categoria', x.cat, 'deps', '[]'::jsonb,
    'inicioPlan', '2026-01-01', 'finPlan', '2026-12-31', 'moneda', x.mon) || x.j)::text
  from (values ('PRJ-001','En curso','CLP','K1','{"presupuesto":100,"gastado":50,"beneficio":150,"ahorroReal":30}'::jsonb),
               ('PRJ-002','En curso','USD','K1','{"presupuesto":1000,"gastado":1200,"beneficio":2000}'),
               ('PRJ-003','En curso','UF','K2','{"beneficio":500,"gastado":7}'),
               ('PRJ-004','En curso','CLP','K2','{"presupuesto":0,"gastado":900,"beneficio":1000}'),
               ('PRJ-005','Cancelado','CLP','K2','{"presupuesto":999,"gastado":999,"beneficio":1}'),
               ('PRJ-006','En curso','USD','K2','{"presupuesto":1000}')) x(id, estado, mon, cat, j);
insert into public.registros(lista, id, datos) values ('APIH_Config','cfg','p1.{"hoyFija":"2026-10-28"}');
begin; set local role authenticated;
select pg_temp.como('adm@test.cl');
create temp table r on commit drop as select public.apih_inicio('{}') -> 'montos' m, public.apih_finanzas(array['PRJ-001','PRJ-002','PRJ-003','PRJ-004','PRJ-005','PRJ-006'], 'categoria') f, public.apih_calculos() -> 'ini' c, public.apih_lista_portafolio('{}') -> 'totales' -> 'fin' t;
select pg_temp.ok((select (m #>> '{fin,CLP,roi}')::numeric = 50 and (m #>> '{fin,CLP,ejec}')::numeric = 50 from r), 'CLP: cohorte con presupuesto y sin cancelados');
select pg_temp.ok((select (m #>> '{fin,USD,roi}')::numeric = 0 and (m #>> '{fin,USD,ejec}')::numeric = 60 from r), 'USD: se calcula en su moneda');
select pg_temp.ok((select not (m -> 'fin') ? 'UF' from r), 'sin presupuesto no hay indicador (nunca 0 %)');
select pg_temp.ok((select f #> '{montos,fin,CLP,roi}' = m #> '{fin,CLP,roi}' and f #> '{montos,fin,USD,ejec}' = m #> '{fin,USD,ejec}' and t #> '{CLP,ejec}' = m #> '{fin,CLP,ejec}' and t #> '{USD,ejec}' = m #> '{fin,USD,ejec}' from r), 'Inicio, portafolio y finanzas dan lo mismo');
select pg_temp.ok((select (f #>> '{grupos,K1,fin,USD,ejec}')::numeric = 120 and (f #>> '{grupos,K2,fin,USD,ejec}')::numeric = 0 and not (f #> '{grupos,K2,fin}') ? 'CLP' from r), 'por categoría, sin mezclar monedas');
select pg_temp.ok((select (c #>> '{PRJ-001,ejec}')::numeric = 50 and (c #>> '{PRJ-001,realPct}')::numeric = 20 and c #>> '{PRJ-003,roi}' is null and c #>> '{PRJ-003,ejec}' is null and c #>> '{PRJ-006,ejec}' is null and c #>> '{PRJ-006,roi}' is null and c #>> '{PRJ-002,realPct}' is null from r), 'por iniciativa: campo ausente no es cero');
select pg_temp.ok((select public.apih_pantalla_resumen('{}') #> '{montos,fin}' = m -> 'fin' from r), 'resumen ejecutivo igual que Inicio');

-- línea base: guarda su moneda; si la iniciativa cambia de moneda no hay valor ganado
select public.apih_congelar_base('PRJ-001');
select pg_temp.ok(coalesce((public.apih_calculos() -> 'evm') ? 'PRJ-001', false), 'valor ganado en la misma moneda');
select pg_temp.ok((select substr(datos,4)::jsonb #>> '{base,moneda}' from public.registros_v where id='PRJ-001') = 'CLP', 'la línea base registra la moneda');
create temp table ch on commit drop as select public.apih_solicitar_cambio('PRJ-001','Presupuesto','Más','Motivo','',null,200) x;
reset role;
select set_config('apih.interno','on',true);
update public.registros set datos = 'p1.' || (substr(datos,4)::jsonb || '{"moneda":"USD"}')::text where id = 'PRJ-001';
select set_config('apih.interno','off',true);
set local role authenticated;
select pg_temp.ok(not coalesce((public.apih_calculos() -> 'evm') ? 'PRJ-001', false), 'otra moneda que la línea base: sin valor ganado');
select pg_temp.falla(format('select public.apih_resolver_cambio(%L, %L)', (select x ->> 'id' from ch), 'Aprobado'), 'no se aprueba un monto pedido en otra moneda', '%se pidió en CLP%');

select pg_temp.como('sm@test.cl');
select pg_temp.ok((select public.apih_inicio('{}') #> '{montos,fin}' = '{}' and public.apih_finanzas(array['PRJ-002']) #> '{montos,fin}' = '{}' and public.apih_finanzas(array['PRJ-002']) #>> '{items,PRJ-002,ejec}' is null), 'sin permiso de montos no llega ningún indicador');
rollback;
