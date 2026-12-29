-- =====================================================================================
-- APIH Prototipo · apih_pantalla_analisis: hasta 200 hallazgos, los más severos primero, con los conteos sobre todos. Sin exponer.
-- Referencia: api/src/commands/analisis.ts y hallazgos.ts del Corporativo. Primero se eligen los candidatos (severidad, grupo y
-- orden) desde las tablas derivadas; el texto se arma solo para los que se devuelven.
-- =====================================================================================

-- DD mmm AA tal como está escrita la fecha (sin corregir las imposibles, como la pantalla)
create or replace function apih_idx.fd(d text) returns text language sql immutable as
$$ select case when coalesce(d, '') = '' then '—' else
     lpad(coalesce(nullif(substr(d, 9, 2), '')::int, 0)::text, 2, '0') || ' ' || coalesce((array['ene','feb','mar','abr','may','jun','jul','ago','sep','oct','nov','dic'])[substr(d, 6, 2)::int], '') || ' ' || substr(d, 3, 2) end $$;

create or replace function public.apih_pantalla_analisis(p_filtros jsonb default '{}'::jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$
#variable_conflict use_column
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  y record; p public.perfiles; s_area text; s_persona text; s_grupo text; s_sev numeric := 0; suyas text[]; hoy text := public.apih_hoy()::text; dhoy date := public.apih_hoy();
  cfg jsonb := public.apih_cfg(); cap int; esc int; r_pmo boolean; r_rsg boolean; r_ruta boolean; ve_p boolean; ve_g boolean; ve_b boolean;
  u_org numeric; u_pro jsonb; t_org numeric; t_pro jsonb; a_org numeric; a_pro jsonb; am_org numeric; am_pro jsonb; ro_org numeric; ro_pro jsonb;
  res jsonb; c record; j jsonb; x jsonb; o jsonb; filas jsonb[] := '{}'; k text; dep text; t1 text; t2 text; n int; why text[]; sug text; pts int; d int; umb numeric; roj numeric; tdep text;
begin
  if public.apih_rol() is null then return '{"filas":[],"n":0,"total":0,"porSev":{},"porGrupo":{}}'::jsonb; end if;
  y := apih_idx.yo();
  select * into p from public.perfiles z where z.email = public.apih_email() and z.activo;
  ve_p := apih_idx.ve_monto(p, 'presupuesto'); ve_g := apih_idx.ve_monto(p, 'gastado'); ve_b := apih_idx.ve_monto(p, 'beneficio');
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_persona := apih_idx.texto(f, 'persona'); s_grupo := apih_idx.texto(f, 'grupo');
  if f ->> 'sev' ~ '^\s*\d{1,3}\s*$' then s_sev := (f ->> 'sev')::numeric; end if;
  if s_persona <> '' then suyas := coalesce(apih_idx.inis_de(f), apih_idx.suyas(s_persona)); end if;
  cap := greatest(1, floor(public.apih_cfg_num('capacidadMax') + 0.5))::int;
  esc := floor(public.apih_cfg_num('decEscalaDias') + 0.5)::int;
  r_pmo := coalesce(cfg #> '{reglas,pmo}' <> 'false'::jsonb, true); r_rsg := coalesce(cfg #> '{reglas,riesgos}' <> 'false'::jsonb, true); r_ruta := coalesce(cfg #> '{reglas,roadmap}' <> 'false'::jsonb, true);
  u_org := public.apih_cfg_num('umbralCritico'); u_pro := apih_idx.umbrales('umbralCritico');
  t_org := public.apih_cfg_num('tolDesv'); t_pro := apih_idx.umbrales('tolDesv');
  a_org := public.apih_cfg_num('diasSinUpdate'); a_pro := apih_idx.umbrales('diasSinUpdate');
  am_org := public.apih_cfg_num('propDiasAmb'); am_pro := apih_idx.umbrales('propDiasAmb');
  ro_org := public.apih_cfg_num('propDiasRojo'); ro_pro := apih_idx.umbrales('propDiasRojo');

  with
  -- todas las iniciativas visibles, con lo que piden las reglas
  m as materialized (
    select b.id, b.es_prop, i.estado est, i.titulo tit, b.fase, b.prioridad, b.lider, b.rag, b.fc, b.fin_plan, b.desv, b.atrasado, b.sb, b.en,
           r.avance, r.avance_reg, r.inicio, r.desde, r.est_rev, r.deps, r.sin_sponsor, r.sin_bc, r.con_score, r.pun_f, r.base_ini, r.base_fin,
           case when y.admin or coalesce(p.ve_montos, false) then r.base_pres else 0 end base_pres,
           case when ve_p then r.presupuesto else 0 end pres, case when ve_g then r.gastado else 0 end gas, case when ve_b then r.beneficio else 0 end ben,
           case when r.act is null then 999 when r.act = '9999-12-31' then 0 else dhoy - apih_idx.dia(r.act) end dsu,
           coalesce((u_pro ->> lower(btrim(b.lider)))::numeric, u_org) umb, coalesce((t_pro ->> lower(btrim(b.lider)))::numeric, t_org) tol,
           coalesce((a_pro ->> lower(btrim(b.lider)))::numeric, a_org) thr
      from apih_idx.portafolio(s_area, suyas) b join apih_idx.iniciativas i on i.id = b.id join apih_idx.resumen r on r.id = b.id),
  carga as materialized (
    select lider, count(*) n, array_agg(id order by id) ids, bool_or(en) en from m
     where not es_prop and est not in ('Finalizado', 'Cancelado', 'Stand By') and fase in ('Planificación', 'Ejecución', 'Transición') and lider <> '' group by lider),
  hv as materialized (
    select h.ini, count(*) n, min(left(h.fecha_t, 10) collate "C") primero from apih_idx.hitos h join m on m.id = h.ini join apih_idx.iniciativas i on i.id = h.ini
     where not h.completado and h.clave < '0|' || hoy and h.fecha_t ~ '^\d{4}-\d{2}-\d{2}' and left(h.fecha_t, 10) < hoy
       and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area)) group by h.ini),
  rg as materialized (
    select h.id, h.ini, h.prob, h.imp, h.prob * h.imp e, h.mit, m.id is not null enm, coalesce(m.en, false) en, m.est,
           h.prob * h.imp >= coalesce(m.umb, u_org) critico
      from apih_idx.riesgos h left join m on m.id = h.ini
     where h.estado <> 'Cerrado' and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)),
  rc as materialized (select ini, count(*) n from rg where critico and enm group by ini),
  dc as materialized (
    select h.reg id, h.ini, dhoy - apih_idx.dia(h.fecha) d, coalesce(m.en, false) or h.ini = '' en
      from apih_idx.tramites h left join m on m.id = h.ini
     where h.clase = 'dec' and h.abierto and h.fecha ~ '^\d{4}-\d{2}-\d{2}' and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
       and (h.ini = '' or m.id is not null)),
  enf as (select m.* from m where not es_prop and not sb and est = 'En curso' and fase in ('Planificación', 'Ejecución', 'Transición')),
  dp as materialized (   -- pares iniciativa → predecesora visible
    select m.id, m.en, d.pos, q.id dep, q.est dest, q.es_prop dprop, q.rag drag, q.atrasado datr, q.fc dfc, q.desv ddesv,
           m.est, m.fase, apih_idx.fecha_de(m.inicio) ip
      from m cross join lateral unnest(m.deps) with ordinality d(dep, pos) join m q on q.id = d.dep
     where not m.es_prop and coalesce(m.est, '') not in ('Finalizado', 'Cancelado', 'Stand By')),
  cargas as (select lider, count(*) n from m where not es_prop and est not in ('Finalizado', 'Cancelado', 'Stand By') and lider <> '' group by lider),
  pu as (
    select m.id, m.en, m.lider, case when not m.con_score or m.pun_f is null then 0 else apih_idx.redondear((m.pun_f[1] * 30 + m.pun_f[2] * 25
             + (case when m.pres > 0 then greatest(0, least(1, ((m.ben - m.pres) / m.pres) * 100 / 200)) * 5 else 0 end) * 15
             + (6 - m.pun_f[3]) * 15 + (case when m.lider = '' then 0 else greatest(0, least(1, 1 - coalesce(q.n, 0)::float8 / cap)) * 5 end) * 10 + (6 - m.pun_f[4]) * 5) / 5) end pt, m.fase
      from m left join cargas q on q.lider = m.lider where m.es_prop and m.est = 'Vigente' and m.fase in ('Aprobación', 'Evaluación')),
  pr as (
    select m.*, dhoy - apih_idx.dia(coalesce(m.desde, hoy)) dias,
           coalesce(nullif(coalesce((am_pro ->> lower(btrim(m.lider)))::numeric, am_org), 0), 30) amb,
           coalesce(nullif(coalesce((ro_pro ->> lower(btrim(m.lider)))::numeric, ro_org), 0), 60) roj
      from m where es_prop and coalesce(est, '') not in ('Aprobada', 'Rechazada', 'Retirada', 'Stand By')),
  h(sev, grupo, bloque, k, sub, ve, x) as (
    select case when desv > 30 then 3 else 2 end, 'PMO', 1, id, 1, en, jsonb_build_object('d', desv, 'fc', fc) from enf where desv > tol
    union all
    select case when spi < 0.7 or cpi < 0.7 then 3 else 2 end, 'PMO', 1, id, 2, en,
           jsonb_build_object('spi', spi, 'cpi', cpi, 'dfin', apih_idx.dia(fc) - apih_idx.dia(base_fin))
      from (select z.*, case when pv > 0 then ev / pv end spi, case when gas > 0 then ev / gas end cpi
              from (select enf.*, base_pres * avance / 100 ev, base_pres * greatest(0, least(1, (dhoy - apih_idx.dia(base_ini))::float8 / greatest(1, apih_idx.dia(base_fin) - apih_idx.dia(base_ini)))) *
                          case when base_ini is null or base_fin is null then null::int else 1 end pv from enf where base_pres > 0) z) w
     where spi < 0.85 or cpi < 0.85
    union all
    select case when dsu > thr * 2 then 2 else 1 end, 'PMO', 1, id, 3, en, null from enf where dsu > thr
    union all
    select 1, 'PMO', 1, id, 4, en, null from m where not es_prop and not sb and est = 'Pausado' and est_rev < hoy
    union all
    select case when dhoy - apih_idx.dia(hv.primero) > 30 or hv.n > 2 then 3 else 2 end, 'PMO', 1, m.id, 5, m.en, jsonb_build_object('n', hv.n)
      from m join hv on hv.ini = m.id where not m.es_prop and m.est = 'En curso'
    union all
    select 2, 'PMO', 2, id, 0, en, jsonb_build_object('d', d) from dc where d > 0
    union all
    select 3, 'PMO', 3, id, 0, en, jsonb_build_object('d', d) from dc where d > esc
    union all
    select case when critico then 3 else 2 end, 'Riesgos', 4, id, 1, not enm or en, jsonb_build_object('enm', enm, 'crit', critico)
      from rg where (critico or imp >= 4 or prob >= 4) and not (enm and coalesce(est, '') in ('Finalizado', 'Cancelado', 'Aprobada', 'Rechazada', 'Retirada', 'Stand By'))
    union all
    select 2, 'Riesgos', 4, id, 2, not enm or en, jsonb_build_object('enm', enm)
      from rg where e >= 10 and mit = '' and not (enm and coalesce(est, '') in ('Finalizado', 'Cancelado', 'Aprobada', 'Rechazada', 'Retirada', 'Stand By'))
    union all
    select case when (drag = 'Rojo')::int + datr::int + (coalesce(rc.n, 0) > 0)::int > 1 then 3 else 2 end, 'Riesgos', 5, id, pos::int, en, jsonb_build_object('dep', dep, 'rc', coalesce(rc.n, 0), 'fc', dfc, 'atr', datr, 'desv', ddesv, 'rag', drag)
      from dp left join rc on rc.ini = dp.dep
     where coalesce(dest, '') not in (case when dprop then 'Aprobada' else 'Finalizado' end, case when dprop then 'Rechazada' else 'Cancelado' end, 'Retirada', 'Stand By')
       and (drag = 'Rojo' or datr or rc.n > 0)
    union all
    select 2, 'Roadmap', 6, lider, 0, en, jsonb_build_object('n', n, 'ids', to_jsonb(ids[1:10])) from carga where n > cap
    union all
    select 2, 'Roadmap', 7, id, pos::int, en, jsonb_build_object('dep', dep, 'fc', dfc)
      from dp where coalesce(dest, '') not in ('Finalizado', 'Cancelado', 'Aprobada', 'Rechazada', 'Retirada', 'Stand By') and ip < dfc and est = 'En curso' and (fase = 'Planificación' or ip > hoy)
       and exists (select 1 from public.registros g where g.lista in ('APIH_Proyectos', 'APIH_Propuestas') and g.id = dp.dep and apih_idx.json_de(g.datos) ->> 'fase' <> 'Cierre')
    union all
    select 1, 'Roadmap', 7, id, 999999, en, jsonb_build_object('fc', fc) from m
     where not es_prop and coalesce(est, '') not in ('Finalizado', 'Cancelado', 'Stand By') and fase in ('Planificación', 'Ejecución', 'Transición') and fin_plan is not null and fc is not null
       and left(fc, 4)::int * 4 + (substr(fc, 6, 2)::int - 1) / 3 > left(fin_plan, 4)::int * 4 + (substr(fin_plan, 6, 2)::int - 1) / 3
    union all
    select 1, 'Roadmap', 8, id, rn, en, jsonb_build_object('pt', pt)
      from (select pu.*, (row_number() over (order by pt desc, id))::int rn from pu where fase = 'Aprobación' or pt >= 70) z where rn <= 3
    union all
    select case when dias > roj then 2 else 1 end, 'Roadmap', 9, id, 0, en, jsonb_build_object('dias', dias, 'amb', amb, 'roj', roj) from pr where est = 'Vigente' and dias > amb
    union all
    select 1, 'Roadmap', 9, id, 1, en, null from pr where est = 'En espera' and est_rev < hoy
    union all
    select 1, 'Roadmap', 9, id, 2, en, jsonb_build_object('falta', to_jsonb(falta))
      from (select pr.*, array_remove(array[case when sin_sponsor then 'sponsor' end,
                     case when fase in ('Caso de Negocio', 'Aprobación') and sin_bc then 'business case' end,
                     case when fase in ('Caso de Negocio', 'Aprobación') and not pres > 0 then 'costo estimado' end,
                     case when fase in ('Caso de Negocio', 'Aprobación') and not ben > 0 then 'beneficio estimado' end], null) falta from pr where est = 'Vigente') z
     where cardinality(falta) > 0
    union all
    select 1, 'Roadmap', 10, m.id, 0, m.en, null from m join carga on carga.lider = m.lider
     where not m.es_prop and coalesce(m.est, '') not in ('Finalizado', 'Cancelado', 'Stand By') and m.prioridad = 'Baja' and m.fase = 'Planificación' and carga.n > cap),
  -- el candidato 8 se ordena por su puesto, no por código
  todos as materialized (
    select h.*, case when bloque = 8 then lpad(sub::text, 6, '0') else k end collate "C" orden from h
     where ve and case grupo when 'PMO' then r_pmo when 'Riesgos' then r_rsg else r_ruta end),
  elegidos as (select * from todos where (s_sev = 0 or sev = s_sev) and (s_grupo = '' or grupo = s_grupo))
  select jsonb_build_object(
    'n', (select count(*) from elegidos), 'total', (select count(*) from todos),
    'porSev', (select coalesce(jsonb_object_agg(sev, q), '{}') from (select sev, count(*) q from todos group by sev) z),
    'porGrupo', (select coalesce(jsonb_object_agg(grupo, q), '{}') from (select grupo, count(*) q from todos group by grupo) z),
    'top', (select coalesce(jsonb_agg(jsonb_build_object('sev', sev, 'grupo', grupo, 'bloque', bloque, 'k', k, 'sub', sub, 'x', x) order by sev desc, bloque, orden, sub), '[]')
              from (select * from elegidos order by sev desc, bloque, orden, sub limit 200) z))
    into res;

  for c in select (e ->> 'sev')::int sev, e ->> 'grupo' grupo, (e ->> 'bloque')::int bloque, e ->> 'k' k, (e ->> 'sub')::int sub, e -> 'x' x, ord
             from jsonb_array_elements(res -> 'top') with ordinality z(e, ord) order by ord
  loop
    k := c.k; x := c.x; o := null;
    if c.bloque in (2, 3) then
      select apih_idx.json_de(g.datos) into j from public.registros g where g.lista = 'APIH_Decisiones' and g.id = k;
      d := (x ->> 'd')::int; t1 := j ->> 'ini';
      o := public.apih_hf('PMO', case when c.bloque = 2 then 'Decisión vencida' else 'Decisión escalada' end, c.sev, t1,
             case when coalesce(t1, '') <> '' then jsonb_build_array(t1) else '[]' end,
             case when c.bloque = 2 then 'Decisión vencida hace ' || d || ' d: ' else 'Decisión escalada (' || d || ' d de atraso): ' end || coalesce(j ->> 'titulo', ''),
             case when c.bloque = 2 then coalesce(j ->> 'tipo', '') || ' · solicitada por ' || coalesce(j ->> 'solicita', '') || '. Debe resolverse en comité.'
                  else 'Superó el plazo de escalamiento (' || esc || ' d). Requiere resolución del rol Administra.' end,
             jsonb_build_array(jsonb_build_object('t', 'Resolver ahora', 'a', 'resolvedec', 'id', k)));
    elsif c.bloque = 4 then
      select apih_idx.json_de(g.datos) into j from public.registros g where g.lista = 'APIH_Riesgos' and g.id = k;
      t1 := j ->> 'ini';
      select floor(h.prob * h.imp + 0.5)::int into pts from apih_idx.riesgos h where h.id = k;
      if c.sub = 2 then
        t2 := 'Sin plan de mitigación';
      else
        t2 := case when (x ->> 'crit')::boolean then 'Impacto alto + Probabilidad alta' when public.apih_num(j, 'imp') >= 4 then 'Impacto alto' else 'Probabilidad alta' end;
      end if;
      o := public.apih_hf('Riesgos', t2, c.sev, t1, case when (x ->> 'enm')::boolean then jsonb_build_array(t1) else '[]' end,
             case t2 when 'Sin plan de mitigación' then 'Sin mitigación definida: ' when 'Impacto alto' then 'Impacto alto: ' when 'Probabilidad alta' then 'Probabilidad alta: '
                     else 'Riesgo crítico (' || pts || '): ' end || coalesce(j ->> 'desc', ''),
             case t2 when 'Sin plan de mitigación' then 'Exposición ' || pts || '. Define plan y dueño.'
                     when 'Impacto alto' then 'Impacto ' || (j ->> 'imp') || '/5 con probabilidad ' || (j ->> 'prob') || '/5 (exposición ' || pts || ').'
                     when 'Probabilidad alta' then 'Probabilidad ' || (j ->> 'prob') || '/5 con impacto ' || (j ->> 'imp') || '/5 (exposición ' || pts || ').'
                     else 'Impacto ' || (j ->> 'imp') || '/5 · Probabilidad ' || (j ->> 'prob') || '/5 · ' || coalesce(j ->> 'estado', '') || '. Dueño: '
                          || case when coalesce(j ->> 'dueno', '') = '' then 'sin dueño' else j ->> 'dueno' end || '.' end,
             jsonb_build_array(jsonb_build_object('t', case when t2 = 'Sin plan de mitigación' then 'Definir mitigación' else 'Ver riesgo' end, 'a', 'fxrisk', 'id', k)), k);
    elsif c.bloque = 6 then
      n := (x ->> 'n')::int;
      select string_agg(i.titulo_, ' · ' order by i.ord), count(*) into t1, pts from (
        select apih_idx.json_de(g.datos) ->> 'titulo' titulo_, z.ord from jsonb_array_elements_text(x -> 'ids') with ordinality z(id, ord)
          join public.registros g on g.lista in ('APIH_Proyectos', 'APIH_Propuestas') and g.id = z.id) i where i.titulo_ is not null;
      o := public.apih_hf('Roadmap', 'Sobrecarga de líder', 2, null, x -> 'ids', k || ' lidera ' || n || ' proyectos activos (capacidad ' || cap || ')',
             coalesce(t1, '') || case when n > 10 then ' · y ' || (n - 10) || ' más' else '' end, '[{"t":"Priorizar cierres","a":"go","v":"portfolio"}]');
    else
      select apih_idx.json_de(g.datos) into j from public.registros g where g.lista in ('APIH_Proyectos', 'APIH_Propuestas') and g.id = k order by g.lista limit 1;
      if j is null then continue; end if;
      t1 := j ->> 'titulo';
      if c.bloque = 1 and c.sub = 1 then
        declare q record; nhv int; ncrit int; esp float8; p_ int := 0; di date := apih_idx.dia(apih_idx.fecha_de(j ->> 'inicioPlan')); df date;
        begin
          select b.avance, b.avance_reg, case when b.act is null then 999 when b.act = '9999-12-31' then 0 else dhoy - apih_idx.dia(b.act) end dsu into q from apih_idx.resumen b where b.id = k;
          select count(*) into nhv from apih_idx.hitos h join apih_idx.iniciativas i on i.id = h.ini where h.ini = k and not h.completado and h.fecha_t ~ '^\d{4}-\d{2}-\d{2}' and left(h.fecha_t, 10) < hoy
             and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area));
          umb := coalesce((u_pro ->> lower(btrim(coalesce(j ->> 'lider', ''))))::numeric, u_org);
          select count(*) into ncrit from apih_idx.riesgos h where h.ini = k and h.estado <> 'Cerrado' and h.prob * h.imp >= umb and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas);
          d := (x ->> 'd')::int; t2 := x ->> 'fc';
          df := apih_idx.dia(apih_idx.fecha_de(j ->> 'finPlan'));
          esp := case when di is null or df is null then 0 else greatest(0, least(100, (dhoy - di)::float8 / greatest(1, df - di) * 100)) end;
          if d > 30 then p_ := p_ + 2; elsif d > coalesce((t_pro ->> lower(btrim(coalesce(j ->> 'lider', ''))))::numeric, t_org) then p_ := p_ + 1; end if;
          if nhv >= 2 then p_ := p_ + 2; elsif nhv = 1 then p_ := p_ + 1; end if;
          if ncrit > 0 then p_ := p_ + 2; end if;
          if esp - q.avance_reg > 25 then p_ := p_ + 1; end if;
          if q.dsu > coalesce((a_pro ->> lower(btrim(coalesce(j ->> 'lider', ''))))::numeric, a_org) * 2 then p_ := p_ + 1; end if;
          sug := case when p_ >= 4 then 'Rojo' when p_ >= 2 then 'Ámbar' else 'Verde' end;
          o := public.apih_hf('PMO', 'Proyecto atrasado', c.sev, k, jsonb_build_array(k), t1 || ' está atrasado (+' || d || ' d)',
                 'Fin plan ' || apih_idx.fd(apih_idx.fecha_de(j ->> 'finPlan')) || ', proyectado ' || apih_idx.fd(t2) || '. Avance ' || floor(q.avance + 0.5) || '% vs ' || floor(esp + 0.5) || '% esperado.',
                 case when j ->> 'rag' is distinct from sug then jsonb_build_array(jsonb_build_object('t', 'Marcar RAG ' || sug, 'a', 'fxrag', 'id', k, 'rag', sug))
                      else jsonb_build_array(jsonb_build_object('t', 'Crear acción de recuperación', 'a', 'fxacc', 'id', k)) end);
        end;
      elsif c.bloque = 1 and c.sub = 2 then
        d := (x ->> 'dfin')::int;
        o := public.apih_hf('PMO', 'Desempeño vs línea base', c.sev, k, jsonb_build_array(k), t1 || ': desempeño bajo la línea base',
               'SPI ' || coalesce(to_char((x ->> 'spi')::numeric, 'FM999999999990.00'), '—') || ' · CPI ' || coalesce(to_char((x ->> 'cpi')::numeric, 'FM999999999990.00'), '—') || ' · '
                 || case when d > 0 then '+' || d || ' d' else 'sin atraso' end || ' vs fin base.',
               jsonb_build_array(jsonb_build_object('t', 'Abrir proyecto', 'a', 'fxsel', 'id', k)));
      elsif c.bloque = 1 and c.sub = 3 then
        select case when b.act is null then 999 when b.act = '9999-12-31' then 0 else dhoy - apih_idx.dia(b.act) end into d from apih_idx.resumen b where b.id = k;
        umb := coalesce((a_pro ->> lower(btrim(coalesce(j ->> 'lider', ''))))::numeric, a_org);
        o := public.apih_hf('PMO', 'Sin actualización', c.sev, k, jsonb_build_array(k), t1 || ' sin actualización hace ' || d || ' d',
               'Última actualización: ' || apih_idx.fd(apih_idx.fecha_de(j ->> 'actualizada')) || '. Responsable: ' || coalesce(j ->> 'lider', '') || '. Umbral: ' || round(umb) || ' d.',
               jsonb_build_array(jsonb_build_object('t', 'Solicitar actualización', 'a', 'fxnudge', 'id', k)));
      elsif (c.bloque = 1 and c.sub = 4) or (c.bloque = 9 and c.sub = 1) then
        o := public.apih_hf(c.grupo, case when c.bloque = 1 then 'Proyecto atrasado' else 'Propuesta estancada' end, 1, k, jsonb_build_array(k),
               t1 || ': revisión de “' || case when c.bloque = 1 then 'Pausado' else 'En espera' end || '” vencida (' || apih_idx.fd(apih_idx.fecha_de(j ->> 'estadoRev')) || ')',
               'Motivo: ' || case when coalesce(j ->> 'estadoMotivo', '') = '' then '—' else j ->> 'estadoMotivo' end
                 || case when c.bloque = 1 then '. Decidir si se reanuda o se cancela.' else '. Decidir si se retoma, se rechaza o se retira.' end,
               jsonb_build_array(jsonb_build_object('t', case when c.bloque = 1 then 'Abrir proyecto' else 'Abrir propuesta' end, 'a', 'fxsel', 'id', k)));
      elsif c.bloque = 1 then
        n := (x ->> 'n')::int;
        select jsonb_agg(z.hj order by z.fe, z.id), min(z.fe collate "C") into o, t2 from (
          select apih_idx.json_de(g.datos) hj, left(h.fecha_t, 10) collate "C" fe, h.id from apih_idx.hitos h join apih_idx.iniciativas i on i.id = h.ini
            join public.registros g on g.lista = 'APIH_Hitos' and g.id = h.id
           where h.ini = k and not h.completado and h.fecha_t ~ '^\d{4}-\d{2}-\d{2}' and left(h.fecha_t, 10) < hoy and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area))
           order by 2, 3 limit 3) z;
        select string_agg('“' || (e ->> 'nombre') || '” (' || apih_idx.fd(apih_idx.fecha_de(e ->> 'fecha')) || ', hace ' || (dhoy - apih_idx.dia(apih_idx.fecha_de(e ->> 'fecha'))) || ' d)', '; ' order by q) into dep
          from jsonb_array_elements(o) with ordinality z(e, q);
        o := public.apih_hf('PMO', 'Hito vencido', c.sev, k, jsonb_build_array(k), n || ' hito(s) vencido(s) en ' || t1, dep || case when n > 3 then '…' else '' end,
               jsonb_build_array(jsonb_build_object('t', 'Replanificar primer hito', 'a', 'fxhito', 'id', o -> 0 ->> 'id'), jsonb_build_object('t', 'Marcar completado', 'a', 'fxdone', 'id', o -> 0 ->> 'id')));
      elsif c.bloque in (5, 7) and c.sub <> 999999 then
        dep := x ->> 'dep';
        t2 := x ->> 'fc';
        select apih_idx.json_de(g.datos) ->> 'titulo' into tdep from public.registros g where g.lista in ('APIH_Proyectos', 'APIH_Propuestas') and g.id = dep order by g.lista limit 1;
        if c.bloque = 5 then
          why := array_remove(array[case when x ->> 'rag' = 'Rojo' then 'RAG Rojo' end, case when (x ->> 'atr')::boolean then 'atrasada +' || (x ->> 'desv') || ' d' end,
                                    case when (x ->> 'rc')::int > 0 then (x ->> 'rc') || ' riesgo(s) crítico(s)' end], null);
          o := public.apih_hf('Riesgos', 'Dependencias críticas', c.sev, k, jsonb_build_array(k), t1 || ' depende de ' || tdep || ' (' || array_to_string(why, ', ') || ')',
                 'Fin proyectado de la predecesora: ' || apih_idx.fd(t2) || '. Un retraso se propaga a ' || t1 || '.',
                 jsonb_build_array(jsonb_build_object('t', 'Registrar riesgo de dependencia', 'a', 'fxdeprisk', 'id', k, 'dep', dep)));
        else
          o := public.apih_hf('Roadmap', 'Secuencia de dependencias', 2, k, jsonb_build_array(k),
                 t1 || ' inicia (' || apih_idx.fd(apih_idx.fecha_de(j ->> 'inicioPlan')) || ') antes de que termine ' || tdep || ' (' || apih_idx.fd(t2) || ')',
                 'Conflicto de secuencia en el roadmap. Ajusta fechas o rompe la dependencia.', jsonb_build_array(jsonb_build_object('t', 'Editar fechas', 'a', 'edit', 't2', 'ini', 'id', k)));
        end if;
      elsif c.bloque = 7 then
        t2 := x ->> 'fc';
        dep := apih_idx.fecha_de(j ->> 'finPlan');
        d := (substr(dep, 6, 2)::int - 1) / 3 + 1; pts := (substr(t2, 6, 2)::int - 1) / 3 + 1;
        o := public.apih_hf('Roadmap', 'Desfase de trimestre', 1, k, jsonb_build_array(k), t1 || ' se desplaza de Q' || d || ' ' || left(dep, 4)::int || ' a Q' || pts || ' ' || left(t2, 4)::int,
               'Fin plan ' || apih_idx.fd(dep) || ' → proyectado ' || apih_idx.fd(t2) || '. Comunica el cambio al comité.',
               jsonb_build_array(jsonb_build_object('t', 'Crear decisión', 'a', 'mkdec', 'id', k, 'tp', 'Mantener', 'ti', 'Reprogramar ' || t1 || ' a Q' || pts || ' ' || left(t2, 4)::int,
                                                    'rec', 'Pronóstico ' || apih_idx.fd(t2) || ' vs línea base ' || apih_idx.fd(dep) || '.')));
      elsif c.bloque = 8 then
        pts := (x ->> 'pt')::int;
        select count(*) into n from apih_idx.resumen r join apih_idx.iniciativas i on i.id = r.id
         where apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas) and not r.es_prop and i.estado not in ('Finalizado', 'Cancelado', 'Stand By')
           and r.fase in ('Planificación', 'Ejecución', 'Transición') and r.lider <> '' and r.lider = j ->> 'lider';
        o := public.apih_hf('Roadmap', 'Candidatos a iniciar', 1, k, jsonb_build_array(k), 'Propuesta candidata a iniciar: ' || t1 || ' (puntaje ' || pts || ')',
               (j ->> 'lider') || case when n < cap then ' tiene capacidad disponible (' || n || '/' || cap || ').' else ' está al límite de capacidad: considera reasignar.' end,
               jsonb_build_array(jsonb_build_object('t', 'Proponer “Iniciar”', 'a', 'mkdec', 'id', k, 'tp', 'Iniciar', 'ti', 'Iniciar ' || t1,
                                                    'rec', 'Puntaje de priorización ' || pts || '; ' || case when n < cap then 'hay capacidad' else 'revisar capacidad' end || '.')));
      elsif c.bloque = 9 and c.sub = 0 then
        o := public.apih_hf('Roadmap', 'Propuesta estancada', c.sev, k, jsonb_build_array(k), t1 || ' lleva ' || (x ->> 'dias') || ' d en la fase ' || (j ->> 'fase'),
               'Umbral ' || round((x ->> 'amb')::numeric) || ' d (rojo ' || round((x ->> 'roj')::numeric) || ' d). Responsable: ' || coalesce(j ->> 'lider', '') || '. Avanzar, poner en espera o retirar.',
               jsonb_build_array(jsonb_build_object('t', 'Abrir propuesta', 'a', 'fxsel', 'id', k)));
      elsif c.bloque = 9 then
        o := public.apih_hf('Roadmap', 'Propuesta incompleta', 1, k, jsonb_build_array(k), t1 || ': falta ' || (select string_agg(e, ', ' order by q) from jsonb_array_elements_text(x -> 'falta') with ordinality z(e, q)),
               'Completa los datos para poder avanzar a la siguiente fase.', jsonb_build_array(jsonb_build_object('t', 'Abrir propuesta', 'a', 'fxsel', 'id', k)));
      else
        o := public.apih_hf('Roadmap', 'Sobrecarga de líder', 1, k, jsonb_build_array(k), 'Considera pausar ' || t1 || ' (prioridad baja, líder sobrecargado)', 'Libera capacidad para proyectos de mayor prioridad.',
               jsonb_build_array(jsonb_build_object('t', 'Proponer “Pausar”', 'a', 'mkdec', 'id', k, 'tp', 'Pausar', 'ti', 'Pausar ' || t1, 'rec', 'Prioridad baja y líder sobre su capacidad.')));
      end if;
    end if;
    filas := filas || (o || jsonb_build_object('uid', 'F' || (c.ord - 1)));
  end loop;
  return (res - 'top') || jsonb_build_object('filas', to_jsonb(filas));
end $$;
revoke all on function public.apih_pantalla_analisis(jsonb) from public, anon, authenticated;
