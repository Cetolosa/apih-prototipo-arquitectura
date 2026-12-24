-- Rendimiento, sin cambiar resultados ni permisos:
--  1) apih_indicadores(): cálculos, cocina y «Mi trabajo» en una sola consulta, con la base calculada una vez (antes, una por cada consulta);
--  2) apih_cambios(): tras guardar, solo viajan los registros que cambiaron, más la lista de los visibles (para notar bajas).
create or replace function public.apih_calculos_de(c jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$ declare h jsonb := public.apih_hallazgos(c);
begin return c || jsonb_build_object('hallazgos', h -> 'hallazgos', 'puntajes', h -> 'puntajes', 'evm', h -> 'evm', 'sem', h -> 'sem', 'cambios', h -> 'cambios', 'capacidad', public.apih_capacidad(c),
                                      'notif', public.apih_avisos(c), 'resumen', public.apih_resumen(c), 'personas', public.apih_personas_dir(), 'mision', public.apih_mision(c)); end $$;

CREATE OR REPLACE FUNCTION public.apih_trabajo_de(p_base jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare hm jsonb; rm jsonb;   -- hitos y riesgos por iniciativa, leídos una sola vez
 hoy date := public.apih_hoy(); calc jsonb; per public.perfiles; me text; r record; h record; x jsonb; ci jsonb; out jsonb; sen jsonb := '{}'::jsonb; items jsonb := '[]'::jsonb;
  dv numeric; ven jsonb; rk jsonb; pres numeric; gas numeric; gp int; av int; umb numeric; dsu numeric; f text; j jsonb; ini jsonb := '{}'::jsonb;
begin
  if public.apih_rol() is null then return jsonb_build_object('senales', '{}'::jsonb, 'trabajo', '[]'::jsonb); end if;
  calc := p_base;
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into hm from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(zv order by zn) za from (select row_number() over () zn, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into rm from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(jsonb_build_object('id', id, 'x', zv) order by zn) za from (select row_number() over () zn, id, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
  select * into per from public.perfiles where email = public.apih_email();
  me := coalesce(nullif(per.nombre, ''), per.email, '');
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista in ('APIH_Proyectos','APIH_Propuestas') and left(substr(datos, 4), 1) = '{' loop
    ini := ini || jsonb_build_object(r.id, r.j);
  end loop;
  -- señales por iniciativa
  for r in select key id, value j from jsonb_each(ini) loop
    out := '[]'::jsonb; ci := coalesce(calc -> 'ini' -> r.id, '{}'::jsonb);
    dv := coalesce((ci ->> 'desv')::numeric, 0);
    if dv > 0 then out := out || jsonb_build_object('bad', true, 't', 'Atrasado ' || dv || ' d.', 'd', 'Termina el ' || public.apih_fmt_d(ci ->> 'forecast') || '; el plan decía ' || public.apih_fmt_d(r.j ->> 'finPlan') || '.'); end if;
    select coalesce(jsonb_agg(q.h order by q.h ->> 'fecha'), '[]'::jsonb) into ven from (select ze h from jsonb_array_elements(coalesce(hm -> r.id, '[]'::jsonb)) ze) q
      where q.h ->> 'ini' = r.id and coalesce((q.h ->> 'completado')::boolean, false) = false and coalesce(q.h ->> 'fecha', '') <> '' and (q.h ->> 'fecha') < hoy::text;
    if jsonb_array_length(ven) > 0 then
      out := out || jsonb_build_object('bad', true, 't', jsonb_array_length(ven) || case when jsonb_array_length(ven) = 1 then ' hito vencido:' else ' hitos vencidos:' end,
        'd', (select string_agg((v ->> 'nombre') || ' (' || (hoy - (v ->> 'fecha')::date) || ' d)', ', ' order by n) from jsonb_array_elements(ven) with ordinality e(v, n) where n <= 2)
             || case when jsonb_array_length(ven) > 2 then ' y ' || (jsonb_array_length(ven) - 2) || ' más.' else '.' end);
    end if;
    select coalesce(jsonb_agg(q.x order by q.id), '[]'::jsonb) into rk from (select ze ->> 'id' id, ze -> 'x' x from jsonb_array_elements(coalesce(rm -> r.id, '[]'::jsonb)) ze) q
      where q.x ->> 'ini' = r.id and coalesce((calc -> 'riesgos' -> q.id ->> 'critico')::boolean, false) and btrim(coalesce(q.x ->> 'mit', '')) = '';
    if jsonb_array_length(rk) > 0 then
      out := out || jsonb_build_object('bad', true, 't', jsonb_array_length(rk) || case when jsonb_array_length(rk) = 1 then ' riesgo crítico sin mitigación:' else ' riesgos críticos sin mitigación:' end,
        'd', left(coalesce(nullif(rk -> 0 ->> 'desc', ''), rk -> 0 ->> 'id'), 60) || case when jsonb_array_length(rk) > 1 then ' y ' || (jsonb_array_length(rk) - 1) || ' más.' else '.' end);
    end if;
    pres := public.apih_num(r.j, 'presupuesto');
    gas := case when coalesce(r.j ->> 'gastado', '') ~ '^-?\d+(\.\d+)?$' then (r.j ->> 'gastado')::numeric end;
    if pres > 0 and gas is not null then
      gp := round(gas / pres * 100); av := round(coalesce((ci ->> 'avance')::numeric, (r.j ->> 'avance')::numeric, 0));
      out := out || jsonb_build_object('bad', gp > av + 10, 't', 'Gasto ' || gp || ' %', 'd', 'con ' || av || ' % de avance.');
    end if;
    if not exists (select 1 from jsonb_array_elements(out) e where (e ->> 'bad')::boolean) then out := jsonb_build_array(jsonb_build_object('bad', false, 't', 'Sin señales de alerta.', 'd', '')) || out; end if;
    sen := sen || jsonb_build_object(r.id, out);
  end loop;
  -- Mi trabajo (lo vencido y lo que vence en 14 días)
  for h in select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' loop
    j := ini -> (h.x ->> 'ini'); f := h.x ->> 'fecha';
    if j is null or j ->> 'tipo' = 'Propuesta' or j ->> 'estado' in ('Stand By','Finalizado','Cancelado') or j ->> 'lider' is distinct from me or coalesce(h.x ->> 'completado', '') = 'true' then continue; end if;
    if coalesce(f, '') <> '' and f::date - hoy <= 14 then items := items || jsonb_build_object('k','hito','id',h.x->>'id','t',h.x->>'nombre','s',j->>'titulo','when',f,'over',f::date < hoy,'ic','flag','ini',h.x->>'ini','areaFiltro',true); end if;
  end loop;
  for r in select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' loop
    if (ini -> (r.x ->> 'ini') ->> 'estado') = 'Stand By' then continue; end if; f := r.x ->> 'fRev';
    if r.x ->> 'dueno' = me and r.x ->> 'estado' is distinct from 'Cerrado' and coalesce(f, '') <> '' and f::date - hoy <= 14 then
      items := items || jsonb_build_object('k','risk','id',r.id,'t','Revisar riesgo: ' || (r.x->>'desc'),'s',coalesce(ini -> (r.x->>'ini') ->> 'titulo','—'),'when',f,'over',f::date < hoy,'ic','shield','ini',r.x->>'ini'); end if;
  end loop;
  for r in select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Decisiones' and left(substr(datos, 4), 1) = '{' loop
    if (ini -> (r.x ->> 'ini') ->> 'estado') = 'Stand By' then continue; end if; f := r.x ->> 'limite';
    if r.x ->> 'estado' = 'Pendiente' and r.x ->> 'solicita' = me and coalesce(f, '') <> '' and f::date - hoy <= 14 then
      items := items || jsonb_build_object('k','dec','id',r.id,'t','Decisión: ' || (r.x->>'titulo'),'s',case when r.x->>'ini' is null then '' else coalesce(ini -> (r.x->>'ini') ->> 'titulo','—') end,'when',f,'over',f::date < hoy,'ic','gavel','ini',r.x->>'ini'); end if;
  end loop;
  for r in select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Comites' and left(substr(datos, 4), 1) = '{' loop
    for x in select jsonb_build_object('a', a, 'tp', tp) from (select a, 'Acción' tp from jsonb_array_elements(case when jsonb_typeof(r.x->'acciones')='array' then r.x->'acciones' else '[]' end) a
                                                           union all select a, 'Compromiso' from jsonb_array_elements(case when jsonb_typeof(r.x->'compromisos')='array' then r.x->'compromisos' else '[]' end) a) q loop
      f := x -> 'a' ->> 'limite';
      if jsonb_typeof(x -> 'a') = 'object' and x -> 'a' ->> 'resp' = me and x -> 'a' ->> 'estado' in ('Abierta','Abierto') and coalesce(f, '') <> '' and f::date - hoy <= 14 then
        items := items || jsonb_build_object('k','acc','id',x->'a'->>'id','t',(x->>'tp') || ': ' || (x->'a'->>'texto'),'s',case when x->'a'->>'ini' is null then r.x->>'nombre' else coalesce(ini -> (x->'a'->>'ini') ->> 'titulo','—') end,'when',f,'over',f::date < hoy,'ic','check','ini',x->'a'->>'ini'); end if;
    end loop;
  end loop;
  for r in select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Compromisos' and left(substr(datos, 4), 1) = '{' loop
    if (ini -> (r.x ->> 'ini') ->> 'estado') = 'Stand By' then continue; end if; f := r.x ->> 'limite';
    if r.x ->> 'resp' = me and r.x ->> 'estado' = 'Abierto' and coalesce(f, '') <> '' and f::date - hoy <= 14 then
      items := items || jsonb_build_object('k','acu','id',r.id,'t','Compromiso: ' || (r.x->>'texto'),'s',case when r.x->>'ini' is null then coalesce(r.x->>'tema','General') else coalesce(ini -> (r.x->>'ini') ->> 'titulo','—') end,'when',f,'over',f::date < hoy,'ic','check','ini',r.x->>'ini'); end if;
  end loop;
  for r in select key id, value j from jsonb_each(ini) loop
    if r.j ->> 'lider' is distinct from me or r.j ->> 'estado' in ('Stand By','Finalizado','Cancelado','Aprobada','Rechazada','Retirada') or coalesce(r.j ->> 'fase', '') not in ('Planificación','Ejecución','Transición') then continue; end if;
    umb := public.apih_umbral(r.j, 'diasSinUpdate'); dsu := coalesce((calc -> 'ini' -> r.id ->> 'dsu')::numeric, 999);
    if dsu > umb then items := items || jsonb_build_object('k','upd','id',r.id,'t','Actualizar avance (hace ' || dsu || ' d)','s',r.j->>'titulo',
      'when', case when coalesce(r.j->>'actualizada','') <> '' then (left(r.j->>'actualizada', 10)::date + umb::int)::text else hoy::text end,'over',true,'ic','refresh','ini',r.id,'areaFiltro',true); end if;
  end loop;
  select coalesce(jsonb_agg(e order by e ->> 'when'), '[]'::jsonb) into items from jsonb_array_elements(items) e;
  return jsonb_build_object('senales', sen, 'trabajo', items);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_cielo_de(p_base jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := public.apih_hoy(); w0 date := date_trunc('week', public.apih_hoy())::date; cfg jsonb := public.apih_cfg();
  calc jsonb := p_base; ctx jsonb; r record; j jsonb; k text; ids text[] := '{}'; M jsonb := '{}'::jsonb;
  imp jsonb := '{}'::jsonb; proy jsonb := '{}'::jsonb; hist jsonb := '{}'::jsonb; st jsonb; sx jsonb := '{}'::jsonb;   -- sx: id -> [estado semana 0..26]
  wk int; w date; o jsonb; arr jsonb; per jsonb := '{}'::jsonb; lid text; lids text[];
  total int; racha int; run boolean; ok boolean; n int; nivel text; sig int; me text; mail text := public.apih_email(); meta numeric; on_ int; off_ int; pct int;
  ins jsonb := '{}'::jsonb; pas jsonb; cs int; aviso int; cump int; cierres int; sem int; ms1 int; ms3 int; nm int; ucfg jsonb; psem jsonb; ajs jsonb; tar jsonb;
begin
  if public.apih_rol() is null or coalesce(cfg ->> 'cieloOn', 'true') = 'false' then return jsonb_build_object('W', w0, 'proy', '{}'::jsonb, 'hist', '{}'::jsonb, 'personas', '{}'::jsonb, 'yo', null); end if;
  select coalesce(nullif(p.nombre, ''), p.email) into me from public.perfiles p where p.email = mail;
  -- contexto: lo que cada regla necesita, por iniciativa
  ctx := jsonb_build_object(
    'bit', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(jsonb_build_array(left(x ->> 'ts', 10), case when coalesce(x ->> 'texto', '') ~* 'sin novedades' then 'nc' else 'real' end)) a
                      from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Bitacora' and left(substr(datos, 4), 1) = '{') q where x ->> 'tipo' = 'Actualización' and coalesce(x ->> 'ini', '') <> '' group by 1) t), '{}'::jsonb),
    'hit', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(x) a from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') q group by 1) t), '{}'::jsonb),
    'cmp', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(x) a from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Compromisos' and left(substr(datos, 4), 1) = '{') q group by 1) t), '{}'::jsonb),
    'cam', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(x) a from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Cambios' and left(substr(datos, 4), 1) = '{') q group by 1) t), '{}'::jsonb),
    'rsk', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(x || jsonb_build_object('_crit', coalesce((calc -> 'riesgos' -> (x ->> 'id') ->> 'critico')::boolean, false))) a
                      from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{') q where x ->> 'estado' is distinct from 'Cerrado' group by 1) t), '{}'::jsonb));

  -- proyectos con tenedores esta semana: vivos, en fases activas y creados a la fecha
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Proyectos' and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j; M := M || jsonb_build_object(r.id, j);
    if public.apih_cielo_impecable(ctx, j, r.id) then imp := imp || jsonb_build_object(r.id, true); end if;
    continue when coalesce(j ->> 'tipo', '') = 'Propuesta' or j ->> 'estado' in ('Finalizado', 'Cancelado', 'Stand By') or not ((j ->> 'fase') = any (array['Planificación', 'Ejecución', 'Transición']) or ((j ->> 'fase') = 'Cierre' and j ->> 'estado' = 'En curso'));
    ids := ids || r.id;
    arr := '[]'::jsonb;
    for wk in 0 .. 26 loop
      w := w0 - 7 * wk;
      if coalesce(left(j ->> 'creada', 10), '0') > (w + 6)::text then arr := arr || jsonb_build_array(null); continue; end if;
      arr := arr || jsonb_build_array(public.apih_cielo_estrellas(ctx, j, r.id, w, hoy, calc -> 'ini' -> r.id));
    end loop;
    sx := sx || jsonb_build_object(r.id, arr);
    st := arr -> 0;
    if st <> 'null'::jsonb then
      proy := proy || jsonb_build_object(r.id, jsonb_build_object('st', st - 'tope', 'tope', (st ->> 'tope')::boolean, 'lleno', public.apih_cielo_lleno(st), 'act', public.apih_cielo_act(ctx, j, r.id, w0)));
    end if;
    -- serie de 8 semanas del cielo colectivo: [[encendidos, pendientes] del criterio histórico] de la más antigua a la actual
    arr := '[]'::jsonb;
    for wk in reverse 7 .. 0 loop
      o := sx -> r.id -> wk;
      arr := arr || jsonb_build_array(case when o = 'null'::jsonb then null
        else jsonb_build_array((select count(*) from unnest(array['dia', 'hit', 'cmp']) q where o ->> q = 'on'), (select count(*) from unnest(array['dia', 'hit', 'cmp']) q where o ->> q = 'off')) end);
    end loop;
    hist := hist || jsonb_build_object(r.id, arr);
  end loop;

  -- personas: racha de semanas seguidas con los tenedores del criterio histórico, total y nivel
  select array_agg(distinct M -> i ->> 'lider') into lids from unnest(ids) i where coalesce(M -> i ->> 'lider', '') <> '';
  foreach lid in array coalesce(lids, '{}') loop
    total := 0; racha := 0; run := true;
    for wk in 1 .. 26 loop
      select count(*), bool_and(public.apih_cielo_hist_ok(sx -> i -> wk)) into n, ok from unnest(ids) i where M -> i ->> 'lider' = lid and sx -> i -> wk <> 'null'::jsonb;
      ok := n > 0 and coalesce(ok, false);
      if ok then total := total + 1; end if;
      if run then if ok then racha := racha + 1; else run := false; end if; end if;
    end loop;
    if not exists (select 1 from unnest(ids) i where M -> i ->> 'lider' = lid and not public.apih_cielo_lleno(sx -> i -> 0)) then racha := racha + 1; total := total + 1; end if;
    nivel := case when total >= 12 then 'Chef ejecutivo' when total >= 4 then 'Chef de partida' when total >= 1 then 'Cocinero' else 'Pinche' end;
    sig := case when total >= 12 then 12 when total >= 4 then 12 when total >= 1 then 4 else 1 end;
    per := per || jsonb_build_object(lid, jsonb_build_object('racha', racha, 'total', total, 'nivel', nivel, 'sig', sig));
  end loop;

  -- quien llama: meta mensual, % de tenedores encendidos del portafolio e insignias
  select substr(datos, 4)::jsonb into ucfg from public.registros where lista = 'APIH_Config' and id = 'cfgU:' || mail and left(substr(datos, 4), 1) = '{';
  meta := coalesce(case when coalesce(cfg #>> '{fijos,cieloMeta}', '') in ('', '0', 'false') and jsonb_typeof(ucfg #> '{v,cfg,cieloMeta}') = 'number' then (ucfg #>> '{v,cfg,cieloMeta}')::numeric end,
                   nullif(public.apih_num(cfg, 'cieloMeta'), 0), 80);
  select coalesce(sum((select count(*) from unnest(array['dia','hit','cmp','rsk','gob']) q where v -> 'st' ->> q = 'on')), 0),
         coalesce(sum((select count(*) from unnest(array['dia','hit','cmp','rsk','gob']) q where v -> 'st' ->> q = 'off')), 0) into on_, off_ from jsonb_each(proy) t(k2, v);
  pct := case when on_ + off_ > 0 then round(on_::numeric / (on_ + off_) * 100)::int else 0 end;
  if me is not null then
    cs := 0;
    for wk in 0 .. 25 loop
      select count(*), bool_and(sx -> i -> wk ->> 'hit' is distinct from 'off') into n, ok from unnest(ids) i where M -> i ->> 'lider' = me and sx -> i -> wk <> 'null'::jsonb;
      if n = 0 then exit; end if; if ok then cs := cs + 1; else exit; end if;
    end loop;
    select count(*) into aviso from public.registros_v where lista = 'APIH_Cambios' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'solicita' = me
       and not public.apih_vacio(substr(datos, 4)::jsonb, 'fAnt') and not public.apih_vacio(substr(datos, 4)::jsonb, 'creada') and substr(datos, 4)::jsonb ->> 'creada' <= substr(datos, 4)::jsonb ->> 'fAnt';
    select count(*) into cump from public.registros_v where lista = 'APIH_Compromisos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'resp' = me and substr(datos, 4)::jsonb ->> 'estado' = 'Cumplido'
       and not public.apih_vacio(substr(datos, 4)::jsonb, 'fechaReal') and not public.apih_vacio(substr(datos, 4)::jsonb, 'limite') and substr(datos, 4)::jsonb ->> 'fechaReal' <= substr(datos, 4)::jsonb ->> 'limite';
    cierres := 0; ms1 := 0; ms3 := 0;
    for k in select key from jsonb_each(M) loop
      j := M -> k; continue when j ->> 'estado' = 'Stand By' or j ->> 'lider' is distinct from me;
      if public.apih_cielo_impecable(ctx, j, k) then cierres := cierres + 1; end if;
      nm := case when jsonb_typeof(j -> 'michelin') = 'array' then jsonb_array_length(j -> 'michelin') else 0 end;
      if nm >= 1 then ms1 := ms1 + 1; end if; if nm = 3 then ms3 := ms3 + 1; end if;
    end loop;
    select count(distinct date_trunc('week', (left(x ->> 'ts', 10))::date)) into sem
      from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Bitacora' and left(substr(datos, 4), 1) = '{') q
     where x ->> 'autor' = me and x ->> 'tipo' = 'Actualización' and coalesce(x ->> 'texto', '') ~ '^Actualización semanal';
    total := coalesce((per -> me ->> 'total')::int, 0); racha := coalesce((per -> me ->> 'racha')::int, 0);
    ins := jsonb_build_object(
      'p1', jsonb_build_object('v', least(total, 1), 'of', 1, 'ok', total >= 1), 'r4', jsonb_build_object('v', least(racha, 4), 'of', 4, 'ok', racha >= 4),
      'cs', jsonb_build_object('v', least(cs, 4), 'of', 4, 'ok', cs >= 4), 'av', jsonb_build_object('v', least(aviso, 1), 'of', 1, 'ok', aviso >= 1),
      'cu', jsonb_build_object('v', least(cump, 10), 'of', 10, 'ok', cump >= 10), 'ci', jsonb_build_object('v', least(cierres, 1), 'of', 1, 'ok', cierres >= 1),
      'bv', jsonb_build_object('v', least(sem, 8), 'of', 8, 'ok', sem >= 8), 'm1', jsonb_build_object('v', least(ms1, 1), 'of', 1, 'ok', ms1 >= 1),
      'm3', jsonb_build_object('v', least(ms3, 1), 'of', 1, 'ok', ms3 >= 1), 'eq', jsonb_build_object('v', case when pct >= meta then 1 else 0 end, 'of', 1, 'ok', pct >= meta));
  end if;
  pas := public.apih_pasos(calc, ctx, M, proy, hoy);   -- «Siguientes pasos» (migración 5i)
  -- Importancia (0–100) de cada paso y de cada pendiente personal: base por plazo y criticidad + el ajuste propio guardado (lo calcula el servidor)
  psem := case when jsonb_typeof(ucfg #> '{v,sem}') = 'object' then ucfg #> '{v,sem}' else '{}'::jsonb end;
  ajs := case when jsonb_typeof(psem -> 'aj') = 'object' then psem -> 'aj' else '{}'::jsonb end;
  select coalesce(jsonb_object_agg(e.key, (select coalesce(jsonb_agg(public.apih_paso_imp(el, hoy, ajs) order by ordn), '[]'::jsonb) from jsonb_array_elements(e.value) with ordinality t(el, ordn))), '{}'::jsonb) into pas from jsonb_each(pas) e;
  tar := public.apih_tareas_imp(psem, hoy, ajs);
  return jsonb_build_object('W', w0, 'proy', proy, 'hist', hist, 'personas', per, 'impecables', imp, 'pasos', pas, 'tareas', tar, 'yo', jsonb_build_object('nombre', me, 'meta', meta, 'pct', pct, 'insignias', ins));
end $function$;

create or replace function public.apih_calculos() returns jsonb language sql stable security definer set search_path = public as
$$ select public.apih_calculos_de(public.apih_calculos_base()) $$;

create or replace function public.apih_trabajo() returns jsonb language sql stable security definer set search_path = public as
$$ select public.apih_trabajo_de(public.apih_calculos_base()) $$;

create or replace function public.apih_cielo() returns jsonb language sql stable security definer set search_path = public as
$$ select public.apih_cielo_de(public.apih_calculos_base()) $$;

-- las partes reciben la base ya calculada: solo las llaman las funciones del servidor (si no, se les podría entregar una base inventada)
revoke all on function public.apih_calculos_de(jsonb), public.apih_trabajo_de(jsonb), public.apih_cielo_de(jsonb) from public, anon, authenticated;

create or replace function public.apih_indicadores() returns jsonb language plpgsql stable security definer set search_path = public as
$$ declare b jsonb := public.apih_calculos_base();
begin return jsonb_build_object('calculos', public.apih_calculos_de(b), 'cielo', public.apih_cielo_de(b), 'trabajo', public.apih_trabajo_de(b)); end $$;
revoke all on function public.apih_indicadores() from public, anon;
grant execute on function public.apih_indicadores() to authenticated;

-- Mismos permisos que leer registros_v (security invoker). El margen de un minuto cubre escrituras que confirman después de su marca de hora.
create or replace function public.apih_cambios(p_listas text[], p_desde timestamptz) returns jsonb language sql stable security invoker set search_path = public as
$$ with v as materialized (select lista, id, datos, actualizado, puede_editar from public.registros_v where lista = any(p_listas))
   select jsonb_build_object(
     'filas', coalesce((select jsonb_agg(to_jsonb(v) order by lista, id) from v where actualizado > p_desde - interval '1 minute'), '[]'::jsonb),
     'ids', coalesce((select jsonb_object_agg(lista, l) from (select lista, jsonb_agg(jsonb_build_array(id, puede_editar) order by id) l from v group by lista) g), '{}'::jsonb),
     'defaults', public.apih_defaults(), 'contexto', public.apih_contexto(), 'personas', public.apih_personas()) $$;
revoke all on function public.apih_cambios(text[], timestamptz) from public, anon;
grant execute on function public.apih_cambios(text[], timestamptz) to authenticated;
