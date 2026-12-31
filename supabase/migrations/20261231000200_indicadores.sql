-- H49 / I06: una sola regla de indicadores financieros, en el servidor. Por moneda, sin convertir ni mezclar; sin denominador = null.
create schema if not exists apih_idx;

-- LA regla. Recibe sumas de UNA moneda (o de una iniciativa) sobre la cohorte con presupuesto > 0, y qué montos ve quien llama.
-- ROI = (beneficio − presupuesto) / presupuesto; sin presupuesto o sin beneficio declarado: no disponible.
create or replace function public.apih_indicador(p float8, g float8, b float8, ve_p boolean default true, ve_g boolean default true, ve_b boolean default true)
returns jsonb language sql immutable as
$$ select jsonb_build_object(
     'pres', case when ve_p then coalesce(p, 0) end,
     'gas', case when ve_g then coalesce(g, 0) end,
     'ben', case when ve_b then coalesce(b, 0) end,
     'ejec', case when ve_p and ve_g and p > 0 and g is not null then g / p * 100 end,
     'roi', case when ve_p and ve_b and p > 0 and b > 0 then (b - p) / p * 100 end) $$;

-- indicadores de UNA iniciativa: un campo ausente no es un cero
create or replace function public.apih_indicadores_ini(j jsonb) returns jsonb language sql stable set search_path = public as
$$ select jsonb_build_object(
     'roi', public.apih_indicador(public.apih_num(j, 'presupuesto'), null, public.apih_num(j, 'beneficio')) -> 'roi',
     'ejec', case when j ? 'gastado' and j ->> 'gastado' is distinct from '' then public.apih_indicador(public.apih_num(j, 'presupuesto'), public.apih_num(j, 'gastado'), null) -> 'ejec' end,
     'realPct', case when public.apih_num(j, 'beneficio') > 0 and j ? 'ahorroReal' and j ->> 'ahorroReal' is distinct from '' then public.apih_num(j, 'ahorroReal') / public.apih_num(j, 'beneficio') * 100 end) $$;

revoke all on function public.apih_indicador(float8, float8, float8, boolean, boolean, boolean), public.apih_indicadores_ini(jsonb) from public, anon, authenticated;

-- Indicadores de un conjunto de iniciativas que la pantalla ya tiene (vista de propuestas, presentaciones, exportaciones).
-- Excluye canceladas; respeta visibilidad y permiso de montos; p_grupo desglosa sin mezclar monedas.
create or replace function public.apih_finanzas(p_ids text[], p_grupo text default '') returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare p public.perfiles; ve_p boolean; ve_g boolean; ve_b boolean; r jsonb;
begin
  if public.apih_rol() is null then return '{}'::jsonb; end if;
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  ve_p := apih_idx.ve_monto(p, 'presupuesto'); ve_g := apih_idx.ve_monto(p, 'gastado'); ve_b := apih_idx.ve_monto(p, 'beneficio');
  with t as materialized (
    select v.id, v.moneda, v.presupuesto pr, v.gastado ga, v.beneficio be, v.estado,
           coalesce(case when coalesce(p_grupo, '') in ('categoria', 'area', 'lider', 'fase', 'rag', 'prioridad', 'estado') then substr(x.datos, 4)::jsonb ->> p_grupo end, '') g
      from apih_idx.portafolio('', coalesce(p_ids, '{}')) v join public.registros x on x.lista = v.lista and x.id = v.id
     where v.en),
  v as materialized (select * from t where estado <> 'Cancelado'),
  -- por moneda: sumas declaradas de todas, e indicadores sobre la cohorte con presupuesto
  b as (select case when grouping(g) = 0 then g end g, moneda, sum(pr order by id) pr, sum(ga order by id) ga, sum(be order by id) be,
               sum(pr order by id) filter (where pr > 0) cp, sum(ga order by id) filter (where pr > 0) cg, sum(be order by id) filter (where pr > 0) cb
          from v group by grouping sets ((moneda), (g, moneda))),
  -- terciles de beneficio y de saldo por ejecutar, dentro de cada moneda (para clasificar impacto y esfuerzo)
  o as (select moneda, array_agg(be order by be) bs, array_agg(greatest(0, pr - ga) order by greatest(0, pr - ga)) rs, count(*)::int n from t group by moneda)
  select jsonb_build_object(
    'montos', jsonb_build_object(
      'pres', (select coalesce(jsonb_object_agg(moneda, pr) filter (where pr <> 0 and ve_p), '{}') from b where g is null),
      'gas', (select coalesce(jsonb_object_agg(moneda, ga) filter (where ga <> 0 and ve_g), '{}') from b where g is null),
      'beneficio', (select coalesce(jsonb_object_agg(moneda, be) filter (where be <> 0 and ve_b), '{}') from b where g is null),
      'fin', (select coalesce(jsonb_object_agg(moneda, public.apih_indicador(cp, cg, cb, ve_p, ve_g, ve_b)) filter (where cp is not null and ve_p), '{}') from b where g is null)),
    'grupos', case when coalesce(p_grupo, '') = '' then '{}'::jsonb else (select coalesce(jsonb_object_agg(g, x), '{}') from (
        select g, jsonb_build_object('pres', coalesce(jsonb_object_agg(moneda, pr) filter (where pr <> 0 and ve_p), '{}'),
                 'fin', coalesce(jsonb_object_agg(moneda, public.apih_indicador(cp, cg, cb, ve_p, ve_g, ve_b)) filter (where cp is not null and ve_p), '{}')) x
          from b where g is not null group by g) q) end,
    'items', (select coalesce(jsonb_object_agg(t.id, jsonb_build_object(
        'ejec', public.apih_indicador(t.pr, t.ga, t.be, ve_p, ve_g, ve_b) -> 'ejec',
        'impacto', case when ve_b then case when t.be >= o.bs[(o.n * 2) / 3 + 1] then 'Alto' when t.be >= o.bs[o.n / 3 + 1] then 'Medio' else 'Bajo' end end,
        'esfuerzo', case when ve_p and ve_g then case when greatest(0, t.pr - t.ga) >= o.rs[(o.n * 2) / 3 + 1] then 'Alto' when greatest(0, t.pr - t.ga) >= o.rs[o.n / 3 + 1] then 'Medio' else 'Bajo' end end)), '{}')
      from t join o using (moneda)),
    'n', (select count(*) from v), 'conPresupuesto', case when ve_p then (select count(*) from v where pr > 0) end)
    into r;
  return r;
end $$;
revoke all on function public.apih_finanzas(text[], text) from public, anon;
grant execute on function public.apih_finanzas(text[], text) to authenticated;

-- reescribe una función vigente cambiando fragmentos exactos; falla si el fragmento ya no existe (y no hace nada si ya está aplicado)
create or replace function apih_idx.parchar(f regprocedure, viejo text, nuevo text) returns void language plpgsql as
$$
declare d text := pg_get_functiondef(f);
begin
  if position(nuevo in d) > 0 then return; end if;
  if position(viejo in d) = 0 then raise exception 'indicadores: % cambió, revisar el fragmento «%»', f, left(viejo, 80); end if;
  execute replace(d, viejo, nuevo);
end $$;
revoke all on function apih_idx.parchar(regprocedure, text, text) from public, anon, authenticated;

do $mig$
declare f regprocedure; cohorte text;
begin
  -- Inicio: indicadores de proyectos (sin cancelados) y del pipeline vivo
  cohorte := $c$(select coalesce(jsonb_object_agg(moneda, public.apih_indicador(sp, sg, sb, ve_p, ve_g, ve_b)), '{}') from (select moneda, sum(presupuesto order by id) sp, sum(gastado order by id) sg, sum(beneficio order by id) sb from %s and presupuesto > 0 group by moneda) q where ve_p)$c$;
  perform apih_idx.parchar('public.apih_inicio(jsonb)', $v$'montos', jsonb_build_object($v$,
    $n$'montos', jsonb_build_object('fin', $n$ || format(cohorte, $x$l where estado <> 'Cancelado'$x$) || $n$, 'finPipe', $n$ || format(cohorte, 'pl where true') || ', ');
  perform apih_idx.parchar('public.apih_pantalla_resumen(jsonb)', $v$'montos', jsonb_build_object('pres', base #> '{montos,pres}',$v$,
    $n$'montos', jsonb_build_object('fin', base #> '{montos,fin}', 'pres', base #> '{montos,pres}',$n$);

  -- Portafolio: la ejecución se mide sobre proyectos no cancelados con presupuesto (antes: gasto de proyectos / presupuesto de todo lo listado)
  f := 'public.apih_lista_portafolio(jsonb,text,int)';
  perform apih_idx.parchar(f, 'select r.id, r.es_prop, r.moneda, r.presupuesto, r.gastado, r.beneficio, r.avance,', 'select r.id, r.es_prop, r.estado, r.moneda, r.presupuesto, r.gastado, r.beneficio, r.avance,');
  perform apih_idx.parchar(f, $v$''atrasados'', (select count(*) from t where atrasado))'$v$,
    $n$''atrasados'', (select count(*) from t where atrasado),
             ''fin'', (select coalesce(jsonb_object_agg(moneda, public.apih_indicador(sp, sg, sb, $8, $9, $10)), ''{}'') from (select moneda, sum(presupuesto order by id) sp, sum(gastado order by id) sg, sum(beneficio order by id) sb from t where not es_prop and estado <> ''Cancelado'' and presupuesto > 0 group by moneda) q where $8))'$n$);

  -- Por iniciativa (y su copia acotada de la ficha)
  foreach f in array array['public.apih_calculos_base()'::regprocedure, 'apih_idx.acotado_apih_calculos_base()'::regprocedure] loop
    perform apih_idx.parchar(f, $v$'roi', case when public.apih_num(j, 'presupuesto') > 0 then ((public.apih_num(j, 'beneficio') - public.apih_num(j, 'presupuesto')) / public.apih_num(j, 'presupuesto')) * 100 end,$v$,
      $n$'roi', public.apih_indicadores_ini(j) -> 'roi', 'ejec', public.apih_indicadores_ini(j) -> 'ejec', 'realPct', public.apih_indicadores_ini(j) -> 'realPct',$n$);
  end loop;

  -- Valor ganado: una línea base en otra moneda que la iniciativa no es comparable
  perform apih_idx.parchar('apih_idx.fila_resumen(text,text,text,jsonb,jsonb,text[],text[])', $v$r.base_pres := public.apih_num(b, 'pres');$v$,
    $n$r.base_pres := case when coalesce(b ->> 'moneda', r.moneda) = r.moneda then public.apih_num(b, 'pres') else 0 end;$n$);
  perform apih_idx.parchar('public.apih_hallazgos(jsonb)', $v$or not (public.apih_num(b, 'pres') > 0)$v$,
    $n$or not (public.apih_num(b, 'pres') > 0) or coalesce(b ->> 'moneda', j ->> 'moneda', 'CLP') <> coalesce(j ->> 'moneda', 'CLP')$n$);
  perform apih_idx.parchar('public.apih_congelar_base(text,boolean)', $v$'pres', public.apih_num(j, 'presupuesto'),$v$,
    $n$'pres', public.apih_num(j, 'presupuesto'), 'moneda', coalesce(j ->> 'moneda', 'CLP'),$n$);

  -- Control de cambios: el presupuesto propuesto está en la moneda que tenía la iniciativa al pedirlo
  perform apih_idx.parchar('public.apih_solicitar_cambio(text,text,text,text,text,date,numeric)', $v$'pNue', coalesce(p_pnue, 0), $v$,
    $n$'pNue', coalesce(p_pnue, 0), 'moneda', coalesce(i ->> 'moneda', 'CLP'), $n$);
  select oid::regprocedure into f from pg_proc where proname = 'apih_resolver_cambio' and pronamespace = 'public'::regnamespace;
  perform apih_idx.parchar(f, $v$perform set_config('apih.interno', 'on', true);
  c := c || jsonb_build_object('estado', p_estado,$v$,
    $n$if ap and coalesce((c ->> 'pNue')::numeric, 0) > 0 and c ? 'moneda' and c ->> 'moneda' <> coalesce(i ->> 'moneda', 'CLP') then
    raise exception 'APIH: el presupuesto se pidió en % y la iniciativa hoy está en %; rechaza la solicitud y pide una nueva', c ->> 'moneda', coalesce(i ->> 'moneda', 'CLP') using errcode = '22023', hint = 'pNue'; end if;
  perform set_config('apih.interno', 'on', true);
  c := c || jsonb_build_object('estado', p_estado,$n$);
end $mig$;


insert into public.apih_campos (lista, campo) values ('APIH_Cambios', 'moneda') on conflict do nothing;
