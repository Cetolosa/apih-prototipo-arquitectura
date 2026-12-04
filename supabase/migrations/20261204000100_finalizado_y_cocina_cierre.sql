-- =====================================================================================
-- APIH · Estado final «Finalizado» (reemplaza a «Completado» en proyectos) y Mi cocina con proyectos en Cierre
--   · Un proyecto se finaliza desde la etapa de Cierre (mismas compuertas). Los ya «Completado» pasan a «Finalizado».
--   · Un archivo o respaldo antiguo que traiga «Completado» se guarda como «Finalizado».
--   · Los proyectos en Cierre y «En curso» siguen teniendo tenedores y siguientes pasos en Mi cocina.
--   Las funciones se redefinen completas a partir de su última versión.
-- =====================================================================================

CREATE OR REPLACE FUNCTION public.apih_actualizacion_semanal(p_id text, p_datos jsonb DEFAULT '{}'::jsonb, p_sin_novedades boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare hoy date := public.apih_hoy(); ir public.registros; i0 jsonb; i jsonb; d jsonb := coalesce(p_datos, '{}'::jsonb); diffs text[] := '{}'; av_n numeric; av_o numeric; rag_n text; fin_n text; txt text;
  patch jsonb; est jsonb; v jsonb; snap jsonb; w jsonb; ef numeric; k text; tx text; fase_av numeric; sf jsonb; nh int; dn int;
begin
  ir := public.apih_puede_ini(p_id);
  if ir.lista is distinct from 'APIH_Proyectos' then raise exception 'APIH: la actualización semanal es de proyectos' using errcode = '22023'; end if;
  i0 := substr(ir.datos, 4)::jsonb; i := i0;
  if i0 ->> 'estado' in ('Finalizado', 'Cancelado') then raise exception 'APIH: el proyecto está cerrado' using errcode = '22023'; end if;
  if p_sin_novedades then
    txt := 'Actualización semanal: sin novedades, el proyecto sigue vigente';
  else
    av_o := coalesce(case when jsonb_typeof(i0 -> 'avance') = 'number' then (i0 ->> 'avance')::numeric end, 0);
    if coalesce(d ->> 'avance', '') !~ '^\d+(\.\d+)?$' or (d ->> 'avance')::numeric > 100 then perform public.apih_err('el avance va de 0 a 100', 'avance'); end if;
    av_n := (d ->> 'avance')::numeric;
    rag_n := coalesce(public.apih_txt(d, 'rag'), i0 ->> 'rag');
    if rag_n not in ('Verde', 'Ámbar', 'Rojo') then perform public.apih_err('la salud debe ser Verde, Ámbar o Rojo', 'rag'); end if;
    fin_n := coalesce(public.apih_txt(d, 'finEst'), i0 ->> 'finEst');
    if fin_n is not null and fin_n !~ '^\d{4}-\d{2}-\d{2}$' then perform public.apih_err('fecha de fin estimado inválida', 'finEst'); end if;
    if av_n <> av_o then diffs := array_append(diffs, 'Avance ' || round(av_o) || '% → ' || round(av_n) || '%'); end if;
    if rag_n is distinct from (i0 ->> 'rag') then diffs := array_append(diffs, 'RAG ' || coalesce(i0 ->> 'rag', '—') || ' → ' || rag_n); end if;
    if coalesce(fin_n, '') <> coalesce(i0 ->> 'finEst', '') then diffs := array_append(diffs, 'Fin estimado ' || public.apih_fmt_d(i0 ->> 'finEst') || ' → ' || public.apih_fmt_d(fin_n)); end if;
    patch := jsonb_build_object('rag', rag_n, 'finEst', fin_n, 'logros', coalesce(public.apih_txt(d, 'logros'), i0 ->> 'logros', ''), 'proximos', coalesce(d ->> 'proximos', ''), 'issue', coalesce(d ->> 'issue', ''));
    -- marcas de «estimado»: sobreviven solo las de campos que esta actualización no cambió
    est := coalesce((select jsonb_agg(x) from jsonb_array_elements(case when jsonb_typeof(i0 -> 'est') = 'array' then i0 -> 'est' else '[]'::jsonb end) x
                      where x #>> '{}' <> 'all' and patch ? (x #>> '{}') and (i0 -> (x #>> '{}')) = (patch -> (x #>> '{}'))), '[]'::jsonb);
    i := i || patch || jsonb_build_object('avanceManual', round(av_n)::int, 'est', est);
    txt := 'Actualización semanal' || case when cardinality(diffs) > 0 then ': ' || array_to_string(diffs, '; ') else ': sin cambios de indicadores' end
           || case when public.apih_txt(d, 'logros') is not null then '. Logros: ' || (d ->> 'logros') else '' end
           || case when public.apih_txt(d, 'proximos') is not null then '. Próximos: ' || (d ->> 'proximos') else '' end
           || case when public.apih_txt(d, 'issue') is not null then '. Issue: ' || (d ->> 'issue') else '' end;
  end if;
  i := i || jsonb_build_object('actualizada', hoy::text);
  perform public.apih_escribir_cmd('APIH_Proyectos', p_id, i);
  -- foto semanal de la fase actual y de cada subfase (la usa el informe para comparar con la semana anterior)
  select substr(datos, 4)::jsonb into i from public.registros where lista = 'APIH_Proyectos' and id = p_id;
  w := (select x from jsonb_array_elements(public.apih_ventanas(i, p_id, false)) x where x ->> 'fase' = i ->> 'fase' limit 1);
  ef := coalesce(case when jsonb_typeof(i -> 'avance') = 'number' then (i ->> 'avance')::numeric end, 0);
  fase_av := case when coalesce((w ->> 'unidades')::boolean, false) then (w ->> 'avance')::numeric else round(ef) end;
  snap := jsonb_build_object('F:' || (i ->> 'fase'), fase_av);
  for sf in select x from jsonb_array_elements(case when jsonb_typeof(i -> 'subfases') = 'array' then i -> 'subfases' else '[]'::jsonb end) x loop
    select count(*)::int, (count(*) filter (where substr(r.datos, 4)::jsonb ->> 'completado' = 'true'))::int into nh, dn
      from public.registros r where r.lista = 'APIH_Hitos' and substr(r.datos, 4)::jsonb ->> 'ini' = p_id and substr(r.datos, 4)::jsonb ->> 'subfase' = sf ->> 'id';
    snap := snap || jsonb_build_object('s:' || (sf ->> 'id'), case when nh > 0 then round(dn::numeric / nh * 100) else 0 end);
  end loop;
  i := i || jsonb_build_object('snapFase', (select coalesce(jsonb_agg(x order by x ->> 0), '[]'::jsonb) from (
          select x from (select x from jsonb_array_elements(case when jsonb_typeof(i -> 'snapFase') = 'array' then i -> 'snapFase' else '[]'::jsonb end) x where x ->> 0 <> hoy::text
                          union all select jsonb_build_array(hoy::text, snap)) y order by x ->> 0 desc limit 26) z));
  perform public.apih_escribir_cmd('APIH_Proyectos', p_id, i);
  perform public.apih_bitacora_cmd(p_id, 'Actualización', txt);
  return jsonb_build_object('id', p_id, 'avisos', '[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_avance_fila(j jsonb, p_id text, p_hoy date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c int := public.apih_avance_calc(j, p_id); m int; ef int; h jsonb; av numeric := coalesce(case when jsonb_typeof(j -> 'avance') = 'number' then (j ->> 'avance')::numeric end, 0); n int;
begin
  if j ->> 'tipo' = 'Propuesta' then return j; end if;
  m := case when jsonb_typeof(j -> 'avanceManual') = 'number' then greatest(0, least(100, round((j ->> 'avanceManual')::numeric)))::int end;
  if not (j ? 'avanceCalc') and m is null and round(av) > 0 and round(av) <> c then m := round(av)::int; j := j || jsonb_build_object('avanceManual', m); end if;
  if j ->> 'estado' = 'Finalizado' then return j || jsonb_build_object('avance', 100, 'avanceCalc', c); end if;
  ef := coalesce(m, c);
  h := case when jsonb_typeof(j -> 'hist') = 'array' then j -> 'hist' else '[]'::jsonb end; n := jsonb_array_length(h);
  if round(av) <> ef or n = 0 then
    if n > 0 and (h -> (n - 1) ->> 0) = p_hoy::text then h := jsonb_set(h, array[(n - 1)::text], jsonb_build_array(p_hoy::text, ef));
    else h := h || jsonb_build_array(jsonb_build_array(p_hoy::text, ef)); end if;
    j := j || jsonb_build_object('hist', h);
  end if;
  return j || jsonb_build_object('avance', ef, 'avanceCalc', c);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_avisos(calc jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := public.apih_hoy(); em text := public.apih_email(); pf public.perfiles; u text; adm boolean; cfg jsonb := public.apih_cfg();
  cat jsonb := public.apih_notif_catalogo(); tipos jsonb := cat -> 'tipos'; P jsonb := '{}'::jsonb; e jsonb; avs jsonb := '[]'::jsonb;
  I jsonb := '{}'::jsonb; r record; j jsonb; ij jsonb; ijj jsonb; d int; ph int; pc int; ts text; t text; c jsonb; amb int; dsu int; k text; arr text[]; ok boolean;
  fa text[] := array['Planificación', 'Ejecución', 'Transición']; ventana int := 14; canalon jsonb := coalesce(cfg #> '{notif,canalOn}', '{}'::jsonb);
  m text[]; body text; ent text; kind text; filas text[][]; parte text; a int; b int; valid boolean; f1 text; f2 text; f3 text; tit text;
begin
  select * into pf from public.perfiles where email = em and activo;
  if not found then return jsonb_build_object('catalogo', cat, 'prefs', '{}'::jsonb, 'avisos', '[]'::jsonb); end if;
  u := public.apih_norm(coalesce(nullif(pf.nombre, ''), pf.email)); adm := pf.app_rol = 'Administra';
  for e in select v from jsonb_array_elements(tipos) v loop P := P || jsonb_build_object(e ->> 'id', public.apih_notif_pref(em, e ->> 'id')); end loop;
  ph := (P -> 'hito_prox' ->> 'dias')::int; pc := (P -> 'comp_prox' ->> 'dias')::int;
  -- iniciativas visibles para quien llama (RLS) con su estado de vida
  for r in select lista, id, substr(datos, 4)::jsonb j from public.registros_v where lista in ('APIH_Proyectos', 'APIH_Propuestas') and left(substr(datos, 4), 1) = '{' loop
    I := I || jsonb_build_object(r.id, jsonb_build_object('l', r.lista, 'j', r.j,
      'viva', coalesce(r.j ->> 'estado', '') <> 'Stand By' and not (coalesce(r.j ->> 'estado', '') = any (case when r.lista = 'APIH_Propuestas' then array['Aprobada', 'Rechazada', 'Retirada'] else array['Finalizado', 'Cancelado'] end))));
  end loop;
  -- hitos pendientes de proyectos en curso
  for r in select substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' and coalesce(substr(datos, 4)::jsonb ->> 'completado', 'false') <> 'true' loop
    ij := I -> (r.j ->> 'ini'); if ij is null or not (ij ->> 'viva')::boolean or coalesce(ij -> 'j' ->> 'estado', '') <> 'En curso' then continue; end if;
    d := public.apih_fecha(r.j, 'fecha') - hoy; tit := ij -> 'j' ->> 'titulo';
    if d < 0 then
      if public.apih_aviso_aplica(P -> 'hito_venc', ij -> 'j', r.j ->> 'resp', u, adm) then
        avs := avs || public.apih_aviso_mk(tipos, 'hito_venc', r.j ->> 'id', r.j ->> 'ini', '«' || (r.j ->> 'nombre') || '» venció hace ' || (-d) || ' d (' || public.apih_fmt_d(r.j ->> 'fecha') || ') · ' || tit, r.j ->> 'fecha', case when -d > 30 then 3 else 2 end); end if;
    elsif d <= ph and public.apih_aviso_aplica(P -> 'hito_prox', ij -> 'j', r.j ->> 'resp', u, adm) then
      avs := avs || public.apih_aviso_mk(tipos, 'hito_prox', r.j ->> 'id', r.j ->> 'ini', '«' || (r.j ->> 'nombre') || '» vence ' || case when d = 0 then 'hoy' else 'en ' || d || ' d' end || ' (' || public.apih_fmt_d(r.j ->> 'fecha') || ') · ' || tit, r.j ->> 'fecha'); end if;
  end loop;
  -- compromisos abiertos (los de iniciativas en Stand By no cuentan)
  for r in select substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Compromisos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'estado' = 'Abierto' and coalesce(substr(datos, 4)::jsonb ->> 'limite', '') <> '' loop
    ij := null;
    if coalesce(r.j ->> 'ini', '') <> '' then ij := I -> (r.j ->> 'ini'); if ij is null then continue; end if; if ij -> 'j' ->> 'estado' = 'Stand By' then continue; end if; end if;
    d := public.apih_fecha(r.j, 'limite') - hoy; ijj := ij -> 'j';
    if d < 0 then
      if public.apih_aviso_aplica(P -> 'comp_venc', ijj, r.j ->> 'resp', u, adm) then
        avs := avs || public.apih_aviso_mk(tipos, 'comp_venc', r.j ->> 'id', r.j ->> 'ini', '«' || public.apih_cut(r.j ->> 'texto', 70) || '» venció hace ' || (-d) || ' d · ' || coalesce(nullif(r.j ->> 'resp', ''), 'sin responsable'), r.j ->> 'limite'); end if;
    elsif d <= pc and public.apih_aviso_aplica(P -> 'comp_prox', ijj, r.j ->> 'resp', u, adm) then
      avs := avs || public.apih_aviso_mk(tipos, 'comp_prox', r.j ->> 'id', r.j ->> 'ini', '«' || public.apih_cut(r.j ->> 'texto', 70) || '» vence ' || case when d = 0 then 'hoy' else 'en ' || d || ' d' end || ' · ' || coalesce(nullif(r.j ->> 'resp', ''), 'sin responsable'), r.j ->> 'limite'); end if;
  end loop;
  -- riesgos críticos abiertos
  for r in select substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'estado' is distinct from 'Cerrado' loop
    if coalesce((calc -> 'riesgos' -> (r.j ->> 'id') ->> 'critico')::boolean, false) is not true then continue; end if;
    ij := I -> (r.j ->> 'ini'); if ij is null or not (ij ->> 'viva')::boolean then continue; end if;
    if public.apih_aviso_aplica(P -> 'riesgo_crit', ij -> 'j', r.j ->> 'dueno', u, adm) then
      avs := avs || public.apih_aviso_mk(tipos, 'riesgo_crit', r.j ->> 'id', r.j ->> 'ini', 'Exposición ' || trim_scale((calc -> 'riesgos' -> (r.j ->> 'id') ->> 'expo')::numeric)::text || ': ' || public.apih_cut(r.j ->> 'desc', 80) || ' · ' || (ij -> 'j' ->> 'titulo'), coalesce(nullif(r.j ->> 'fIdent', ''), hoy::text)); end if;
  end loop;
  -- decisiones pendientes vencidas
  for r in select substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Decisiones' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'estado' = 'Pendiente' and coalesce(substr(datos, 4)::jsonb ->> 'limite', '') <> '' loop
    if public.apih_fecha(r.j, 'limite') >= hoy then continue; end if;
    ij := null; if coalesce(r.j ->> 'ini', '') <> '' then ij := I -> (r.j ->> 'ini'); if ij is null then continue; end if; end if;
    if public.apih_aviso_aplica(P -> 'dec_venc', ij -> 'j', r.j ->> 'solicita', u, adm) then
      avs := avs || public.apih_aviso_mk(tipos, 'dec_venc', r.j ->> 'id', r.j ->> 'ini', '«' || public.apih_cut(r.j ->> 'titulo', 70) || '» venció hace ' || (hoy - public.apih_fecha(r.j, 'limite')) || ' d', r.j ->> 'limite'); end if;
  end loop;
  -- salud de los proyectos activos y propuestas estancadas
  for r in select key as id, value as v from jsonb_each(I) loop
    ij := r.v; j := ij -> 'j'; if not (ij ->> 'viva')::boolean then continue; end if;
    if ij ->> 'l' = 'APIH_Proyectos' and coalesce(j ->> 'tipo', '') <> 'Propuesta' then
      if (j ->> 'fase') = any (fa) and j ->> 'estado' = 'En curso' then
        c := calc -> 'ini' -> r.id;
        if coalesce((c ->> 'atrasado')::boolean, false) and public.apih_aviso_aplica(P -> 'atraso', j, null, u, adm) then
          avs := avs || public.apih_aviso_mk(tipos, 'atraso', r.id, r.id, (j ->> 'titulo') || ': +' || (c ->> 'desv') || ' d sobre el plan', hoy::text); end if;
        dsu := coalesce((c ->> 'dsu')::int, 999);
        if dsu > public.apih_umbral(j, 'diasSinUpdate') and public.apih_aviso_aplica(P -> 'sin_update', j, null, u, adm) then
          avs := avs || public.apih_aviso_mk(tipos, 'sin_update', r.id, r.id, (j ->> 'titulo') || ': ' || case when dsu >= 999 then 'sin registro de actualización' else dsu || ' d sin actualizar' end, hoy::text); end if;
      end if;
    elsif ij ->> 'l' = 'APIH_Propuestas' and j ->> 'estado' = 'Vigente' then
      d := hoy - coalesce(public.apih_fecha(j, 'faseDesde'), public.apih_fecha(j, 'actualizada'), public.apih_fecha(j, 'creada'), hoy);
      amb := coalesce(nullif(public.apih_umbral(j, 'propDiasAmb'), 0), 30)::int;
      if d > amb and public.apih_aviso_aplica(P -> 'prop_estancada', j, null, u, adm) then
        avs := avs || public.apih_aviso_mk(tipos, 'prop_estancada', r.id, r.id, (j ->> 'titulo') || ': ' || d || ' d en la fase ' || (j ->> 'fase'), hoy::text); end if;
    end if;
  end loop;
  -- solicitudes de cambio: pendientes (regla) y resueltas en la ventana (evento)
  for r in select substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Cambios' and left(substr(datos, 4), 1) = '{' loop
    ij := I -> (r.j ->> 'ini'); if ij is null then continue; end if;
    if r.j ->> 'estado' = 'Solicitado' then
      if public.apih_aviso_aplica(P -> 'cambio_pend', ij -> 'j', r.j ->> 'aprobador', u, adm) then
        avs := avs || public.apih_aviso_mk(tipos, 'cambio_pend', r.j ->> 'id', r.j ->> 'ini', (r.j ->> 'tipo') || ': ' || public.apih_cut(coalesce(nullif(r.j ->> 'desc', ''), r.j ->> 'id'), 70) || ' · pide ' || coalesce(nullif(r.j ->> 'solicita', ''), '—'), coalesce(nullif(r.j ->> 'creada', ''), hoy::text)); end if;
    elsif coalesce(r.j ->> 'fDec', '') <> '' and hoy - public.apih_fecha(r.j, 'fDec') <= ventana then
      if public.apih_aviso_aplica(P -> 'cambio_res', ij -> 'j', r.j ->> 'solicita', u, adm) then
        avs := avs || public.apih_aviso_mk(tipos, 'cambio_res', r.j ->> 'id', r.j ->> 'ini', 'Tu solicitud de ' || lower(coalesce(r.j ->> 'tipo', '')) || ' fue ' || lower(coalesce(r.j ->> 'estado', '')) || ' · ' || public.apih_cut(coalesce(nullif(r.j ->> 'desc', ''), r.j ->> 'id'), 60), r.j ->> 'fDec'); end if;
    end if;
  end loop;
  -- eventos de la bitácora (últimos 14 días; no avisan al autor del cambio)
  for r in select substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Bitacora' and left(substr(datos, 4), 1) = '{' and coalesce(substr(datos, 4)::jsonb ->> 'ini', '') <> '' loop
    ts := left(coalesce(r.j ->> 'ts', ''), 10); if ts !~ '^\d{4}-\d{2}-\d{2}$' or hoy - ts::date > ventana then continue; end if;
    if public.apih_norm(r.j ->> 'autor') = u then continue; end if;
    ij := I -> (r.j ->> 'ini'); if ij is null then continue; end if; t := coalesce(r.j ->> 'texto', ''); tit := ij -> 'j' ->> 'titulo'; ijj := ij -> 'j';
    if r.j ->> 'tipo' = 'Comentario' and t !~ '^Estrella Michelin' and public.apih_aviso_aplica(P -> 'ev_comentario', ijj, null, u, adm) then
      avs := avs || public.apih_aviso_mk(tipos, 'ev_comentario', r.j ->> 'id', r.j ->> 'ini', (r.j ->> 'autor') || ': «' || public.apih_cut(t, 90) || '» · ' || tit, ts); end if;
    if r.j ->> 'tipo' = 'Cambio' and t ~ '^Cambio de fase' and public.apih_aviso_aplica(P -> 'ev_fase', ijj, null, u, adm) then
      avs := avs || public.apih_aviso_mk(tipos, 'ev_fase', r.j ->> 'id', r.j ->> 'ini', tit || ': ' || regexp_replace(regexp_replace(t, '^Cambio de fase: ', ''), ' \(forzado.*$', ''), ts); end if;
    if r.j ->> 'tipo' = 'Cambio' and t ~ '^RAG .*→ Rojo' and public.apih_aviso_aplica(P -> 'ev_rag', ijj, null, u, adm) then
      avs := avs || public.apih_aviso_mk(tipos, 'ev_rag', r.j ->> 'id', r.j ->> 'ini', tit || ': ' || t, ts); end if;
    if r.j ->> 'tipo' = 'Edición' and coalesce((P -> 'ev_asigna' ->> 'on')::boolean, false) then
      -- «Hito «x» — Responsable: a → b | Dueño: c → d»: se leen las filas «campo: antes → después»
      m := regexp_match(t, '^(Hito|Riesgo|Decisión|Compromiso|Cambio) «(.*?)» — ');
      body := case when m is not null then regexp_replace(t, '^(Hito|Riesgo|Decisión|Compromiso|Cambio) «(.*?)» — ', '') else t end;
      ent := coalesce(m[2], ''); kind := coalesce(m[1], 'Iniciativa'); valid := true;
      foreach parte in array string_to_array(body, ' | ') loop
        a := strpos(parte, ': '); b := strpos(parte, ' → ');
        if not (a > 1 and b > a) then valid := false; end if;
      end loop;
      if valid then
        foreach parte in array string_to_array(body, ' | ') loop
          a := strpos(parte, ': '); b := strpos(parte, ' → '); f1 := left(parte, a - 1); f2 := substr(parte, a + 2, b - a - 2); f3 := substr(parte, b + 3);
          if f1 ~ '^(Responsable|Dueño)$' and public.apih_norm(f3) = u then
            avs := avs || public.apih_aviso_mk(tipos, 'ev_asigna', (r.j ->> 'id') || f1, r.j ->> 'ini',
              case when ent <> '' then kind || ' «' || ent || '»' else tit end || ': ahora eres ' || case when f1 = 'Dueño' then 'dueño' else 'responsable' end || ' (antes ' || f2 || ') · ' || tit, ts);
          end if;
        end loop;
      end if;
    end if;
  end loop;
  -- canales por los que se entrega cada aviso: los activos para la persona (la app siempre; correo y Teams solo si la organización los habilitó)
  select coalesce(jsonb_agg(q || jsonb_build_object('canales', (
           select coalesce(jsonb_agg(c2 ->> 0), '[]'::jsonb) from jsonb_array_elements(cat -> 'canales') c2
            where coalesce((P -> (q ->> 'tipo') -> 'canales' ->> (c2 ->> 0))::boolean, false) and ((c2 ->> 0) = 'app' or coalesce((canalon ->> (c2 ->> 0))::boolean, false))))
         order by q ->> 'ts' desc, (q ->> 'sev')::int desc), '[]'::jsonb) into avs from jsonb_array_elements(avs) q;
  return jsonb_build_object('catalogo', cat, 'prefs', P, 'avisos', avs);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_calculos_base()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := public.apih_hoy(); fases text[] := array_remove(public.apih_fases(false), 'Cierre');
  ini jsonb := '{}'::jsonb; hit jsonb := '{}'::jsonb; rsk jsonb := '{}'::jsonb;
  r record; j jsonb; i record; ff text[]; ix int; sig jsonb;
  hitos jsonb := '{}'::jsonb;      -- por iniciativa: arreglo de hitos
  riesgos jsonb := '{}'::jsonb;    -- por iniciativa: arreglo de {id, expo, abierto}
  hs jsonb; rs jsonb; abiertas date[]; n_hit int; vivo boolean; hecho boolean; es_prop boolean; fc date; fin_plan date; ds int; tol numeric; umb numeric;
  dsu int; cc2 int; m2 int; ef2 numeric; esp numeric; av numeric; p int; why jsonb; hv int; rc int; exp_ numeric; sumexp numeric; rag text; crit numeric; ti date; tt int; tz int;
begin
  -- 1) hitos (por iniciativa) y su estado
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' loop
    hit := hit || jsonb_build_object(r.id, public.apih_estado_hito(r.j, hoy));
    hitos := jsonb_set(hitos, array[coalesce(r.j ->> 'ini', '')], coalesce(hitos -> coalesce(r.j ->> 'ini', ''), '[]'::jsonb) || jsonb_build_array(r.j), true);
  end loop;
  -- 2) riesgos: se calculan con el umbral de su iniciativa (después de leer las iniciativas)
  -- 3) iniciativas
  for i in select lista, id, substr(datos, 4)::jsonb j from public.registros_v where lista in ('APIH_Proyectos', 'APIH_Propuestas') and left(substr(datos, 4), 1) = '{' loop
    j := i.j; es_prop := j ->> 'tipo' = 'Propuesta' or i.lista = 'APIH_Propuestas';
    hecho := j ->> 'estado' = any (case when es_prop then array['Aprobada','Rechazada','Retirada'] else array['Finalizado','Cancelado'] end);
    vivo := not hecho and coalesce(j ->> 'estado', '') <> 'Stand By';
    hs := coalesce(hitos -> i.id, '[]'::jsonb);
    tol := public.apih_umbral(j, 'tolDesv'); umb := public.apih_umbral(j, 'umbralCritico');
    -- fin proyectado
    fin_plan := public.apih_fecha(j, 'finPlan');
    if j ->> 'estado' = 'Finalizado' then fc := coalesce(public.apih_fecha(j, 'finReal'), public.apih_fecha(j, 'finEst'), fin_plan);
    else
      fc := coalesce(case when public.apih_vacio(j, 'finEst') then null else public.apih_fecha(j, 'finEst') end, fin_plan);
      select max(public.apih_fecha(h, 'fecha')) into ti from jsonb_array_elements(hs) h where h ->> 'completado' is distinct from 'true';
      if ti is not null and (j ->> 'fase') = any (fases) and (fc is null or ti > fc) then fc := ti; end if;
      if vivo and (j ->> 'fase') = any (fases) and public.apih_num(j, 'avance') < 100 and (fc is null or fc < hoy) then fc := hoy; end if;
    end if;
    ds := case when fin_plan is not null and fc is not null then greatest(0, fc - fin_plan) else 0 end;
    -- avance esperado (lineal)
    ti := public.apih_fecha(j, 'inicioPlan');
    esp := case when ti is null or fin_plan is null then 0
                else greatest(0, least(100, (hoy - ti)::numeric / greatest(1, fin_plan - ti) * 100)) end;
    dsu := case when public.apih_vacio(j, 'actualizada') then 999 else hoy - public.apih_fecha(j, 'actualizada') end;
    select count(*) into hv from jsonb_array_elements(hs) h where h ->> 'completado' is distinct from 'true' and public.apih_fecha(h, 'fecha') < hoy;
    -- riesgos de la iniciativa
    select coalesce(sum(public.apih_num(x.j, 'prob') * public.apih_num(x.j, 'imp')) filter (where x.j ->> 'estado' is distinct from 'Cerrado'), 0),
           count(*) filter (where x.j ->> 'estado' is distinct from 'Cerrado' and public.apih_num(x.j, 'prob') * public.apih_num(x.j, 'imp') >= umb)
      into sumexp, rc
      from (select substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'ini' = i.id) x;
    -- semáforo sugerido
    p := 0; why := '[]'::jsonb;
    if ds > 30 then p := p + 2; why := why || to_jsonb('desviación de ' || ds || ' d');
    elsif ds > tol then p := p + 1; why := why || to_jsonb('desviación de ' || ds || ' d'); end if;
    if hv >= 2 then p := p + 2; why := why || to_jsonb(hv || ' hitos vencidos');
    elsif hv = 1 then p := p + 1; why := why || to_jsonb('1 hito vencido'::text); end if;
    if rc > 0 then p := p + 2; why := why || to_jsonb(rc || ' riesgo(s) crítico(s)'); end if;
    av := public.apih_num(j, 'avance');
    if (j ->> 'fase') = any (fases) and esp - av > 25 then p := p + 1; why := why || to_jsonb('avance bajo lo esperado'::text); end if;
    if vivo and (j ->> 'fase') = any (fases) and dsu > public.apih_umbral(j, 'diasSinUpdate') * 2 then p := p + 1; why := why || to_jsonb('sin actualización'::text); end if;
    rag := case when p >= 4 then 'Rojo' when p >= 2 then 'Ámbar' else 'Verde' end;
    crit := (case j ->> 'rag' when 'Rojo' then 40 when 'Ámbar' then 20 else 0 end) + least(30, ds / 2.0) + sumexp / 2
            + (case j ->> 'prioridad' when 'Alta' then 12 when 'Media' then 6 else 0 end) + hv * 4;
    -- compuertas del siguiente paso: próxima fase; si no hay, aprobar (propuesta) o completar (proyecto)
    ff := public.apih_fases(es_prop); ix := array_position(ff, j ->> 'fase');
    sig := case when hecho then '[]'::jsonb
                when ix is not null and ix < cardinality(ff) then public.apih_compuertas(i.id, ff[ix + 1])
                when es_prop then public.apih_compuertas_aprobar(i.id)
                else public.apih_compuertas(i.id, 'Cierre') end;
    cc2 := case when es_prop then 0 else public.apih_avance_calc(j, i.id) end;
    m2 := case when not es_prop and jsonb_typeof(j -> 'avanceManual') = 'number' then greatest(0, least(100, round((j ->> 'avanceManual')::numeric)))::int end;
    ef2 := case when es_prop then public.apih_num(j, 'avance') when j ->> 'estado' = 'Finalizado' then 100 else coalesce(m2, cc2) end;
    ini := ini || jsonb_build_object(i.id, jsonb_build_object('sig', sig, 'avance', ef2, 'avanceCalc', cc2, 'avanceManual', m2,
      'fasesFechas', j -> 'fasesFechas', 'inicioPlan', j -> 'inicioPlan', 'finPlan', j -> 'finPlan',
      'ventanas', case when es_prop then public.apih_ventanas(j, i.id, true) else public.apih_ventanas(j, i.id, false) end,
      'forecast', fc, 'desv', ds, 'atrasado', (vivo and (j ->> 'fase') = any (fases) and ds > tol), 'esperado', esp,
      'roi', case when public.apih_num(j, 'presupuesto') > 0 then ((public.apih_num(j, 'beneficio') - public.apih_num(j, 'presupuesto')) / public.apih_num(j, 'presupuesto')) * 100 end,
      'rag', jsonb_build_object('rag', rag, 'why', why), 'crit', crit, 'dsu', dsu, 'hv', hv, 'umbral', umb, 'tol', tol,
      'compl', public.apih_completitud(j, jsonb_array_length(hs) > 0)));
  end loop;
  -- 4) riesgos con su exposición y nivel (umbral de la iniciativa; si no existe, el de la organización)
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' loop
    umb := coalesce((ini -> (r.j ->> 'ini') ->> 'umbral')::numeric, public.apih_num(public.apih_cfg(), 'umbralCritico'));
    exp_ := public.apih_num(r.j, 'prob') * public.apih_num(r.j, 'imp');
    rsk := rsk || jsonb_build_object(r.id, jsonb_build_object('expo', exp_, 'nivel', public.apih_nivel_riesgo(exp_, umb),
                                      'critico', (r.j ->> 'estado' is distinct from 'Cerrado' and exp_ >= umb)));
  end loop;
  return jsonb_build_object('hoy', hoy, 'ini', ini, 'hitos', hit, 'riesgos', rsk);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_capacidad(c jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := public.apih_hoy(); cfg jsonb := public.apih_cfg(); capmax int := greatest(1, coalesce(nullif(cfg ->> 'capacidadMax', '')::numeric, 5)::int);
  meses jsonb := '[]'::jsonb; m0 date := date_trunc('month', public.apih_hoy())::date; k int; r record; j jsonb; lid text; ps jsonb; gente jsonb := '[]'::jsonb;
  capp jsonb := case when jsonb_typeof(cfg -> 'capPers') = 'object' then cfg -> 'capPers' else '{}'::jsonb end; cap int; ns int[]; cls text[]; n int; s date; e date; fc date; p jsonb;
  prom3 numeric; ms date[]; me_ date[]; ov3 boolean; ov6 boolean; ov12 boolean; v numeric;
begin
  for k in 0 .. 11 loop meses := meses || jsonb_build_array(jsonb_build_object('s', (m0 + (k || ' month')::interval)::date, 'e', ((m0 + ((k + 1) || ' month')::interval)::date - 1))); end loop;
  for r in select q.jj ->> 'lider' lider, jsonb_agg(jsonb_build_object('id', q.id, 'j', q.jj) order by q.id) arr
             from (select id, substr(datos, 4)::jsonb jj from public.registros_v where lista = 'APIH_Proyectos' and left(substr(datos, 4), 1) = '{') q
            where q.jj ->> 'estado' not in ('Finalizado', 'Cancelado', 'Stand By') and coalesce(q.jj ->> 'tipo', '') <> 'Propuesta' and coalesce(q.jj ->> 'lider', '') <> '' group by 1 order by 1 loop
    lid := r.lider; ps := '[]'::jsonb;
    for p in select jsonb_array_elements(r.arr) loop
      j := p -> 'j'; fc := nullif(c -> 'ini' -> (p ->> 'id') ->> 'forecast', '')::date;
      s := coalesce(public.apih_fecha(j, 'inicioPlan'), public.apih_fecha(j, 'inicioReal'), public.apih_fecha(j, 'creada'), hoy);
      e := greatest(public.apih_fecha(j, 'finPlan'), fc);
      ps := ps || jsonb_build_array(jsonb_build_object('id', p ->> 'id', 's', s, 'e', e));
    end loop;
    cap := coalesce(nullif((select value::text::numeric from jsonb_each(capp) where public.apih_norm(key) = public.apih_norm(lid) limit 1), 0)::int, capmax);
    ns := '{}'; cls := '{}';
    for k in 0 .. 11 loop
      s := (meses -> k ->> 's')::date; e := (meses -> k ->> 'e')::date;
      select count(*) into n from jsonb_array_elements(ps) pq where (pq ->> 's')::date <= e and (pq ->> 'e' is null or (pq ->> 'e')::date >= s);
      ns := ns || n; cls := cls || (case when n = 0 then 'n' when n > cap then 'r' when n >= cap * .8 then 'y' else 'g' end);
    end loop;
    prom3 := (ns[1] + ns[2] + ns[3])::numeric / 3;
    gente := gente || jsonb_build_array(jsonb_build_object('n', lid, 'cap', cap, 'ns', to_jsonb(ns), 'cls', to_jsonb(cls), 'ps', ps, 'prom3', prom3, 'hold', greatest(0, cap - prom3),
      'over', jsonb_build_object('3', (select bool_or(x > cap) from unnest(ns[1:3]) x), '6', (select bool_or(x > cap) from unnest(ns[1:6]) x), '12', (select bool_or(x > cap) from unnest(ns[1:12]) x))));
  end loop;
  return jsonb_build_object('meses', meses, 'gente', gente);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_cielo()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := public.apih_hoy(); w0 date := date_trunc('week', public.apih_hoy())::date; cfg jsonb := public.apih_cfg();
  calc jsonb := public.apih_calculos_base(); ctx jsonb; r record; j jsonb; k text; ids text[] := '{}'; M jsonb := '{}'::jsonb;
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

CREATE OR REPLACE FUNCTION public.apih_cielo_impecable(ctx jsonb, j jsonb, p_id text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
AS $function$ select coalesce(j ->> 'tipo', '') <> 'Propuesta' and j ->> 'estado' = 'Finalizado' and public.apih_num(j, 'avance') >= 100
      and not exists (select 1 from jsonb_array_elements(coalesce(ctx -> 'hit' -> p_id, '[]'::jsonb)) h where h ->> 'completado' is distinct from 'true')
      and jsonb_array_length(coalesce(ctx -> 'rsk' -> p_id, '[]'::jsonb)) = 0
      and (public.apih_vacio(j, 'finReal') or public.apih_vacio(j, 'finPlan') or (j ->> 'finReal') <= (j ->> 'finPlan')
           or exists (select 1 from jsonb_array_elements(coalesce(ctx -> 'cam' -> p_id, '[]'::jsonb)) c where c ->> 'estado' = 'Aprobado' and c ->> 'tipo' = 'Fecha')) $function$;

CREATE OR REPLACE FUNCTION public.apih_compuertas(p_id text, p_hasta text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  r public.registros; j jsonb; es_prop boolean; fs text[]; a int; b int; hoy date := (now() at time zone 'America/Santiago')::date; hasta text := case when p_hasta = 'Finalizado' then 'Cierre' else p_hasta end;
  hs jsonb; rs jsonb; g jsonb := '[]'::jsonb; umbral numeric; n_hit int; pend int; k int;
  sinmit boolean; av int; todos boolean;
begin
  select * into r from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = p_id and left(substr(datos, 4), 1) = '{';
  if not found then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002'; end if;
  j := substr(r.datos, 4)::jsonb; umbral := public.apih_umbral(j, 'umbralCritico'); es_prop := r.lista = 'APIH_Propuestas'; fs := public.apih_fases(es_prop);
  select coalesce(jsonb_agg(substr(datos, 4)::jsonb), '[]'::jsonb) into hs from public.registros where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'ini' = p_id;
  select coalesce(jsonb_agg(substr(datos, 4)::jsonb), '[]'::jsonb) into rs from public.registros where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'ini' = p_id;
  n_hit := jsonb_array_length(hs);
  sinmit := exists (select 1 from jsonb_array_elements(rs) x where coalesce(x ->> 'estado', '') <> 'Cerrado' and (x ->> 'prob')::numeric * (x ->> 'imp')::numeric >= umbral and coalesce(x ->> 'mit', '') !~ '\S');
  a := array_position(fs, j ->> 'fase'); b := array_position(fs, hasta);

  if hasta = 'Evaluación' then
    g := g || public.apih_g('Problema/objetivo descrito'::text, coalesce(nullif(j ->> 'problema', ''), nullif(j ->> 'desc', '')) is null);
    g := g || public.apih_g('Sponsor identificado'::text, coalesce(j ->> 'sponsor', '') = '');
  end if;
  if hasta = 'Caso de Negocio' then
    g := g || public.apih_g('Sponsor identificado'::text, coalesce(j ->> 'sponsor', '') = '');
    g := g || public.apih_g('Evaluación de valor/esfuerzo completada'::text, not coalesce(jsonb_typeof(j -> 'score') = 'object' or (jsonb_typeof(j -> 'score') = 'number' and (j ->> 'score')::numeric <> 0), false));
    g := g || public.apih_g('Líder asignado'::text, coalesce(j ->> 'lider', '') = '');
  end if;
  if hasta = 'Aprobación' then
    g := g || public.apih_g('Presupuesto estimado'::text, not coalesce(jsonb_typeof(j -> 'presupuesto') = 'number' and (j ->> 'presupuesto')::numeric > 0, false));
    g := g || public.apih_g('Beneficio esperado'::text, not (coalesce(jsonb_typeof(j -> 'beneficio') = 'number' and (j ->> 'beneficio')::numeric > 0, false) or j ->> 'categoria' = 'Transversal'));
    g := g || public.apih_g('Business case redactado'::text, coalesce(j ->> 'bc', '') = '');
  end if;
  if hasta = 'Ejecución' then
    g := g || public.apih_g('Fechas plan definidas'::text, coalesce(j ->> 'inicioPlan', '') = '' or coalesce(j ->> 'finPlan', '') = '');
    g := g || public.apih_g('Presupuesto asignado'::text, not (coalesce(jsonb_typeof(j -> 'presupuesto') = 'number' and (j ->> 'presupuesto')::numeric > 0, false) or j ->> 'categoria' = 'Transversal'));
    g := g || public.apih_g('Al menos 2 hitos planificados'::text, n_hit < 2);
    g := g || public.apih_g('Riesgos críticos con plan de mitigación'::text, sinmit);
    g := g || public.apih_g('Líder asignado'::text, coalesce(j ->> 'lider', '') = '');
  end if;
  if hasta = 'Transición' then
    todos := b is null or not exists (select 1 from jsonb_array_elements(hs) x where coalesce(array_position(fs, x ->> 'fase'), 0) < b and coalesce(x ->> 'completado', 'false') <> 'true');
    g := g || public.apih_g('Hitos de las fases anteriores completados'::text, not todos);
    g := g || public.apih_g('Sin hitos vencidos'::text, exists (select 1 from jsonb_array_elements(hs) x where coalesce(x ->> 'completado', 'false') <> 'true' and (x ->> 'fecha') < hoy::text));
    g := g || public.apih_g('Riesgos críticos con plan de mitigación'::text, sinmit);
  end if;
  if hasta not in ('Evaluación', 'Caso de Negocio', 'Aprobación', 'Ejecución', 'Transición', 'Cierre') and not es_prop and b is not null and b > 1 then
    g := g || public.apih_g('Fechas plan definidas'::text, coalesce(j ->> 'inicioPlan', '') = '' or coalesce(j ->> 'finPlan', '') = '');
    g := g || public.apih_g('Líder asignado'::text, coalesce(j ->> 'lider', '') = '');
  end if;
  if b is not null and a is not null and b > a and hasta <> 'Transición' then
    select count(*) filter (where coalesce(x ->> 'completado', 'false') <> 'true'), count(*) into pend, k from jsonb_array_elements(hs) x where x ->> 'fase' = j ->> 'fase';
    if k > 0 then g := g || public.apih_g(case when pend > 0 then 'Hitos de la fase ' || (j ->> 'fase') || ' completados (faltan ' || pend || ')' else 'Hitos de la fase ' || (j ->> 'fase') || ' completados' end, pend > 0); end if;
  end if;
  if hasta = 'Cierre' then
    av := public.apih_avance_calc(j, p_id);
    g := g || public.apih_g('Avance al 100%'::text, av < 100);
    g := g || public.apih_g('Todos los hitos completados'::text, exists (select 1 from jsonb_array_elements(hs) x where (x ->> 'fase') is distinct from 'Cierre' and coalesce(x ->> 'completado', 'false') <> 'true'));
    g := g || public.apih_g('Sin riesgos críticos abiertos'::text, exists (select 1 from jsonb_array_elements(rs) x where coalesce(x ->> 'estado', '') <> 'Cerrado' and (x ->> 'prob')::numeric * (x ->> 'imp')::numeric >= umbral));
  end if;
  return g;
end $function$;

CREATE OR REPLACE FUNCTION public.apih_etapas(p_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r public.registros; j jsonb; es_prop boolean; fs text[]; idx int; ult text; out jsonb := '[]'::jsonb; f text; k int := 0; e text; est text[]; etiqueta text;
begin
  select * into r from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = p_id and left(substr(datos, 4), 1) = '{';
  if not found then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002'; end if;
  j := substr(r.datos, 4)::jsonb; es_prop := r.lista = 'APIH_Propuestas'; fs := public.apih_fases(es_prop); idx := array_position(fs, j ->> 'fase'); ult := fs[cardinality(fs)];
  if j ->> 'estado' = any (case when es_prop then array['Aprobada','Rechazada','Retirada'] else array['Finalizado','Cancelado'] end) then return out; end if;
  if j ->> 'estado' <> 'Stand By' then
    foreach f in array fs loop
      k := k + 1;
      if k <> idx then out := out || jsonb_build_object('id', 'f:' || f, 'g', 'Mover de fase', 't', (case when k > idx then 'Avanzar a ' else 'Volver a ' end) || f, 'kind', 'fase', 'to', f, 'gates', public.apih_compuertas(p_id, f)); end if;
    end loop;
    if es_prop and j ->> 'fase' = ult then out := out || jsonb_build_object('id', 'aprobar', 'g', 'Mover de fase', 't', 'Aprobar y crear proyecto', 'kind', 'aprobar', 'gates', public.apih_compuertas_aprobar(p_id)); end if;
    if not es_prop and j ->> 'fase' = ult then out := out || jsonb_build_object('id', 'e:Finalizado', 'g', 'Mover de fase', 't', 'Finalizar proyecto', 'kind', 'estado', 'estado', 'Finalizado', 'gates', public.apih_compuertas(p_id, 'Cierre'), 'motivo', false, 'rev', false); end if;
  end if;
  est := case when es_prop then array['Vigente','En espera','Stand By','Rechazada','Retirada'] else array['En curso','Pausado','Stand By','Cancelado'] end;
  foreach e in array est loop
    if e = j ->> 'estado' then continue; end if;
    etiqueta := case e when 'Pausado' then 'Pausar' when 'En espera' then 'Poner en espera' when 'Stand By' then 'Dejar en Stand By' when 'Cancelado' then 'Cancelar proyecto'
                       when 'Rechazada' then 'Rechazar propuesta' when 'Retirada' then 'Retirar propuesta' when 'En curso' then 'Reactivar proyecto' when 'Vigente' then 'Reactivar propuesta' else e end;
    out := out || jsonb_build_object('id', 'e:' || e, 'g', 'Cambiar estado', 't', etiqueta, 'kind', 'estado', 'estado', e, 'gates', '[]'::jsonb,
             'motivo', e = any (array['En espera','Pausado','Stand By','Rechazada','Retirada','Cancelado']), 'rev', e = any (array['En espera','Pausado']));
  end loop;
  return out;
end $function$;

CREATE OR REPLACE FUNCTION public.apih_hallazgos(c jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := public.apih_hoy(); cfg jsonb := public.apih_cfg();
  cap int := greatest(1, coalesce(nullif(cfg ->> 'capacidadMax', '')::numeric, 5)::int); esc int := coalesce(nullif(cfg ->> 'decEscalaDias', '')::int, 7);
  M jsonb := '{}'::jsonb;            -- id -> iniciativa (con _prop)
  ids text[] := '{}'; r record; j jsonb; k text; x jsonb; ci jsonb;
  out jsonb := '[]'::jsonb; pun jsonb := '{}'::jsonb;
  vivo boolean; es_prop boolean; hecho boolean; sb boolean;
  carga jsonb := '{}'::jsonb;        -- líder -> [ids de proyectos vivos en fases activas]
  nl int; tol numeric; thr numeric; d int; sug text; fc date; fp date; b jsonb; pv numeric; ev numeric; ac numeric; spi numeric; cpi numeric; dfin int;
  hv jsonb; nhv int; mx int; du int; why text[]; rc int; e numeric; dep text; dj jsonb; ii text;
  amb numeric; roj numeric; dias int; falta text[]; pq int; fq int; py int; fy int; fe date; cnt int;
  cand record; semm jsonb := '{}'::jsonb; camm jsonb := '{}'::jsonb; per public.perfiles; evmm jsonb := '{}'::jsonb; em jsonb; mov int; nue int; bh jsonb;
begin
  -- iniciativas visibles para quien llama
  for r in select lista, id, substr(datos, 4)::jsonb j from public.registros_v where lista in ('APIH_Proyectos', 'APIH_Propuestas') and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j || jsonb_build_object('_prop', (r.j ->> 'tipo' = 'Propuesta' or r.lista = 'APIH_Propuestas'));
    M := M || jsonb_build_object(r.id, j); ids := ids || r.id;
  end loop;
  -- vivo = no finalizada y no en Stand By
  -- carga por líder (proyectos vivos en fases activas)
  foreach k in array ids loop
    j := M -> k;
    if not (j ->> '_prop')::boolean and j ->> 'estado' not in ('Finalizado', 'Cancelado', 'Stand By') and (j ->> 'fase') = any (array['Planificación', 'Ejecución', 'Transición']) and coalesce(j ->> 'lider', '') <> '' then
      carga := jsonb_set(carga, array[j ->> 'lider'], coalesce(carga -> (j ->> 'lider'), '[]'::jsonb) || to_jsonb(k), true); end if;
  end loop;

  -- puntaje de las propuestas evaluadas
  foreach k in array ids loop
    j := M -> k;
    if (j ->> '_prop')::boolean and jsonb_typeof(j -> 'score') = 'object' then
      select count(*) into nl from jsonb_each(M) q where not (q.value ->> '_prop')::boolean and q.value ->> 'estado' not in ('Finalizado', 'Cancelado', 'Stand By') and coalesce(q.value ->> 'lider', '') <> '' and q.value ->> 'lider' = j ->> 'lider';
      pun := pun || jsonb_build_object(k, public.apih_puntaje(j, nullif(c -> 'ini' -> k ->> 'roi', '')::numeric, nl, cap));
    end if;
  end loop;

  -- valor ganado contra la línea base congelada (SPI, CPI, desvío del fin y cambios de hitos)
  foreach k in array ids loop
    j := M -> k; b := j -> 'base'; ci := c -> 'ini' -> k;
    continue when (j ->> '_prop')::boolean or ci is null or jsonb_typeof(b) <> 'object' or not (public.apih_num(b, 'pres') > 0) or public.apih_vacio(b, 'inicio') or public.apih_vacio(b, 'fin');
    pv := public.apih_num(b, 'pres') * greatest(0, least(1, (hoy - public.apih_fecha(b, 'inicio'))::numeric / greatest(1, public.apih_fecha(b, 'fin') - public.apih_fecha(b, 'inicio'))));
    ev := public.apih_num(b, 'pres') * coalesce((ci ->> 'avance')::numeric, 0) / 100; ac := public.apih_num(j, 'gastado');
    bh := case when jsonb_typeof(b -> 'hitos') = 'array' then b -> 'hitos' else '[]'::jsonb end;
    select count(*) filter (where o is not null and public.apih_fecha(h, 'fecha') > public.apih_fecha(o, 'fecha')), count(*) filter (where o is null) into mov, nue
      from (select h, (select ob from jsonb_array_elements(bh) ob where ob ->> 'id' = h ->> 'id' limit 1) o
              from (select substr(datos, 4)::jsonb h from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') q where h ->> 'ini' = k) t;
    evmm := evmm || jsonb_build_object(k, jsonb_build_object('pv', pv, 'ev', ev, 'ac', ac, 'spi', case when pv > 0 then ev / pv end, 'cpi', case when ac > 0 then ev / ac end,
        'dfin', nullif(ci ->> 'forecast', '')::date - public.apih_fecha(b, 'fin'), 'movidos', mov, 'nuevos', nue));
  end loop;

  -- ===== Reglas PMO =====
  foreach k in array ids loop
    j := M -> k; es_prop := (j ->> '_prop')::boolean; continue when es_prop;
    hecho := j ->> 'estado' in ('Finalizado', 'Cancelado'); sb := j ->> 'estado' = 'Stand By'; continue when sb;
    ci := c -> 'ini' -> k; continue when ci is null;
    if not hecho and j ->> 'estado' = 'En curso' and (j ->> 'fase') = any (array['Planificación', 'Ejecución', 'Transición']) then
      d := coalesce((ci ->> 'desv')::int, 0); tol := public.apih_umbral(j, 'tolDesv');
      if d > tol then
        sug := ci -> 'rag' ->> 'rag';
        out := out || public.apih_hf('PMO', 'Proyecto atrasado', case when d > 30 then 3 else 2 end, k, jsonb_build_array(k),
          (j ->> 'titulo') || ' está atrasado (+' || d || ' d)',
          'Fin plan ' || public.apih_fd(public.apih_fecha(j, 'finPlan')) || ', proyectado ' || public.apih_fd(nullif(ci ->> 'forecast', '')::date) || '. Avance ' || public.apih_pct((ci ->> 'avance')::numeric) || ' vs ' || public.apih_pct((ci ->> 'esperado')::numeric) || ' esperado.',
          case when j ->> 'rag' is distinct from sug then jsonb_build_array(jsonb_build_object('t', 'Marcar RAG ' || sug, 'a', 'fxrag', 'id', k, 'rag', sug))
               else jsonb_build_array(jsonb_build_object('t', 'Crear acción de recuperación', 'a', 'fxacc', 'id', k)) end);
      end if;
      em := evmm -> k;
      if em is not null then
        spi := nullif(em ->> 'spi', '')::numeric; cpi := nullif(em ->> 'cpi', '')::numeric; dfin := (em ->> 'dfin')::int;
        if (spi is not null and spi < .85) or (cpi is not null and cpi < .85) then
          out := out || public.apih_hf('PMO', 'Desempeño vs línea base', case when (spi is not null and spi < .7) or (cpi is not null and cpi < .7) then 3 else 2 end, k, jsonb_build_array(k),
            (j ->> 'titulo') || ': desempeño bajo la línea base',
            'SPI ' || coalesce(to_char(spi, 'FM990.00'), '—') || ' · CPI ' || coalesce(to_char(cpi, 'FM990.00'), '—') || ' · ' || case when dfin > 0 then '+' || dfin || ' d' else 'sin atraso' end || ' vs fin base.',
            jsonb_build_array(jsonb_build_object('t', 'Abrir proyecto', 'a', 'fxsel', 'id', k)));
        end if;
      end if;
      du := coalesce((ci ->> 'dsu')::int, 999); thr := public.apih_umbral(j, 'diasSinUpdate');
      if du > thr then
        out := out || public.apih_hf('PMO', 'Sin actualización', case when du > thr * 2 then 2 else 1 end, k, jsonb_build_array(k),
          (j ->> 'titulo') || ' sin actualización hace ' || du || ' d',
          'Última actualización: ' || public.apih_fd(public.apih_fecha(j, 'actualizada')) || '. Responsable: ' || coalesce(j ->> 'lider', '') || '. Umbral: ' || thr::int || ' d.',
          jsonb_build_array(jsonb_build_object('t', 'Solicitar actualización', 'a', 'fxnudge', 'id', k)));
      end if;
    end if;
    if j ->> 'estado' = 'Pausado' and not public.apih_vacio(j, 'estadoRev') and public.apih_fecha(j, 'estadoRev') < hoy then
      out := out || public.apih_hf('PMO', 'Proyecto atrasado', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ': revisión de “Pausado” vencida (' || public.apih_fd(public.apih_fecha(j, 'estadoRev')) || ')',
        'Motivo: ' || coalesce(nullif(j ->> 'estadoMotivo', ''), '—') || '. Decidir si se reanuda o se cancela.', jsonb_build_array(jsonb_build_object('t', 'Abrir proyecto', 'a', 'fxsel', 'id', k)));
    end if;
    if not hecho and j ->> 'estado' = 'En curso' then
      select coalesce(jsonb_agg(h order by h ->> 'fecha', h ->> 'id'), '[]'::jsonb) into hv
        from (select substr(datos, 4)::jsonb h from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') q
       where h ->> 'ini' = k and h ->> 'completado' is distinct from 'true' and public.apih_fecha(h, 'fecha') < hoy;
      nhv := jsonb_array_length(hv);
      if nhv > 0 then
        mx := hoy - public.apih_fecha(hv -> 0, 'fecha');
        out := out || public.apih_hf('PMO', 'Hito vencido', case when mx > 30 or nhv > 2 then 3 else 2 end, k, jsonb_build_array(k),
          nhv || ' hito(s) vencido(s) en ' || (j ->> 'titulo'),
          (select string_agg('“' || (h ->> 'nombre') || '” (' || public.apih_fd(public.apih_fecha(h, 'fecha')) || ', hace ' || (hoy - public.apih_fecha(h, 'fecha')) || ' d)', '; ') from (select h from jsonb_array_elements(hv) h limit 3) t3) || case when nhv > 3 then '…' else '' end,
          jsonb_build_array(jsonb_build_object('t', 'Replanificar primer hito', 'a', 'fxhito', 'id', hv -> 0 ->> 'id'), jsonb_build_object('t', 'Marcar completado', 'a', 'fxdone', 'id', hv -> 0 ->> 'id')));
      end if;
    end if;
  end loop;
  -- decisiones vencidas y escaladas
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Decisiones' and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j; continue when j ->> 'estado' is distinct from 'Pendiente' or public.apih_vacio(j, 'limite');
    continue when coalesce(j ->> 'ini', '') <> '' and not (M ? (j ->> 'ini'));
    d := hoy - public.apih_fecha(j, 'limite');
    if d > 0 then
      out := out || public.apih_hf('PMO', 'Decisión vencida', 2, j ->> 'ini', case when coalesce(j ->> 'ini', '') <> '' then jsonb_build_array(j ->> 'ini') else '[]'::jsonb end,
        'Decisión vencida hace ' || d || ' d: ' || coalesce(j ->> 'titulo', ''), coalesce(j ->> 'tipo', '') || ' · solicitada por ' || coalesce(j ->> 'solicita', '') || '. Debe resolverse en comité.',
        jsonb_build_array(jsonb_build_object('t', 'Resolver ahora', 'a', 'resolvedec', 'id', r.id)));
    end if;
  end loop;
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Decisiones' and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j; continue when j ->> 'estado' is distinct from 'Pendiente' or public.apih_vacio(j, 'limite');
    continue when coalesce(j ->> 'ini', '') <> '' and not (M ? (j ->> 'ini'));
    d := hoy - public.apih_fecha(j, 'limite');
    if d > esc then
      out := out || public.apih_hf('PMO', 'Decisión escalada', 3, j ->> 'ini', case when coalesce(j ->> 'ini', '') <> '' then jsonb_build_array(j ->> 'ini') else '[]'::jsonb end,
        'Decisión escalada (' || d || ' d de atraso): ' || coalesce(j ->> 'titulo', ''), 'Superó el plazo de escalamiento (' || esc || ' d). Requiere resolución del rol Administra.',
        jsonb_build_array(jsonb_build_object('t', 'Resolver ahora', 'a', 'resolvedec', 'id', r.id)));
    end if;
  end loop;

  -- ===== Reglas de riesgos =====
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j; continue when j ->> 'estado' = 'Cerrado';
    if M ? (j ->> 'ini') then
      x := M -> (j ->> 'ini'); continue when x ->> 'estado' in ('Finalizado', 'Cancelado', 'Aprobada', 'Rechazada', 'Retirada', 'Stand By'); end if;
    e := coalesce((c -> 'riesgos' -> r.id ->> 'expo')::numeric, 0); ii := j ->> 'ini';
    if coalesce((c -> 'riesgos' -> r.id ->> 'critico')::boolean, false) then
      out := out || public.apih_hf('Riesgos', 'Impacto alto + Probabilidad alta', 3, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Riesgo crítico (' || e::int || '): ' || coalesce(j ->> 'desc', ''), 'Impacto ' || (j ->> 'imp') || '/5 · Probabilidad ' || (j ->> 'prob') || '/5 · ' || coalesce(j ->> 'estado', '') || '. Dueño: ' || coalesce(nullif(j ->> 'dueno', ''), 'sin dueño') || '.',
        jsonb_build_array(jsonb_build_object('t', 'Ver riesgo', 'a', 'fxrisk', 'id', r.id)), r.id);
    elsif public.apih_num(j, 'imp') >= 4 then
      out := out || public.apih_hf('Riesgos', 'Impacto alto', 2, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Impacto alto: ' || coalesce(j ->> 'desc', ''), 'Impacto ' || (j ->> 'imp') || '/5 con probabilidad ' || (j ->> 'prob') || '/5 (exposición ' || e::int || ').',
        jsonb_build_array(jsonb_build_object('t', 'Ver riesgo', 'a', 'fxrisk', 'id', r.id)), r.id);
    elsif public.apih_num(j, 'prob') >= 4 then
      out := out || public.apih_hf('Riesgos', 'Probabilidad alta', 2, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Probabilidad alta: ' || coalesce(j ->> 'desc', ''), 'Probabilidad ' || (j ->> 'prob') || '/5 con impacto ' || (j ->> 'imp') || '/5 (exposición ' || e::int || ').',
        jsonb_build_array(jsonb_build_object('t', 'Ver riesgo', 'a', 'fxrisk', 'id', r.id)), r.id);
    end if;
    if e >= 10 and public.apih_vacio(j, 'mit') then
      out := out || public.apih_hf('Riesgos', 'Sin plan de mitigación', 2, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Sin mitigación definida: ' || coalesce(j ->> 'desc', ''), 'Exposición ' || e::int || '. Define plan y dueño.',
        jsonb_build_array(jsonb_build_object('t', 'Definir mitigación', 'a', 'fxrisk', 'id', r.id)), r.id);
    end if;
  end loop;
  -- dependencias críticas
  foreach k in array ids loop
    j := M -> k; continue when (j ->> '_prop')::boolean or j ->> 'estado' in ('Finalizado', 'Cancelado', 'Stand By') or jsonb_typeof(j -> 'deps') <> 'array';
    for dep in select jsonb_array_elements_text(j -> 'deps') loop
      continue when not (M ? dep); dj := M -> dep;
      continue when dj ->> 'estado' in (case when (dj ->> '_prop')::boolean then 'Aprobada' else 'Finalizado' end, case when (dj ->> '_prop')::boolean then 'Rechazada' else 'Cancelado' end, 'Retirada', 'Stand By');
      why := '{}';
      if dj ->> 'rag' = 'Rojo' then why := array_append(why, ('RAG Rojo')::text); end if;
      if coalesce((c -> 'ini' -> dep ->> 'atrasado')::boolean, false) then why := array_append(why, (('atrasada +' || coalesce(c -> 'ini' -> dep ->> 'desv', '0') || ' d'))::text); end if;
      select count(*) into rc from public.registros_v q where q.lista = 'APIH_Riesgos' and left(substr(q.datos, 4), 1) = '{' and substr(q.datos, 4)::jsonb ->> 'ini' = dep and coalesce((c -> 'riesgos' -> q.id ->> 'critico')::boolean, false);
      if rc > 0 then why := array_append(why, ((rc || ' riesgo(s) crítico(s)'))::text); end if;
      if coalesce(array_length(why, 1), 0) > 0 then
        out := out || public.apih_hf('Riesgos', 'Dependencias críticas', case when array_length(why, 1) > 1 then 3 else 2 end, k, jsonb_build_array(k),
          (j ->> 'titulo') || ' depende de ' || (dj ->> 'titulo') || ' (' || array_to_string(why, ', ') || ')',
          'Fin proyectado de la predecesora: ' || public.apih_fd(nullif(c -> 'ini' -> dep ->> 'forecast', '')::date) || '. Un retraso se propaga a ' || (j ->> 'titulo') || '.',
          jsonb_build_array(jsonb_build_object('t', 'Registrar riesgo de dependencia', 'a', 'fxdeprisk', 'id', k, 'dep', dep)));
      end if;
    end loop;
  end loop;

  -- ===== Reglas de roadmap =====
  for r in select key l, value a from jsonb_each(carga) order by key loop
    if jsonb_array_length(r.a) > cap then
      out := out || public.apih_hf('Roadmap', 'Sobrecarga de líder', 2, null, r.a, r.l || ' lidera ' || jsonb_array_length(r.a) || ' proyectos activos (capacidad ' || cap || ')',
        (select string_agg(M -> t ->> 'titulo', ' · ') from jsonb_array_elements_text(r.a) t), jsonb_build_array(jsonb_build_object('t', 'Priorizar cierres', 'a', 'go', 'v', 'portfolio')));
    end if;
  end loop;
  foreach k in array ids loop
    j := M -> k; continue when (j ->> '_prop')::boolean or j ->> 'estado' in ('Finalizado', 'Cancelado', 'Stand By'); ci := c -> 'ini' -> k;
    if jsonb_typeof(j -> 'deps') = 'array' and not public.apih_vacio(j, 'inicioPlan') then
      for dep in select jsonb_array_elements_text(j -> 'deps') loop
        continue when not (M ? dep); dj := M -> dep;
        continue when dj ->> 'estado' in ('Finalizado', 'Cancelado', 'Aprobada', 'Rechazada', 'Retirada', 'Stand By');
        fe := nullif(c -> 'ini' -> dep ->> 'forecast', '')::date;
        if fe is not null and public.apih_fecha(j, 'inicioPlan') < fe and dj ->> 'fase' <> 'Cierre' and j ->> 'estado' = 'En curso' and (j ->> 'fase' = 'Planificación' or public.apih_fecha(j, 'inicioPlan') > hoy) then
          out := out || public.apih_hf('Roadmap', 'Secuencia de dependencias', 2, k, jsonb_build_array(k),
            (j ->> 'titulo') || ' inicia (' || public.apih_fd(public.apih_fecha(j, 'inicioPlan')) || ') antes de que termine ' || (dj ->> 'titulo') || ' (' || public.apih_fd(fe) || ')',
            'Conflicto de secuencia en el roadmap. Ajusta fechas o rompe la dependencia.', jsonb_build_array(jsonb_build_object('t', 'Editar fechas', 'a', 'edit', 't2', 'ini', 'id', k)));
        end if;
      end loop;
    end if;
    if (j ->> 'fase') = any (array['Planificación', 'Ejecución', 'Transición']) and not public.apih_vacio(j, 'finPlan') and ci is not null then
      fp := public.apih_fecha(j, 'finPlan'); fc := nullif(ci ->> 'forecast', '')::date;
      if fc is not null then
        pq := extract(quarter from fp)::int; fq := extract(quarter from fc)::int; py := extract(year from fp)::int; fy := extract(year from fc)::int;
        if fy * 4 + fq > py * 4 + pq then
          out := out || public.apih_hf('Roadmap', 'Desfase de trimestre', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ' se desplaza de Q' || pq || ' ' || py || ' a Q' || fq || ' ' || fy,
            'Fin plan ' || public.apih_fd(fp) || ' → proyectado ' || public.apih_fd(fc) || '. Comunica el cambio al comité.',
            jsonb_build_array(jsonb_build_object('t', 'Crear decisión', 'a', 'mkdec', 'id', k, 'tp', 'Mantener', 'ti', 'Reprogramar ' || (j ->> 'titulo') || ' a Q' || fq || ' ' || fy, 'rec', 'Pronóstico ' || public.apih_fd(fc) || ' vs línea base ' || public.apih_fd(fp) || '.')));
        end if;
      end if;
    end if;
  end loop;
  -- propuestas: candidatas a iniciar (las 3 de mayor puntaje)
  for cand in select p.k, p.j, coalesce((pun ->> p.k)::int, 0) pt from (select i k, M -> i j from unnest(ids) i) p
               where (p.j ->> '_prop')::boolean and p.j ->> 'estado' = 'Vigente' and (p.j ->> 'fase' = 'Aprobación' or (p.j ->> 'fase' = 'Evaluación' and coalesce((pun ->> p.k)::int, 0) >= 70))
               order by coalesce((pun ->> p.k)::int, 0) desc, p.k limit 3 loop
    nl := jsonb_array_length(coalesce(carga -> (cand.j ->> 'lider'), '[]'::jsonb));
    out := out || public.apih_hf('Roadmap', 'Candidatos a iniciar', 1, cand.k, jsonb_build_array(cand.k), 'Propuesta candidata a iniciar: ' || (cand.j ->> 'titulo') || ' (puntaje ' || cand.pt || ')',
      case when nl < cap then (cand.j ->> 'lider') || ' tiene capacidad disponible (' || nl || '/' || cap || ').' else (cand.j ->> 'lider') || ' está al límite de capacidad: considera reasignar.' end,
      jsonb_build_array(jsonb_build_object('t', 'Proponer “Iniciar”', 'a', 'mkdec', 'id', cand.k, 'tp', 'Iniciar', 'ti', 'Iniciar ' || (cand.j ->> 'titulo'),
        'rec', 'Puntaje de priorización ' || cand.pt || '; ' || case when nl < cap then 'hay capacidad' else 'revisar capacidad' end || '.')));
  end loop;
  foreach k in array ids loop
    j := M -> k; continue when not (j ->> '_prop')::boolean or j ->> 'estado' in ('Aprobada', 'Rechazada', 'Retirada', 'Stand By');
    dias := hoy - coalesce(public.apih_fecha(j, 'faseDesde'), public.apih_fecha(j, 'actualizada'), public.apih_fecha(j, 'creada'), hoy);
    amb := coalesce(nullif(public.apih_umbral(j, 'propDiasAmb'), 0), 30); roj := coalesce(nullif(public.apih_umbral(j, 'propDiasRojo'), 0), 60);
    x := jsonb_build_array(jsonb_build_object('t', 'Abrir propuesta', 'a', 'fxsel', 'id', k));
    semm := semm || jsonb_build_object(k, jsonb_build_object('dias', dias, 'nivel', case when dias > roj then 'rojo' when dias > amb then 'amb' else 'ok' end));
    if j ->> 'estado' = 'Vigente' and dias > amb then
      out := out || public.apih_hf('Roadmap', 'Propuesta estancada', case when dias > roj then 2 else 1 end, k, jsonb_build_array(k), (j ->> 'titulo') || ' lleva ' || dias || ' d en la fase ' || (j ->> 'fase'),
        'Umbral ' || amb::int || ' d (rojo ' || roj::int || ' d). Responsable: ' || coalesce(j ->> 'lider', '') || '. Avanzar, poner en espera o retirar.', x);
    end if;
    if j ->> 'estado' = 'En espera' and not public.apih_vacio(j, 'estadoRev') and public.apih_fecha(j, 'estadoRev') < hoy then
      out := out || public.apih_hf('Roadmap', 'Propuesta estancada', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ': revisión de “En espera” vencida (' || public.apih_fd(public.apih_fecha(j, 'estadoRev')) || ')',
        'Motivo: ' || coalesce(nullif(j ->> 'estadoMotivo', ''), '—') || '. Decidir si se retoma, se rechaza o se retira.', x);
    end if;
    falta := '{}';
    if public.apih_vacio(j, 'sponsor') then falta := array_append(falta, ('sponsor')::text); end if;
    if j ->> 'fase' in ('Caso de Negocio', 'Aprobación') then
      if public.apih_vacio(j, 'bc') then falta := array_append(falta, ('business case')::text); end if;
      if not (public.apih_num(j, 'presupuesto') > 0) then falta := array_append(falta, ('costo estimado')::text); end if;
      if not (public.apih_num(j, 'beneficio') > 0) then falta := array_append(falta, ('beneficio estimado')::text); end if;
    end if;
    if coalesce(array_length(falta, 1), 0) > 0 and j ->> 'estado' = 'Vigente' then
      out := out || public.apih_hf('Roadmap', 'Propuesta incompleta', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ': falta ' || array_to_string(falta, ', '),
        'Completa los datos para poder avanzar a la siguiente fase.', x);
    end if;
  end loop;
  -- proyectos de prioridad baja en Planificación con líder sobrecargado
  foreach k in array ids loop
    j := M -> k; continue when (j ->> '_prop')::boolean or j ->> 'estado' in ('Finalizado', 'Cancelado', 'Stand By');
    if j ->> 'prioridad' = 'Baja' and j ->> 'fase' = 'Planificación' and jsonb_array_length(coalesce(carga -> (j ->> 'lider'), '[]'::jsonb)) > cap then
      out := out || public.apih_hf('Roadmap', 'Sobrecarga de líder', 1, k, jsonb_build_array(k), 'Considera pausar ' || (j ->> 'titulo') || ' (prioridad baja, líder sobrecargado)',
        'Libera capacidad para proyectos de mayor prioridad.', jsonb_build_array(jsonb_build_object('t', 'Proponer “Pausar”', 'a', 'mkdec', 'id', k, 'tp', 'Pausar', 'ti', 'Pausar ' || (j ->> 'titulo'), 'rec', 'Prioridad baja y líder sobre su capacidad.')));
    end if;
  end loop;

  -- cambios que quien llama puede resolver (sponsor de la iniciativa, Responsable o Administra, con permiso sobre su área); no el que los solicitó salvo Administra
  select * into per from public.perfiles where email = public.apih_email() and activo;
  if per.email is not null then
    for r in select q.id, substr(q.datos, 4)::jsonb j, (select i.area from public.registros_v i where i.id = substr(q.datos, 4)::jsonb ->> 'ini' and i.lista in ('APIH_Proyectos', 'APIH_Propuestas') limit 1) area
               from public.registros_v q where q.lista = 'APIH_Cambios' and left(substr(q.datos, 4), 1) = '{' loop
      continue when r.j ->> 'estado' is distinct from 'Solicitado';
      j := coalesce(M -> (r.j ->> 'ini'), '{}'::jsonb);
      camm := camm || jsonb_build_object(r.id, not public.apih_solo_lectura() and public.apih_edita_area(r.area)
        and (per.rol = 'admin' or (per.rol = 'editor' and per.gobierna) or (nullif(j ->> 'sponsor', '') is not null and (j ->> 'sponsor') in (coalesce(per.nombre, ''), per.email)))
        and (per.rol = 'admin' or coalesce(r.j ->> 'solicita', '') is distinct from coalesce(nullif(per.nombre, ''), per.email)));
    end loop;
  end if;

  -- uid por orden de generación y orden por severidad (estable)
  select coalesce(jsonb_agg(f || jsonb_build_object('uid', 'F' || (o - 1)) order by -(f ->> 'sev')::int, o), '[]'::jsonb) into out from jsonb_array_elements(out) with ordinality t(f, o);
  return jsonb_build_object('hallazgos', out, 'puntajes', pun, 'evm', evmm, 'sem', semm, 'cambios', camm);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_hito_estado(p_id text, p_completado boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare hoy date := (now() at time zone 'America/Santiago')::date; r public.registros; h jsonb; ir public.registros; i jsonb; fs text[]; auto boolean := false;
begin
  if public.apih_rol() is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  select * into r from public.registros where lista = 'APIH_Hitos' and id = p_id for update;
  if not found then raise exception 'APIH: el hito % no existe', p_id using errcode = 'P0002'; end if;
  if not public.apih_edita_area(r.area) then raise exception 'APIH: sin permiso para editar hitos de esta área' using errcode = '42501'; end if;
  h := substr(r.datos, 4)::jsonb;
  h := h || jsonb_build_object('completado', p_completado, 'fechaReal', case when p_completado then hoy::text else null end);
  perform set_config('apih.interno', 'on', true);
  update public.registros set datos = 'p1.' || h::text where lista = 'APIH_Hitos' and id = p_id;
  select * into ir from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = h ->> 'ini';
  if found then
    i := substr(ir.datos, 4)::jsonb || jsonb_build_object('actualizada', hoy::text);
    if ir.lista = 'APIH_Proyectos' then
      i := public.apih_avance_fila(i, ir.id, hoy);
      fs := public.apih_fases(false);
      if p_completado and i ->> 'estado' = 'En curso' and i ->> 'fase' = fs[cardinality(fs)] and cardinality(public.apih_faltan_transicion(ir.id, 'Cierre')) = 0 then
        i := public.apih_avance_fila(i || jsonb_build_object('estado', 'Finalizado', 'finReal', hoy::text, 'estadoMotivo', '', 'estadoRev', null), ir.id, hoy);
        auto := true;
      end if;
    end if;
    update public.registros set datos = 'p1.' || i::text where lista = ir.lista and id = ir.id;
  end if;
  perform public.apih_bitacora(h ->> 'ini', 'Actualización', case when p_completado then 'Hito completado: ' else 'Hito reabierto: ' end || coalesce(h ->> 'nombre', ''));
  if auto then perform public.apih_bitacora(h ->> 'ini', 'Cambio', 'Estado: En curso → Finalizado — cierre automático: se completó lo último de la fase ' || (i ->> 'fase')); end if;
  perform set_config('apih.interno', 'off', true);
  return jsonb_build_object('completado', p_completado, 'fechaReal', h -> 'fechaReal', 'autoCompletado', auto);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_michelin_n(j jsonb, p_id text, hoy date, desv_ integer)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare hs jsonb[]; g1 jsonb[]; h jsonb; f1 text; n int := 0; cam_f boolean; cam_p boolean; mid date; hm jsonb[]; ti date; tf date; todos boolean := true; ok boolean;
  fases text[] := public.apih_fases(false);
begin
  if coalesce(j ->> 'tipo', '') = 'Propuesta' or coalesce(j ->> 'estado', '') not in ('En curso', 'Finalizado') then return 0; end if;
  select coalesce(array_agg(x order by x ->> 'fecha', x ->> 'id'), '{}') into hs
    from (select substr(datos, 4)::jsonb x from public.registros where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') q where x ->> 'ini' = p_id;
  select exists (select 1 from public.registros where lista = 'APIH_Cambios' and substr(datos, 4)::jsonb ->> 'ini' = p_id and substr(datos, 4)::jsonb ->> 'estado' = 'Aprobado' and substr(datos, 4)::jsonb ->> 'tipo' = 'Fecha') into cam_f;
  select exists (select 1 from public.registros where lista = 'APIH_Cambios' and substr(datos, 4)::jsonb ->> 'ini' = p_id and substr(datos, 4)::jsonb ->> 'estado' = 'Aprobado' and substr(datos, 4)::jsonb ->> 'tipo' = 'Presupuesto') into cam_p;
  -- primera fase con hitos; si ninguno trae fase (datos importados), el primer hito del cronograma
  select f into f1 from unnest(fases) with ordinality t(f, o) where exists (select 1 from unnest(hs) x where x ->> 'fase' = f) order by o limit 1;
  if f1 is not null then g1 := array(select x from unnest(hs) x where x ->> 'fase' = f1);
  elsif coalesce(array_length(hs, 1), 0) > 0 then g1 := array[hs[1]]; else g1 := '{}'; end if;
  if coalesce(array_length(g1, 1), 0) > 0 then
    n := 1; foreach h in array g1 loop
      ok := h ->> 'completado' = 'true' and (public.apih_vacio(h, 'fechaReal') or public.apih_fecha(h, 'fechaReal') <= public.apih_fecha(h, 'fecha') or cam_f);
      if not ok then n := 0; exit; end if; end loop; end if;
  ti := public.apih_fecha(j, 'inicioPlan'); tf := public.apih_fecha(j, 'finPlan');
  if n >= 1 and ti is not null and tf is not null then
    mid := ti + ((tf - ti) / 2);
    if hoy >= mid then
      hm := array(select x from unnest(hs) x where public.apih_fecha(x, 'fecha') <= mid);
      if coalesce(array_length(hm, 1), 0) > 0 then
        todos := true; foreach h in array hm loop
          if not (h ->> 'completado' = 'true' and (public.apih_vacio(h, 'fechaReal') or public.apih_fecha(h, 'fechaReal') <= public.apih_fecha(h, 'fecha') or cam_f)) then todos := false; exit; end if; end loop;
        if todos then n := 2; end if;
      elsif desv_ <= public.apih_umbral(j, 'tolDesv') then n := 2; end if;
    end if;
  end if;
  if n >= 2 and j ->> 'estado' = 'Finalizado' and public.apih_num(j, 'avance') >= 100 then
    todos := true; foreach h in array hs loop
      if not (h ->> 'completado' = 'true' and (public.apih_vacio(h, 'fechaReal') or public.apih_fecha(h, 'fechaReal') <= public.apih_fecha(h, 'fecha') or cam_f)) then todos := false; exit; end if; end loop;
    if todos and (case when public.apih_num(j, 'beneficio') > 0 then public.apih_num(j, 'ahorroReal') > 0 else length(btrim(coalesce(j ->> 'resultadoNota', ''))) >= 10 end)
       and (public.apih_vacio(j, 'finReal') or tf is null or public.apih_fecha(j, 'finReal') <= tf or cam_f)
       and (not (public.apih_num(j, 'presupuesto') > 0) or public.apih_num(j, 'gastado') <= public.apih_num(j, 'presupuesto') or cam_p) then n := 3; end if;
  end if;
  return n;
end $function$;

CREATE OR REPLACE FUNCTION public.apih_pasos(calc jsonb, ctx jsonb, mp jsonb, proy jsonb, hoy date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hd text := hoy::text; out jsonb := '{}'::jsonb; k text; j jsonb; arr jsonb; x jsonb; es_prop boolean; hecho boolean; vivo boolean; ff text[]; ix int; nx text;
  dow int; n int; sig jsonb; falta jsonb; cerca boolean; ven jsonb; vfin text; nv jsonb; ex numeric; lbl text; dia_off boolean; tip text; kk int;
begin
  for k, j in select key, value from jsonb_each(coalesce(mp, '{}'::jsonb)) loop
    es_prop := (j ->> 'tipo') = 'Propuesta';
    hecho := (j ->> 'estado') = any (case when es_prop then array['Aprobada', 'Rechazada', 'Retirada'] else array['Finalizado', 'Cancelado'] end);
    continue when hecho;
    vivo := (j ->> 'estado') <> 'Stand By';
    arr := '[]'::jsonb;
    -- hitos abiertos
    for x in select h from jsonb_array_elements(coalesce(ctx -> 'hit' -> k, '[]'::jsonb)) h
              where not coalesce((h ->> 'completado')::boolean, false) and coalesce(h ->> 'fecha', '') <> '' order by h ->> 'fecha' loop
      if x ->> 'fecha' < hd then
        arr := arr || jsonb_build_object('k', k || ':hv' || (x ->> 'id'), 'u', 0, 'tipo', 'Hito vencido', 't', 'Cierra o reprograma «' || (x ->> 'nombre') || '»',
          'por', 'Venció hace ' || (hoy - (x ->> 'fecha')::date) || ' d. Mientras siga abierto, el indicador de Hitos queda en rojo.', 'prot', 'Hitos', 'btn', 'Editar hito', 'act', 'edit',
          'd', jsonb_build_object('t', 'hito', 'id', x ->> 'id'), 'f', x ->> 'fecha', 'nr', jsonb_build_object('h', x ->> 'id'));
      elsif x ->> 'fecha' = hd then
        arr := arr || jsonb_build_object('k', k || ':hh' || (x ->> 'id'), 'u', 0, 'tipo', 'Hito', 't', 'Marca «' || (x ->> 'nombre') || '» como cumplido', 'por', 'Vence hoy.', 'prot', 'Hitos',
          'btn', 'Marcar cumplido', 'act', 'hitotoggle', 'd', jsonb_build_object('id', x ->> 'id'), 'f', x ->> 'fecha', 'nr', jsonb_build_object('h', x ->> 'id'));
      end if;
    end loop;
    for x in select h from jsonb_array_elements(coalesce(ctx -> 'hit' -> k, '[]'::jsonb)) h
              where not coalesce((h ->> 'completado')::boolean, false) and (h ->> 'fecha') > hd and (h ->> 'fecha')::date - hoy <= 7 order by h ->> 'fecha' limit 3 loop
      arr := arr || jsonb_build_object('k', k || ':hs' || (x ->> 'id'), 'u', 1, 'tipo', 'Hito', 't', 'Prepara «' || (x ->> 'nombre') || '» (' || public.apih_fzd(x ->> 'fecha', hoy) || ')',
        'por', 'Vence en ' || ((x ->> 'fecha')::date - hoy) || ' d' || case when coalesce(x ->> 'resp', '') <> '' then ' · ' || (x ->> 'resp') else '' end || '.', 'prot', 'Hitos', 'btn', 'Ver hito', 'act', 'sel',
        'd', jsonb_build_object('t', 'hito', 'id', x ->> 'id'), 'f', x ->> 'fecha', 'nr', jsonb_build_object('h', x ->> 'id'));
    end loop;
    -- tenedor «Al día»
    if vivo and ((j ->> 'fase') = any (array['Planificación', 'Ejecución', 'Transición']) or ((j ->> 'fase') = 'Cierre' and j ->> 'estado' = 'En curso')) and not es_prop and coalesce(proy -> k -> 'st' ->> 'dia', '') = 'off' then
      dow := extract(dow from hoy)::int;
      tip := case when coalesce((proy -> k ->> 'tope')::boolean, false) then 'Llevas 3 semanas actualizando sin avance real: sube el % de avance o cierra un hito y se enciende.'
                  else 'Actualiza el proyecto esta semana (avance, logros o próximos pasos).' end;
      arr := arr || jsonb_build_object('k', k || ':dia', 'u', case when dow >= 5 or dow = 0 then 0 else 1 end, 'tipo', 'Tenedor «Al día»', 't', 'Registra la actualización semanal', 'por', tip, 'prot', 'Al día',
        'btn', 'Actualizar', 'act', 'wk', 'd', jsonb_build_object('id', k), 'f', hd);
    end if;
    -- riesgos abiertos
    for x in select r from jsonb_array_elements(coalesce(ctx -> 'rsk' -> k, '[]'::jsonb)) r order by r ->> 'id' loop
      ex := coalesce((calc -> 'riesgos' -> (x ->> 'id') ->> 'expo')::numeric, 0); nv := calc -> 'riesgos' -> (x ->> 'id') -> 'nivel';
      if coalesce((x ->> '_crit')::boolean, false) and trim(coalesce(x ->> 'mit', '')) = '' then
        arr := arr || jsonb_build_object('k', k || ':rm' || (x ->> 'id'), 'u', 0, 'tipo', 'Riesgo crítico', 't', 'Define la mitigación de «' || (x ->> 'desc') || '»',
          'por', 'Crítico (' || ex || ') sin plan de mitigación: el indicador de Riesgos queda en rojo y se bloquean compuertas.', 'prot', 'Riesgos', 'btn', 'Editar riesgo', 'act', 'edit',
          'd', jsonb_build_object('t', 'risk', 'id', x ->> 'id'), 'f', hd);
      elsif coalesce(x ->> 'fRev', '') <> '' and x ->> 'fRev' < hd then
        arr := arr || jsonb_build_object('k', k || ':rv' || (x ->> 'id'), 'u', 0, 'tipo', 'Riesgo', 't', 'Revisa el riesgo «' || (x ->> 'desc') || '»',
          'por', 'La revisión venció el ' || public.apih_fzd(x ->> 'fRev', hoy) || '. Mientras no se revise, el indicador de Riesgos queda en rojo.', 'prot', 'Riesgos', 'btn', 'Editar riesgo', 'act', 'edit',
          'd', jsonb_build_object('t', 'risk', 'id', x ->> 'id'), 'f', x ->> 'fRev');
      elsif coalesce(x ->> 'fRev', '') <> '' and (x ->> 'fRev')::date - hoy <= 7 then
        arr := arr || jsonb_build_object('k', k || ':rs' || (x ->> 'id'), 'u', case when x ->> 'fRev' = hd then 0 else 1 end, 'tipo', 'Riesgo ' || lower(coalesce(nv ->> 'n', '')),
          't', 'Prepara la revisión de «' || (x ->> 'desc') || '» (' || public.apih_fzd(x ->> 'fRev', hoy) || ')',
          'por', coalesce(nv ->> 'n', '') || ' (' || ex || ')' || case when trim(coalesce(x ->> 'mit', '')) <> '' then '. Mitigación: ' || public.apih_cut(x ->> 'mit', 90) else '.' end,
          'prot', 'Riesgos', 'btn', 'Abrir riesgo', 'act', 'sel', 'd', jsonb_build_object('t', 'risk', 'id', x ->> 'id'), 'f', x ->> 'fRev');
      end if;
    end loop;
    -- compromisos por vencer
    for x in select c from jsonb_array_elements(coalesce(ctx -> 'cmp' -> k, '[]'::jsonb)) c
              where coalesce(c ->> 'estado', '') not in ('Cumplido', 'Cancelado') and coalesce(c ->> 'limite', '') <> '' and (c ->> 'limite')::date - hoy <= 7 order by c ->> 'id' loop
      arr := arr || jsonb_build_object('k', k || ':c' || (x ->> 'id'), 'u', case when x ->> 'limite' <= hd then 0 else 1 end, 'tipo', 'Compromiso',
        't', case when x ->> 'limite' < hd then 'Cumple el compromiso vencido «' else 'Cumple «' end || public.apih_cut(coalesce(nullif(x ->> 'texto', ''), nullif(x ->> 'titulo', ''), 'compromiso'), 70) || '»',
        'por', case when x ->> 'limite' < hd then 'Venció el ' else 'Vence el ' end || public.apih_fzd(x ->> 'limite', hoy) || case when coalesce(x ->> 'resp', '') <> '' then ' · ' || (x ->> 'resp') else '' end || '.',
        'prot', 'Compromisos', 'btn', 'Ver compromisos', 'act', 'go', 'd', jsonb_build_object('v', 'compromisos'), 'f', x ->> 'limite');
    end loop;
    -- compuerta de la fase
    ff := public.apih_fases(es_prop); ix := array_position(ff, j ->> 'fase');
    if ix is not null and ix < cardinality(ff) then
      nx := ff[ix + 1]; sig := coalesce(calc -> 'ini' -> k -> 'sig', '[]'::jsonb);
      select jsonb_agg(g) into falta from jsonb_array_elements(sig) g where not coalesce((g ->> 'ok')::boolean, false);
      if falta is null then
        arr := arr || jsonb_build_object('k', k || ':adv', 'u', 0, 'tipo', 'Compuerta', 't', 'Avanza a ' || nx, 'por', 'Se cumplen todas las condiciones de la compuerta.', 'prot', 'Compuerta', 'btn', 'Avanzar', 'act', 'advance',
          'd', jsonb_build_object('id', k), 'f', hd, 'nr', jsonb_build_object('fase', j ->> 'fase'));
      else
        select v ->> 'fin' into vfin from jsonb_array_elements(coalesce(calc -> 'ini' -> k -> 'ventanas', '[]'::jsonb)) v where v ->> 'fase' = j ->> 'fase' limit 1;
        cerca := coalesce(vfin, '') <> '' and vfin::date - hoy <= 7;
        kk := 0;
        for x in select g from jsonb_array_elements(falta) g where (g ->> 't') !~ '^Hitos de la fase' loop
          arr := arr || jsonb_build_object('k', k || ':g' || kk, 'u', case when cerca then 1 else 2 end, 'tipo', 'Compuerta',
            't', 'Para pasar a ' || nx || ': ' || lower(left(x ->> 't', 1)) || substr(x ->> 't', 2),
            'por', 'Condición pendiente de la compuerta' || case when coalesce(vfin, '') <> '' then '; la fase ' || (j ->> 'fase') || ' cierra el ' || public.apih_fzd(vfin, hoy) else '' end || '.',
            'prot', 'Compuerta', 'btn', case when es_prop then 'Editar propuesta' else 'Editar proyecto' end, 'act', 'edit', 'd', jsonb_build_object('t', 'ini', 'id', k), 'f', hd,
            'nr', jsonb_build_object('fase', j ->> 'fase'));
          kk := kk + 1;
        end loop;
      end if;
    end if;
    out := out || jsonb_build_object(k, coalesce((select jsonb_agg(a order by (a ->> 'u'), (a ->> 'f')) from jsonb_array_elements(arr) a), '[]'::jsonb));
  end loop;
  return out;
end $function$;

CREATE OR REPLACE FUNCTION public.apih_personas_dir()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ with hoy as materialized (select public.apih_hoy() d),
 reg as materialized (select r.lista, r.id, substr(r.datos, 4)::jsonb j from public.registros_v r
                       where r.lista in ('APIH_Proyectos', 'APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones', 'APIH_Comites') and left(substr(r.datos, 4), 1) = '{'),
 ini as materialized (select id, j from reg where lista = 'APIH_Proyectos'),
 sb as materialized (select id from ini where j ->> 'estado' = 'Stand By'),
 nm(txt, kind, ref, rol) as (
   select j ->> 'lider', 'lider', id, case when j ->> 'tipo' = 'Propuesta' then 'Líder de propuesta' else 'Líder de proyecto' end from ini where id not in (select id from sb)
   union all select j ->> 'sponsor', 'sponsor', id, 'Sponsor' from ini where id not in (select id from sb)
   union all select j ->> 'negocio', 'negocio', id, 'Negocio' from ini where id not in (select id from sb)),
 pn as (select trim(n) n, kind, ref, rol from nm, regexp_split_to_table(coalesce(txt, ''), '\s+-\s+|,') n where trim(n) <> ''),
 vivo as (select id from ini where id not in (select id from sb)
            and j ->> 'estado' <> all (case when j ->> 'tipo' = 'Propuesta' then array['Aprobada', 'Rechazada', 'Retirada'] else array['Finalizado', 'Cancelado'] end)),
 ev(n, rol, area, cargo, acceso, lidera, hitos, hatr, riesgos, decis, acc) as materialized (
   select coalesce(nullif(p.nombre, ''), p.email), null, a, p.cargo, p.app_rol, 0, 0, 0, 0, 0, 0
     from public.perfiles p left join lateral regexp_split_to_table(coalesce(array_to_string(p.areas, ','), ''), ',') a on true where p.activo
   union all select pn.n, pn.rol, null, null, null, case when pn.kind = 'lider' and pn.rol = 'Líder de proyecto' and pn.ref in (select id from vivo) then 1 else 0 end, 0, 0, 0, 0, 0 from pn
   union all select pn.n, null, trim(a), null, null, 0, 0, 0, 0, 0, 0
     from pn join ini on ini.id = pn.ref, regexp_split_to_table(coalesce(ini.j ->> 'area', ''), ',') a where pn.kind = 'lider'
   union all select pn.n, null, trim(split_part(coalesce(ini.j ->> 'area', ''), ',', 1)), null, null, 0, 0, 0, 0, 0, 0
     from pn join ini on ini.id = pn.ref where pn.kind = 'sponsor'
   union all select h ->> 'resp', 'Responsable de hito', null, null, null, 0, case when coalesce((h ->> 'completado')::boolean, false) then 0 else 1 end,
          case when not coalesce((h ->> 'completado')::boolean, false) and h ->> 'fecha' < (select d::text from hoy) then 1 else 0 end, 0, 0, 0
     from (select j h from reg where lista = 'APIH_Hitos') q
    where coalesce(h ->> 'resp', '') <> '' and (h ->> 'ini') not in (select id from sb)
   union all select h ->> 'dueno', 'Dueño de riesgo', null, null, null, 0, 0, 0, case when coalesce(h ->> 'estado', '') <> 'Cerrado' then 1 else 0 end, 0, 0
     from (select j h from reg where lista = 'APIH_Riesgos') q
    where coalesce(h ->> 'dueno', '') <> '' and (h ->> 'ini') not in (select id from sb)
   union all select h ->> 'solicita', 'Solicita decisiones', null, null, null, 0, 0, 0, 0, case when h ->> 'estado' = 'Pendiente' then 1 else 0 end, 0
     from (select j h from reg where lista = 'APIH_Decisiones') q
    where coalesce(h ->> 'solicita', '') <> '' and (h ->> 'ini') not in (select id from sb)
   union all select x ->> 'n', 'Comité', null, x ->> 'rol', null, 0, 0, 0, 0, 0, 0
     from (select j c from reg where lista = 'APIH_Comites') q,
          jsonb_array_elements(coalesce(c -> 'participantes', '[]'::jsonb)) x where coalesce(x ->> 'n', '') <> ''
   union all select a ->> 'resp', null, null, null, null, 0, 0, 0, 0, 0, case when a ->> 'estado' in ('Abierta', 'Abierto') then 1 else 0 end
     from (select j c from reg where lista = 'APIH_Comites') q,
          jsonb_array_elements(coalesce(c -> 'acciones', '[]'::jsonb) || coalesce(c -> 'compromisos', '[]'::jsonb)) a where coalesce(a ->> 'resp', '') <> ''),
 rc as materialized (select n, rol, count(*) k from ev where rol is not null group by n, rol)
 select coalesce(jsonb_agg(jsonb_build_object('n', g.n, 'cargo', g.cargo, 'acceso', g.acceso,
          'areas', coalesce(ar.a, '[]'::jsonb), 'roles', coalesce(rr.r, '{}'::jsonb),
          'lidera', g.lidera, 'hitos', g.hitos, 'hitosAtr', g.hatr, 'riesgos', g.riesgos, 'decis', g.decis, 'acc', g.acc) order by g.n), '[]'::jsonb)
   from (select e.n, coalesce(max(nullif(e.cargo, '')) filter (where e.rol is null), max(nullif(e.cargo, ''))) cargo, coalesce(max(e.acceso), '') acceso,
                sum(e.lidera) lidera, sum(e.hitos) hitos, sum(e.hatr) hatr, sum(e.riesgos) riesgos, sum(e.decis) decis, sum(e.acc) acc
           from ev e where e.n is not null and e.n <> '' group by e.n) g
   left join (select n, jsonb_agg(a order by a) a from (select distinct n, trim(area) a from ev where coalesce(trim(area), '') <> '') x group by n) ar on ar.n = g.n
   left join (select n, jsonb_object_agg(rol, k) r from rc group by n) rr on rr.n = g.n $function$;

CREATE OR REPLACE FUNCTION public.apih_plan_cambio_fase(p_id text, p_to text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; p jsonb; fs text[] := public.apih_fases(false); n int := cardinality(fs); c int; x int; k int; f text; v jsonb; old jsonb := '{}'::jsonb; nu jsonb := '{}'::jsonb;
  h date := public.apih_hoy(); delta int; fin_ date; cur date; dur int; sf jsonb; w jsonb; a date; b date; subs jsonb := '[]'::jsonb; t jsonb; err text; r0i text; r0f text; r1i text; r1f text; el jsonb;
begin
  select lista, substr(datos, 4)::jsonb j into r from public.registros_v where lista = 'APIH_Proyectos' and id = p_id and left(substr(datos, 4), 1) = '{';
  if not found then return null; end if;
  p := r.j;
  if p ->> 'estado' = any (array['Finalizado', 'Cancelado']) then return null; end if;
  c := array_position(fs, p ->> 'fase'); x := array_position(fs, p_to);
  if c is null or x is null or x <= c then return null; end if;
  v := public.apih_ventanas(p, p_id, false);
  for el in select * from jsonb_array_elements(v) loop
    if el ->> 'ini' is null or el ->> 'fin' is null then return null; end if;
    old := old || jsonb_build_object(el ->> 'fase', jsonb_build_object('ini', el ->> 'ini', 'fin', el ->> 'fin'));
  end loop;
  delta := h - (old -> p_to ->> 'ini')::date;
  for k in 1..(c - 1) loop f := fs[k]; nu := nu || jsonb_build_object(f, old -> f); end loop;
  fin_ := h - 1;
  for k in reverse (x - 1)..c loop
    f := fs[k];
    if k = c then nu := nu || jsonb_build_object(f, jsonb_build_object('ini', old -> f ->> 'ini', 'fin', fin_::text));
    else nu := nu || jsonb_build_object(f, jsonb_build_object('ini', fin_::text, 'fin', fin_::text)); fin_ := fin_ - 1; end if;
  end loop;
  cur := h;
  for k in x..n loop
    f := fs[k]; dur := (old -> f ->> 'fin')::date - (old -> f ->> 'ini')::date;
    nu := nu || jsonb_build_object(f, jsonb_build_object('ini', cur::text, 'fin', (cur + dur)::text)); cur := cur + dur + 1;
  end loop;
  t := p;
  for sf in select * from jsonb_array_elements(coalesce(case when jsonb_typeof(p -> 'subfases') = 'array' then p -> 'subfases' end, '[]'::jsonb)) loop
    k := array_position(fs, sf ->> 'fase'); w := nu -> (sf ->> 'fase');
    continue when k is null or k < c or w is null;
    a := (sf ->> 'inicio')::date; b := (sf ->> 'fin')::date;
    if k >= x then a := a + delta; b := b + delta; end if;
    if a < (w ->> 'ini')::date then a := (w ->> 'ini')::date; end if;
    if a > (w ->> 'fin')::date then a := (w ->> 'fin')::date; end if;
    if b > (w ->> 'fin')::date then b := (w ->> 'fin')::date; end if;
    if b < a then b := a; end if;
    if a::text <> (sf ->> 'inicio') or b::text <> (sf ->> 'fin') then subs := subs || jsonb_build_array(jsonb_build_object('id', sf ->> 'id', 'inicio', a::text, 'fin', b::text, 'nombre', sf ->> 'nombre')); end if;
  end loop;
  t := jsonb_set(t, '{subfases}', (select coalesce(jsonb_agg(case when m.s is null then s0 else s0 || jsonb_build_object('inicio', m.s ->> 'inicio', 'fin', m.s ->> 'fin') end), '[]'::jsonb)
         from jsonb_array_elements(coalesce(case when jsonb_typeof(p -> 'subfases') = 'array' then p -> 'subfases' end, '[]'::jsonb)) s0
         left join lateral (select s from jsonb_array_elements(subs) s where s ->> 'id' = s0 ->> 'id' limit 1) m on true));
  err := public.apih_fases_error(t, nu);
  r0i := old -> fs[1] ->> 'ini'; r0f := old -> fs[n] ->> 'fin'; r1i := nu -> fs[1] ->> 'ini'; r1f := nu -> fs[n] ->> 'fin';
  return jsonb_build_object('fases', nu, 'subs', subs, 'error', nullif(err, ''), 'hoy', h::text, 'ayer', (h - 1)::text, 'delta', delta, 'faseActual', p ->> 'fase', 'destino', p_to,
    'inicioDestinoPlan', old -> p_to ->> 'ini', 'saltadas', (x - c) > 1, 'sigueFase', x < n,
    'rango0', jsonb_build_object('ini', r0i, 'fin', r0f), 'rango1', jsonb_build_object('ini', r1i, 'fin', r1f),
    'resumen', p_to || ' empieza ' || to_char(h, 'DD-MM-YYYY') || case when delta <> 0 then ' (' || case when delta > 0 then '+' else '' end || delta || ' d)' else '' end
               || '; fin ' || to_char(r0f::date, 'DD-MM-YYYY') || ' → ' || to_char(r1f::date, 'DD-MM-YYYY'));
end $function$;

CREATE OR REPLACE FUNCTION public.apih_reabrir(p_id text, p_nota text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := (now() at time zone 'America/Santiago')::date;
  per public.perfiles; ir public.registros; i jsonb; prev text; es_prop boolean; nota text := btrim(coalesce(p_nota, ''));
begin
  select * into per from public.perfiles where email = public.apih_email() and activo;
  if per.email is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  if nota = '' then raise exception 'APIH: indica el motivo de la reapertura' using errcode = '22023', hint = 'nota'; end if;
  select * into ir from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = p_id for update;
  if not found then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002', hint = 'ini'; end if;
  i := substr(ir.datos, 4)::jsonb; prev := i ->> 'estado'; es_prop := ir.lista = 'APIH_Propuestas';
  if es_prop and prev not in ('Rechazada', 'Retirada') then raise exception 'APIH: solo se reabren propuestas Rechazadas o Retiradas (estado: %)', prev using errcode = '22023'; end if;
  if not es_prop and prev not in ('Finalizado', 'Cancelado') then raise exception 'APIH: solo se reabren proyectos cerrados (estado: %)', prev using errcode = '22023'; end if;
  if not es_prop and per.rol <> 'admin' then raise exception 'APIH: solo Administra puede reabrir un proyecto cerrado' using errcode = '42501'; end if;
  if not public.apih_edita_area(ir.area) then raise exception 'APIH: sin permiso sobre el área de la iniciativa' using errcode = '42501'; end if;

  perform set_config('apih.interno', 'on', true);
  i := i || jsonb_build_object('estado', case when es_prop then 'Vigente' else 'En curso' end, 'estadoMotivo', '', 'estadoRev', null, 'actualizada', hoy::text);
  if not es_prop then i := public.apih_avance_fila(i || jsonb_build_object('finReal', null), ir.id, hoy); end if;
  update public.registros set datos = 'p1.' || i::text where lista = ir.lista and id = ir.id;
  perform public.apih_bitacora(p_id, 'Cambio', case when es_prop then 'Propuesta reabierta' else 'Proyecto reabierto' end || ' (era ' || prev || '): ' || nota);
  perform set_config('apih.interno', 'off', true);
  return jsonb_build_object('estado', i ->> 'estado');
end $function$;

CREATE OR REPLACE FUNCTION public.apih_resolver_decision(p_id text, p_estado text, p_resolucion text DEFAULT ''::text, p_fecha date DEFAULT NULL::date, p_aplicar boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := (now() at time zone 'America/Santiago')::date;
  per public.perfiles; r public.registros; x jsonb; ir public.registros; i jsonb; tg_lista text;
  aplicada boolean := false; aviso text; nuevo text; mot text; es_prop boolean; hecho boolean; lim date; res text := btrim(coalesce(p_resolucion, ''));
begin
  select * into per from public.perfiles where email = public.apih_email() and activo;
  if per.email is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  if not (per.rol = 'admin' or (per.rol = 'editor' and per.gobierna)) then raise exception 'APIH: solo Administra o Responsable con gobierno resuelven decisiones' using errcode = '42501'; end if;
  if p_estado not in ('Aprobada', 'Rechazada', 'Diferida') then raise exception 'APIH: resultado inválido (%)', p_estado using errcode = '22023'; end if;

  select * into r from public.registros where lista = 'APIH_Decisiones' and id = p_id for update;
  if not found then raise exception 'APIH: la decisión % no existe', p_id using errcode = 'P0002'; end if;
  if not public.apih_edita_area(r.area) then raise exception 'APIH: sin permiso sobre el área de la decisión' using errcode = '42501'; end if;
  x := substr(r.datos, 4)::jsonb;
  if coalesce(x ->> 'estado', '') <> 'Pendiente' then raise exception 'APIH: la decisión no está Pendiente (estado: %)', coalesce(x ->> 'estado', '—') using errcode = '22023'; end if;
  perform set_config('apih.interno', 'on', true);

  if p_estado = 'Diferida' then
    lim := case when nullif(x ->> 'limite', '') is not null and (x ->> 'limite')::date > hoy then (x ->> 'limite')::date else hoy end + 14;
    x := x || jsonb_build_object('limite', lim::text, 'resolucion', res);
    update public.registros set datos = 'p1.' || x::text where lista = 'APIH_Decisiones' and id = p_id;
    perform public.apih_bitacora(x ->> 'ini', 'Decisión', 'Decisión diferida: ' || coalesce(x ->> 'titulo', ''), 'Nueva fecha ' || lim::text);
    perform set_config('apih.interno', 'off', true);
    return jsonb_build_object('estado', 'Diferida', 'aplicada', false, 'limite', lim::text);
  end if;

  x := x || jsonb_build_object('estado', p_estado, 'resolucion', res, 'fResol', coalesce(p_fecha, hoy)::text, 'aplicada', false);
  update public.registros set datos = 'p1.' || x::text where lista = 'APIH_Decisiones' and id = p_id;

  if p_estado = 'Aprobada' and p_aplicar and coalesce(x ->> 'ini', '') <> '' then
    select * into ir from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = x ->> 'ini' for update;
    if found then
      i := substr(ir.datos, 4)::jsonb; es_prop := ir.lista = 'APIH_Propuestas';
      hecho := (es_prop and (i ->> 'estado') in ('Aprobada', 'Rechazada', 'Retirada')) or (not es_prop and (i ->> 'estado') in ('Finalizado', 'Cancelado'));
      mot := coalesce(nullif(res, ''), 'Decisión de comité ' || coalesce(x ->> 'comite', ''));
      if not public.apih_edita_area(ir.area) then raise exception 'APIH: sin permiso sobre el área de la iniciativa' using errcode = '42501'; end if;

      if (x ->> 'tipo') = 'Iniciar' and es_prop and not hecho then
        begin
          nuevo := public.apih_aprobar_propuesta(ir.id, mot, false);     -- hace sus propias compuertas; si falta algo, la decisión queda resuelta sin efecto
          aplicada := true;
        exception when others then
          aviso := 'No se crea el proyecto. ' || regexp_replace(sqlerrm, '^APIH:\s*', '');
        end;
        perform set_config('apih.interno', 'on', true);
        select substr(datos, 4)::jsonb into i from public.registros where lista = ir.lista and id = ir.id;
      elsif (x ->> 'tipo') = 'Acelerar' and not es_prop then
        i := i || jsonb_build_object('prioridad', 'Alta');
        if (i ->> 'estado') = 'Pausado' then i := i || jsonb_build_object('estado', 'En curso', 'estadoMotivo', '', 'estadoRev', null); end if;
        aplicada := true;
      elsif (x ->> 'tipo') = 'Pausar' and not hecho then
        i := i || jsonb_build_object('estado', case when es_prop then 'En espera' else 'Pausado' end, 'estadoMotivo', mot, 'estadoRev', (hoy + 30)::text);
        aplicada := true;
      elsif (x ->> 'tipo') = 'Cancelar' and not hecho then
        i := i || jsonb_build_object('estado', case when es_prop then 'Rechazada' else 'Cancelado' end, 'estadoMotivo', mot, 'estadoRev', null);
        aplicada := true;
      elsif (x ->> 'tipo') in ('Pausar', 'Cancelar') and hecho then
        aviso := 'El proyecto ya está cerrado: no se aplica el efecto';
      end if;
      i := i || jsonb_build_object('actualizada', hoy::text);
      update public.registros set datos = 'p1.' || i::text where lista = ir.lista and id = ir.id;
    end if;
  end if;

  if aplicada then
    x := x || jsonb_build_object('aplicada', true);
    update public.registros set datos = 'p1.' || x::text where lista = 'APIH_Decisiones' and id = p_id;
  end if;
  perform public.apih_bitacora(x ->> 'ini', 'Decisión', (x ->> 'tipo') || ' · ' || p_estado || ': ' || coalesce(x ->> 'titulo', '') || case when res <> '' then ' — ' || res else '' end,
                               case when aplicada then 'Efecto aplicado' else null end);
  perform set_config('apih.interno', 'off', true);
  return jsonb_strip_nulls(jsonb_build_object('estado', p_estado, 'aplicada', aplicada, 'proyecto', nuevo, 'aviso', aviso));
end $function$;

CREATE OR REPLACE FUNCTION public.apih_trabajo()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare hoy date := public.apih_hoy(); calc jsonb; per public.perfiles; me text; r record; h record; x jsonb; ci jsonb; out jsonb; sen jsonb := '{}'::jsonb; items jsonb := '[]'::jsonb;
  dv numeric; ven jsonb; rk jsonb; pres numeric; gas numeric; gp int; av int; umb numeric; dsu numeric; f text; j jsonb; ini jsonb := '{}'::jsonb;
begin
  if public.apih_rol() is null then return jsonb_build_object('senales', '{}'::jsonb, 'trabajo', '[]'::jsonb); end if;
  calc := public.apih_calculos_base();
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
    select coalesce(jsonb_agg(q.h order by q.h ->> 'fecha'), '[]'::jsonb) into ven from (select substr(datos, 4)::jsonb h from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') q
      where q.h ->> 'ini' = r.id and coalesce((q.h ->> 'completado')::boolean, false) = false and coalesce(q.h ->> 'fecha', '') <> '' and (q.h ->> 'fecha') < hoy::text;
    if jsonb_array_length(ven) > 0 then
      out := out || jsonb_build_object('bad', true, 't', jsonb_array_length(ven) || case when jsonb_array_length(ven) = 1 then ' hito vencido:' else ' hitos vencidos:' end,
        'd', (select string_agg((v ->> 'nombre') || ' (' || (hoy - (v ->> 'fecha')::date) || ' d)', ', ' order by n) from jsonb_array_elements(ven) with ordinality e(v, n) where n <= 2)
             || case when jsonb_array_length(ven) > 2 then ' y ' || (jsonb_array_length(ven) - 2) || ' más.' else '.' end);
    end if;
    select coalesce(jsonb_agg(q.x order by q.id), '[]'::jsonb) into rk from (select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{') q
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

CREATE OR REPLACE FUNCTION public.apih_transicion(p_id text, p_fase text DEFAULT NULL::text, p_estado text DEFAULT NULL::text, p_motivo text DEFAULT ''::text, p_rev date DEFAULT NULL::date, p_forzar boolean DEFAULT false, p_nota text DEFAULT ''::text, p_reprogramar boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := (now() at time zone 'America/Santiago')::date;
  per public.perfiles; ir public.registros; i jsonb; es_prop boolean; fs text[]; ult text; prev_f text; prev_e text; hasta text; faltan text[] := '{}';
  motivo text := btrim(coalesce(p_motivo, '')); nota text := btrim(coalesce(p_nota, '')); forz text := ''; permitidos text[]; final_ text[]; necesita_mot boolean; necesita_rev boolean;
  hs jsonb; txt text; pl jsonb; sfs jsonb;
begin
  select * into per from public.perfiles where email = public.apih_email() and activo;
  if per.email is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  if (p_fase is null) = (p_estado is null) then raise exception 'APIH: indica la fase o el estado (uno solo)' using errcode = '22023'; end if;
  select * into ir from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = p_id and left(substr(datos, 4), 1) = '{' for update;
  if not found then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002', hint = 'ini'; end if;
  if not public.apih_edita_area(ir.area) then raise exception 'APIH: sin permiso sobre el área de la iniciativa' using errcode = '42501'; end if;
  i := substr(ir.datos, 4)::jsonb; es_prop := ir.lista = 'APIH_Propuestas'; prev_e := i ->> 'estado'; prev_f := i ->> 'fase';
  fs := public.apih_fases(es_prop); ult := fs[cardinality(fs)];
  final_ := case when es_prop then array['Aprobada', 'Rechazada', 'Retirada'] else array['Finalizado', 'Cancelado'] end;
  if prev_e = any(final_) then raise exception 'APIH: la % está en estado final (%); para retomarla usa «Reabrir»', case when es_prop then 'propuesta' else 'proyecto' end, prev_e using errcode = '22023'; end if;

  if p_fase is not null then
    if prev_e = 'Stand By' then raise exception 'APIH: está en Stand By; reactívala antes de cambiar de fase' using errcode = '22023', hint = 'estado'; end if;
    if not (p_fase = any(fs)) then raise exception 'APIH: fase inválida (%)', p_fase using errcode = '22023', hint = 'fase'; end if;
    if p_fase = prev_f then raise exception 'APIH: ya está en la fase %', p_fase using errcode = '22023', hint = 'fase'; end if;
    hasta := p_fase;
  else
    permitidos := case when es_prop then array['Vigente', 'En espera', 'Stand By', 'Rechazada', 'Retirada'] else array['En curso', 'Pausado', 'Stand By', 'Cancelado', 'Finalizado'] end;
    if p_estado = 'Aprobada' then raise exception 'APIH: para aprobar una propuesta usa «Aprobar y crear proyecto»' using errcode = '22023', hint = 'estado'; end if;
    if not (p_estado = any(permitidos)) then raise exception 'APIH: estado inválido para % (%)', case when es_prop then 'una propuesta' else 'un proyecto' end, p_estado using errcode = '22023', hint = 'estado'; end if;
    if p_estado = prev_e then raise exception 'APIH: ya está en el estado %', p_estado using errcode = '22023', hint = 'estado'; end if;
    necesita_mot := p_estado = any(array['En espera', 'Pausado', 'Stand By', 'Rechazada', 'Retirada', 'Cancelado']);
    necesita_rev := p_estado = any(array['En espera', 'Pausado']);
    if necesita_mot and motivo = '' then raise exception 'APIH: indica el motivo del estado %', p_estado using errcode = '22023', hint = 'motivo'; end if;
    if necesita_rev and p_rev is null then raise exception 'APIH: indica la fecha de revisión' using errcode = '22023', hint = 'rev'; end if;
    if p_estado = 'Finalizado' then
      if prev_f <> ult then raise exception 'APIH: un proyecto se finaliza desde su última fase (%)', ult using errcode = '22023', hint = 'estado'; end if;
      hasta := 'Cierre';
    end if;
  end if;

  if hasta is not null then
    faltan := public.apih_faltan_transicion(p_id, hasta);
    if cardinality(faltan) > 0 then
      if not (p_forzar and per.rol = 'admin') then raise exception 'APIH: compuertas incumplidas: %', array_to_string(faltan, ', ') using errcode = '22023'; end if;
      if nota = '' then raise exception 'APIH: indica el motivo del cambio forzado' using errcode = '22023', hint = 'nota'; end if;
      forz := ' (forzado: ' || nota || '; faltaba: ' || array_to_string(faltan, ', ') || ')';
    end if;
  end if;

  perform set_config('apih.interno', 'on', true);
  if p_fase is not null then
    if p_reprogramar then
      -- reprogramar el plan desde hoy: el cálculo es el mismo que muestra apih_plan_cambio_fase (aquí se evalúa con la fase aún sin cambiar)
      pl := public.apih_plan_cambio_fase(p_id, p_fase);
      if pl is null then raise exception 'APIH: el plan no se puede reprogramar en este cambio de fase' using errcode = '22023', hint = 'reprogramar'; end if;
      if pl ->> 'error' is not null then raise exception 'APIH: no se puede reprogramar el plan: %', pl ->> 'error' using errcode = '22023', hint = 'reprogramar'; end if;
      sfs := (select coalesce(jsonb_agg(case when m.s is null then x else x || jsonb_build_object('inicio', m.s ->> 'inicio', 'fin', m.s ->> 'fin') end order by o), '[]'::jsonb)
                from jsonb_array_elements(coalesce(case when jsonb_typeof(i -> 'subfases') = 'array' then i -> 'subfases' end, '[]'::jsonb)) with ordinality t(x, o)
                left join lateral (select s from jsonb_array_elements(pl -> 'subs') s where s ->> 'id' = x ->> 'id' limit 1) m on true);
      i := i || jsonb_build_object('fasesFechas', pl -> 'fases', 'subfases', sfs,
             'inicioPlan', (select min(v ->> 'ini') from jsonb_each(pl -> 'fases') e(k2, v)), 'finPlan', (select max(v ->> 'fin') from jsonb_each(pl -> 'fases') e(k2, v)));
      perform public.apih_bitacora(p_id, 'Cambio', 'Plan reprogramado al cambiar de fase: ' || (pl ->> 'resumen'));
    end if;
    i := i || jsonb_build_object('fase', p_fase, 'faseDesde', hoy::text, 'actualizada', hoy::text);
    if not es_prop and p_fase = 'Ejecución' then
      if coalesce(i ->> 'inicioReal', '') = '' then i := i || jsonb_build_object('inicioReal', hoy::text); end if;
      if (i -> 'base') is null or jsonb_typeof(i -> 'base') = 'null' then
        if coalesce(i ->> 'inicioPlan', '') <> '' and coalesce(i ->> 'finPlan', '') <> '' then
          select coalesce(jsonb_agg(jsonb_build_object('id', x ->> 'id', 'nombre', x ->> 'nombre', 'fecha', x ->> 'fecha')), '[]'::jsonb) into hs
            from (select substr(datos, 4)::jsonb x from public.registros where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'ini' = p_id order by id) q;
          i := i || jsonb_build_object('base', jsonb_build_object('fecha', hoy::text, 'inicio', i ->> 'inicioPlan', 'fin', i ->> 'finPlan',
                 'pres', case when public.apih_ve_montos() then coalesce((i ->> 'presupuesto')::numeric, 0) else 0 end, 'por', coalesce(per.nombre, per.email), 'hitos', hs));
          perform public.apih_bitacora(p_id, 'Cambio', 'Línea base congelada · fin ' || (i ->> 'finPlan') || ' · ' || jsonb_array_length(hs) || ' hitos');
        end if;
      end if;
    end if;
    if not es_prop then i := public.apih_avance_fila(i, p_id, hoy); end if;
    perform public.apih_bitacora(p_id, 'Cambio', 'Cambio de fase: ' || prev_f || ' → ' || p_fase || forz);
  else
    i := i || jsonb_build_object('estado', p_estado, 'estadoMotivo', case when necesita_mot then motivo else '' end, 'estadoRev', case when necesita_rev then p_rev::text else null end, 'actualizada', hoy::text);
    if p_estado = 'Finalizado' then i := i || jsonb_build_object('finReal', hoy::text); end if;
    if not es_prop then i := public.apih_avance_fila(i, p_id, hoy); end if;
    perform public.apih_bitacora(p_id, 'Cambio', 'Estado: ' || prev_e || ' → ' || p_estado || case when motivo <> '' then ' — ' || motivo else '' end || forz);
  end if;
  update public.registros set datos = 'p1.' || i::text where lista = ir.lista and id = ir.id;
  perform set_config('apih.interno', 'off', true);
  return jsonb_build_object('fase', i ->> 'fase', 'estado', i ->> 'estado', 'avance', i -> 'avance');
end $function$;

CREATE OR REPLACE FUNCTION public.apih_validar(p_lista text, p_id text, j jsonb)
 RETURNS void
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
declare k text; v text; n numeric;
begin
  if p_lista not like 'APIH\_%' or p_lista in ('APIH_Config', 'APIH_Roles', 'APIH_Claves') then return; end if;
  if j ? 'id' and (j ->> 'id') is distinct from p_id then raise exception 'APIH: el id del contenido (%) no coincide con el registro (%)', j ->> 'id', p_id using errcode = '22023', hint = 'id'; end if;
  foreach k in array array['inicioPlan','finPlan','finEst','inicioReal','finReal','fecha','fechaReal','limite','fResol','fDec','creada','actualizada','estadoRev','fIdent'] loop
    v := j ->> k;
    if v is not null and v <> '' then
      if jsonb_typeof(j -> k) <> 'string' or v !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'APIH: % debe ser una fecha AAAA-MM-DD', k using errcode = '22023', hint = k; end if;
      begin perform v::date; exception when others then raise exception 'APIH: % no es una fecha válida (%)', k, v using errcode = '22023', hint = k; end;
    end if;
  end loop;
  if p_lista = 'APIH_Proyectos' and coalesce(j ->> 'estado', 'En curso') not in ('En curso','Pausado','Stand By','Finalizado','Completado','Cancelado') then
    raise exception 'APIH: estado de proyecto inválido (%)', j ->> 'estado' using errcode = '22023', hint = 'estado'; end if;
  if p_lista = 'APIH_Propuestas' and coalesce(j ->> 'estado', 'Vigente') not in ('Vigente','En espera','Stand By','Aprobada','Rechazada','Retirada') then
    raise exception 'APIH: estado de propuesta inválido (%)', j ->> 'estado' using errcode = '22023', hint = 'estado'; end if;
  if p_lista in ('APIH_Proyectos', 'APIH_Propuestas') then
    if coalesce(j ->> 'rag', 'Verde') not in ('Verde','Ámbar','Rojo') then raise exception 'APIH: RAG inválido (%)', j ->> 'rag' using errcode = '22023', hint = 'rag'; end if;
    if coalesce(nullif(j ->> 'prioridad', ''), 'Media') not in ('Alta','Media','Baja') then raise exception 'APIH: prioridad inválida (%)', j ->> 'prioridad' using errcode = '22023', hint = 'prioridad'; end if;
  end if;
  if p_lista = 'APIH_Decisiones' then
    if coalesce(j ->> 'tipo', 'Mantener') not in ('Iniciar','Acelerar','Mantener','Pausar','Cancelar') then raise exception 'APIH: tipo de decisión inválido (%)', j ->> 'tipo' using errcode = '22023', hint = 'tipo'; end if;
    if coalesce(j ->> 'estado', 'Pendiente') not in ('Pendiente','Aprobada','Rechazada','Diferida') then raise exception 'APIH: estado de decisión inválido (%)', j ->> 'estado' using errcode = '22023', hint = 'estado'; end if;
  end if;
  if p_lista = 'APIH_Cambios' and coalesce(j ->> 'estado', 'Solicitado') not in ('Solicitado','Aprobado','Rechazado') then
    raise exception 'APIH: estado de cambio inválido (%)', j ->> 'estado' using errcode = '22023', hint = 'estado'; end if;
  if p_lista = 'APIH_Hitos' then
    if btrim(coalesce(j ->> 'nombre', '')) = '' then raise exception 'APIH: el hito necesita nombre' using errcode = '22023', hint = 'nombre'; end if;
    if j ? 'completado' and jsonb_typeof(j -> 'completado') not in ('boolean', 'null') then raise exception 'APIH: completado debe ser verdadero o falso' using errcode = '22023', hint = 'completado'; end if;
  end if;
  if p_lista = 'APIH_Riesgos' then
    foreach k in array array['prob','imp'] loop
      if j ? k and jsonb_typeof(j -> k) <> 'null' then
        if jsonb_typeof(j -> k) <> 'number' then raise exception 'APIH: % debe ser numérico', k using errcode = '22023', hint = k; end if;
        n := (j ->> k)::numeric; if n < 1 or n > 5 then raise exception 'APIH: % fuera de 1..5', k using errcode = '22023', hint = k; end if;
      end if;
    end loop;
  end if;
end $function$;

CREATE OR REPLACE FUNCTION public.apih_viva(r registros)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
AS $function$ select case when r.lista = 'APIH_Propuestas' then substr(r.datos, 4)::jsonb ->> 'estado' not in ('Aprobada', 'Rechazada', 'Retirada', 'Stand By')
               else substr(r.datos, 4)::jsonb ->> 'estado' not in ('Finalizado', 'Cancelado', 'Stand By') end $function$;

-- Entrada antigua: «Completado» se normaliza antes de validar y escribir (el nombre ordena este disparador antes de apih_fila).
create or replace function public.apih_estado_final_trg() returns trigger language plpgsql set search_path = public as
$$
declare j jsonb;
begin
  begin j := substr(new.datos, 4)::jsonb; exception when others then return new; end;   -- apih_fila rechaza el JSON inválido
  if jsonb_typeof(j) = 'object' and j ->> 'estado' = 'Completado' then new.datos := 'p1.' || jsonb_set(j, '{estado}', '"Finalizado"')::text; end if;
  return new;
end $$;
revoke all on function public.apih_estado_final_trg() from public, anon, authenticated;
drop trigger if exists apih_estado_final on public.registros;
create trigger apih_estado_final before insert or update on public.registros for each row when (new.lista = 'APIH_Proyectos') execute function public.apih_estado_final_trg();

-- Datos existentes
select set_config('apih.interno', 'on', false);
update public.registros set datos = datos
 where lista = 'APIH_Proyectos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'estado' = 'Completado';
select set_config('apih.interno', '', false);
