-- La antigüedad del avance se cuenta desde el último informe semanal (ultimoInforme, que solo pone apih_actualizacion_semanal);
-- sin informes, desde la creación o el inicio real. Editar la ficha no la mueve (como api/src en el Corporativo, V036).
-- Cada función es la versión vigente con solo ese cambio; create or replace conserva sus permisos.

create or replace function public.apih_ref_avance(j jsonb) returns date language sql immutable as
$$ select coalesce(apih_idx.dia(j ->> 'ultimoInforme'), apih_idx.dia(j ->> 'creada'), apih_idx.dia(j ->> 'inicioReal')) $$;
revoke all on function public.apih_ref_avance(jsonb) from public, anon, authenticated;

-- Las escrituras directas (sin comando) no fijan la fecha del informe: se conserva la que había
create or replace function public.apih_informe_guarda() returns trigger language plpgsql security definer set search_path = public as
$$ declare jn jsonb; jo jsonb := '{}'::jsonb;
begin
  if coalesce(current_setting('apih.interno', true), '') = 'on' or auth.jwt() is null or coalesce(auth.jwt() ->> 'role', '') = 'service_role' then return new; end if;
  begin jn := substr(new.datos, 4)::jsonb; if tg_op = 'UPDATE' then jo := substr(old.datos, 4)::jsonb; end if; exception when others then return new; end;
  if jsonb_typeof(jn) = 'object' and (jn -> 'ultimoInforme') is distinct from (jo -> 'ultimoInforme') and jo ? 'ultimoInforme' then
    new.datos := 'p1.' || (jn || jsonb_build_object('ultimoInforme', jo -> 'ultimoInforme'))::text;
  end if;
  return new;
end $$;
revoke all on function public.apih_informe_guarda() from public, anon, authenticated;
drop trigger if exists apih_informe_guarda on public.registros;
create trigger apih_informe_guarda before insert or update on public.registros for each row
  when (new.lista in ('APIH_Proyectos', 'APIH_Propuestas')) execute function public.apih_informe_guarda();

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
    -- campo ausente: se conserva; vacío explícito: borra
    fin_n := case when d ? 'finEst' then public.apih_txt(d, 'finEst') else i0 ->> 'finEst' end;
    if fin_n is not null and fin_n !~ '^\d{4}-\d{2}-\d{2}$' then perform public.apih_err('fecha de fin estimado inválida', 'finEst'); end if;
    if av_n <> av_o then diffs := array_append(diffs, 'Avance ' || round(av_o) || '% → ' || round(av_n) || '%'); end if;
    if rag_n is distinct from (i0 ->> 'rag') then diffs := array_append(diffs, 'RAG ' || coalesce(i0 ->> 'rag', '—') || ' → ' || rag_n); end if;
    if coalesce(fin_n, '') <> coalesce(i0 ->> 'finEst', '') then diffs := array_append(diffs, 'Fin estimado ' || public.apih_fmt_d(i0 ->> 'finEst') || ' → ' || public.apih_fmt_d(fin_n)); end if;
    patch := jsonb_build_object('rag', rag_n, 'finEst', fin_n, 'logros', coalesce(case when d ? 'logros' then d ->> 'logros' else i0 ->> 'logros' end, ''),
      'proximos', coalesce(case when d ? 'proximos' then d ->> 'proximos' else i0 ->> 'proximos' end, ''), 'issue', coalesce(case when d ? 'issue' then d ->> 'issue' else i0 ->> 'issue' end, ''));
    -- marcas de «estimado»: sobreviven solo las de campos que esta actualización no cambió
    est := coalesce((select jsonb_agg(x) from jsonb_array_elements(case when jsonb_typeof(i0 -> 'est') = 'array' then i0 -> 'est' else '[]'::jsonb end) x
                      where x #>> '{}' <> 'all' and patch ? (x #>> '{}') and (i0 -> (x #>> '{}')) = (patch -> (x #>> '{}'))), '[]'::jsonb);
    i := i || patch || jsonb_build_object('avanceManual', round(av_n)::int, 'est', est);
    txt := 'Actualización semanal' || case when cardinality(diffs) > 0 then ': ' || array_to_string(diffs, '; ') else ': sin cambios de indicadores' end
           || case when public.apih_txt(d, 'logros') is not null then '. Logros: ' || (d ->> 'logros') else '' end
           || case when public.apih_txt(d, 'proximos') is not null then '. Próximos: ' || (d ->> 'proximos') else '' end
           || case when public.apih_txt(d, 'issue') is not null then '. Issue: ' || (d ->> 'issue') else '' end;
  end if;
  i := i || jsonb_build_object('actualizada', hoy::text, 'ultimoInforme', hoy::text);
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
  ini_k text[] := '{}'; ini_v jsonb[] := '{}'; rsk_k text[] := '{}'; rsk_v jsonb[] := '{}';
begin
  -- 1) hitos (por iniciativa) y su estado: se arman de una vez (agregar de a uno crece con el cuadrado de la cantidad)
  select coalesce(jsonb_object_agg(zid, public.apih_estado_hito(zv, hoy)), '{}'::jsonb) into hit
    from (select id zid, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') zq;
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into hitos from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(zv order by zn) za from (select row_number() over () zn, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
  -- 2) riesgos: se calculan con el umbral de su iniciativa (después de leer las iniciativas)
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into riesgos from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(zv order by zn) za from (select row_number() over () zn, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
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
    dsu := coalesce(hoy - public.apih_ref_avance(j), 999);
    select count(*) into hv from jsonb_array_elements(hs) h where h ->> 'completado' is distinct from 'true' and public.apih_fecha(h, 'fecha') < hoy;
    -- riesgos de la iniciativa
    select coalesce(sum(public.apih_num(x.j, 'prob') * public.apih_num(x.j, 'imp')) filter (where x.j ->> 'estado' is distinct from 'Cerrado'), 0),
           count(*) filter (where x.j ->> 'estado' is distinct from 'Cerrado' and public.apih_num(x.j, 'prob') * public.apih_num(x.j, 'imp') >= umb)
      into sumexp, rc
      from (select ze j from jsonb_array_elements(coalesce(riesgos -> i.id, '[]'::jsonb)) ze) x;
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
    ini_k := array_append(ini_k, i.id); ini_v := array_append(ini_v, jsonb_build_object('sig', sig, 'avance', ef2, 'avanceCalc', cc2, 'avanceManual', m2,
      'fasesFechas', j -> 'fasesFechas', 'inicioPlan', j -> 'inicioPlan', 'finPlan', j -> 'finPlan',
      'ventanas', case when es_prop then public.apih_ventanas(j, i.id, true) else public.apih_ventanas(j, i.id, false) end,
      'forecast', fc, 'desv', ds, 'atrasado', (vivo and (j ->> 'fase') = any (fases) and ds > tol), 'esperado', esp,
      'roi', case when public.apih_num(j, 'presupuesto') > 0 then ((public.apih_num(j, 'beneficio') - public.apih_num(j, 'presupuesto')) / public.apih_num(j, 'presupuesto')) * 100 end,
      'rag', jsonb_build_object('rag', rag, 'why', why), 'crit', crit, 'dsu', dsu, 'hv', hv, 'umbral', umb, 'tol', tol,
      'compl', public.apih_completitud(j, jsonb_array_length(hs) > 0)));
  end loop;
  select coalesce(jsonb_object_agg(zk, zv), '{}'::jsonb) into ini from unnest(ini_k, ini_v) zt(zk, zv);
  -- 4) riesgos con su exposición y nivel (umbral de la iniciativa; si no existe, el de la organización)
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' loop
    umb := coalesce((ini -> (r.j ->> 'ini') ->> 'umbral')::numeric, public.apih_num(public.apih_cfg(), 'umbralCritico'));
    exp_ := public.apih_num(r.j, 'prob') * public.apih_num(r.j, 'imp');
    rsk_k := array_append(rsk_k, r.id); rsk_v := array_append(rsk_v, jsonb_build_object('expo', exp_, 'nivel', public.apih_nivel_riesgo(exp_, umb),
                                      'critico', (r.j ->> 'estado' is distinct from 'Cerrado' and exp_ >= umb)));
  end loop;
  select coalesce(jsonb_object_agg(zk, zv), '{}'::jsonb) into rsk from unnest(rsk_k, rsk_v) zt(zk, zv);
  return jsonb_build_object('hoy', hoy, 'ini', ini, 'hitos', hit, 'riesgos', rsk);
end $function$;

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
      'when', coalesce((public.apih_ref_avance(r.j) + umb::int)::text, hoy::text),'over',true,'ic','refresh','ini',r.id,'areaFiltro',true); end if;
  end loop;
  select coalesce(jsonb_agg(e order by e ->> 'when'), '[]'::jsonb) into items from jsonb_array_elements(items) e;
  return jsonb_build_object('senales', sen, 'trabajo', items);
end $function$;

create or replace function public.apih_cielo_act(ctx jsonb, j jsonb, p_id text, w date) returns text language plpgsql immutable as
$$ declare e date := w + 6; real_ boolean := false; nc boolean := false; b jsonb; d date;
begin
  for b in select jsonb_array_elements(coalesce(ctx -> 'bit' -> p_id, '[]'::jsonb)) loop
    d := (b ->> 0)::date; continue when d < w or d > e;
    if (b ->> 1) = 'nc' then nc := true; else real_ := true; end if; end loop;
  return case when real_ then 'real' when nc then 'nc' end;
end $$;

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
  cx jsonb; ins jsonb := '{}'::jsonb; pas jsonb; cs int; aviso int; cump int; cierres int; sem int; ms1 int; ms3 int; nm int; ucfg jsonb; psem jsonb; ajs jsonb; tar jsonb;
begin
  if public.apih_rol() is null or coalesce(cfg ->> 'cieloOn', 'true') = 'false' then return jsonb_build_object('W', w0, 'proy', '{}'::jsonb, 'hist', '{}'::jsonb, 'personas', '{}'::jsonb, 'yo', null); end if;
  select coalesce(nullif(p.nombre, ''), p.email) into me from public.perfiles p where p.email = mail;
  -- contexto: lo que cada regla necesita, por iniciativa
  ctx := jsonb_build_object(
    'bit', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(jsonb_build_array(left(x ->> 'ts', 10), case when coalesce(x ->> 'texto', '') ~* 'sin novedades' then 'nc' else 'real' end)) a
                      from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Bitacora' and left(substr(datos, 4), 1) = '{') q where x ->> 'tipo' = 'Actualización' and x ->> 'texto' ~ '^Actualización semanal' and coalesce(x ->> 'ini', '') <> '' group by 1) t), '{}'::jsonb),
    'hit', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(x) a from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') q group by 1) t), '{}'::jsonb),
    'cmp', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(x) a from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Compromisos' and left(substr(datos, 4), 1) = '{') q group by 1) t), '{}'::jsonb),
    'cam', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(x) a from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Cambios' and left(substr(datos, 4), 1) = '{') q group by 1) t), '{}'::jsonb),
    'rsk', coalesce((select jsonb_object_agg(i, a) from (select x ->> 'ini' i, jsonb_agg(x || jsonb_build_object('_crit', coalesce((calc -> 'riesgos' -> (x ->> 'id') ->> 'critico')::boolean, false))) a
                      from (select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{') q where x ->> 'estado' is distinct from 'Cerrado' group by 1) t), '{}'::jsonb));

  -- proyectos con tenedores esta semana: vivos, en fases activas y creados a la fecha
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Proyectos' and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j; M := M || jsonb_build_object(r.id, j);
    cx := jsonb_build_object('bit', jsonb_build_object(r.id, coalesce(ctx -> 'bit' -> r.id, '[]'::jsonb)), 'hit', jsonb_build_object(r.id, coalesce(ctx -> 'hit' -> r.id, '[]'::jsonb)), 'cmp', jsonb_build_object(r.id, coalesce(ctx -> 'cmp' -> r.id, '[]'::jsonb)), 'cam', jsonb_build_object(r.id, coalesce(ctx -> 'cam' -> r.id, '[]'::jsonb)), 'rsk', jsonb_build_object(r.id, coalesce(ctx -> 'rsk' -> r.id, '[]'::jsonb)));   -- cada iniciativa recibe solo lo suyo: pasar el contexto entero hacía crecer el costo al cuadrado
    if public.apih_cielo_impecable(cx, j, r.id) then imp := imp || jsonb_build_object(r.id, true); end if;
    continue when coalesce(j ->> 'tipo', '') = 'Propuesta' or j ->> 'estado' in ('Finalizado', 'Cancelado', 'Stand By') or not ((j ->> 'fase') = any (array['Planificación', 'Ejecución', 'Transición']) or ((j ->> 'fase') = 'Cierre' and j ->> 'estado' = 'En curso'));
    ids := ids || r.id;
    arr := '[]'::jsonb;
    for wk in 0 .. 26 loop
      w := w0 - 7 * wk;
      if coalesce(left(j ->> 'creada', 10), '0') > (w + 6)::text then arr := arr || jsonb_build_array(null); continue; end if;
      arr := arr || jsonb_build_array(public.apih_cielo_estrellas(cx, j, r.id, w, hoy, calc -> 'ini' -> r.id));
    end loop;
    sx := sx || jsonb_build_object(r.id, arr);
    st := arr -> 0;
    if st <> 'null'::jsonb then
      proy := proy || jsonb_build_object(r.id, jsonb_build_object('st', st - 'tope', 'tope', (st ->> 'tope')::boolean, 'lleno', public.apih_cielo_lleno(st), 'act', public.apih_cielo_act(cx, j, r.id, w0)));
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
      if public.apih_cielo_impecable(jsonb_build_object('bit', jsonb_build_object(k, coalesce(ctx -> 'bit' -> k, '[]'::jsonb)), 'hit', jsonb_build_object(k, coalesce(ctx -> 'hit' -> k, '[]'::jsonb)), 'cmp', jsonb_build_object(k, coalesce(ctx -> 'cmp' -> k, '[]'::jsonb)), 'cam', jsonb_build_object(k, coalesce(ctx -> 'cam' -> k, '[]'::jsonb)), 'rsk', jsonb_build_object(k, coalesce(ctx -> 'rsk' -> k, '[]'::jsonb))), j, k) then cierres := cierres + 1; end if;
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

create or replace function apih_idx.tenedor_de(p_id text, p_visibles boolean) returns setof apih_idx.tenedores language plpgsql stable security definer set search_path = public as
$$
declare
  v_area text; j jsonb; hoy date := public.apih_hoy(); w0 date := date_trunc('week', public.apih_hoy())::date; w date;
  fase text; estado text; ctx jsonb; hs jsonb; umb numeric; fases text[]; vivo boolean; fc date; fin_plan date; ti date; ci jsonb;
  o jsonb; actual jsonb; on_ int[] := '{}'; off_ int[] := '{}'; v_raro boolean; t text[];
begin
  select r.area, apih_idx.json_de(r.datos) into v_area, j from public.registros r where r.lista = 'APIH_Proyectos' and r.id = p_id;
  if j is null then return; end if;
  fase := j ->> 'fase'; estado := coalesce(j ->> 'estado', '');
  if coalesce(j ->> 'tipo', '') = 'Propuesta' or estado in ('Finalizado', 'Cancelado', 'Stand By')
     or (fase is not null and fase not in ('Planificación', 'Ejecución', 'Transición') and not (fase = 'Cierre' and estado = 'En curso'))
     or coalesce(left(j ->> 'creada', 10), '0') > (w0 + 6)::text then return; end if;

  umb := public.apih_umbral(j, 'umbralCritico');
  select jsonb_build_object(
      'hit', jsonb_build_object(p_id, coalesce(jsonb_agg(x order by id) filter (where lista = 'APIH_Hitos'), '[]')),
      'cmp', jsonb_build_object(p_id, coalesce(jsonb_agg(x order by id) filter (where lista = 'APIH_Compromisos'), '[]')),
      'cam', jsonb_build_object(p_id, coalesce(jsonb_agg(x order by id) filter (where lista = 'APIH_Cambios'), '[]')),
      'rsk', jsonb_build_object(p_id, coalesce(jsonb_agg(x || jsonb_build_object('_crit', public.apih_num(x, 'prob') * public.apih_num(x, 'imp') >= umb) order by id)
                                                 filter (where lista = 'APIH_Riesgos' and x ->> 'estado' is distinct from 'Cerrado'), '[]')),
      'bit', jsonb_build_object(p_id, coalesce(jsonb_agg(jsonb_build_array(left(x ->> 'ts', 10), case when coalesce(x ->> 'texto', '') ~* 'sin novedades' then 'nc' else 'real' end))
                                                 filter (where lista = 'APIH_Bitacora' and x ->> 'tipo' = 'Actualización' and x ->> 'texto' ~ '^Actualización semanal' and x ->> 'ts' ~ '^\d{4}-\d{2}-\d{2}'), '[]'))),
    coalesce(bool_or(area is distinct from v_area), false)
    into ctx, v_raro
    from (select h.lista, h.id, r.area, apih_idx.json_de(r.datos) x
            from apih_idx.tenedores_hijas h join public.registros r on r.lista = h.lista and r.id = h.id
           where h.ini = p_id and (not p_visibles or public.apih_ve_area(r.area)) offset 0) q
   where x is not null;
  hs := ctx -> 'hit' -> p_id;

  -- fin proyectado y desviación, como en apih_calculos_base
  fases := array_remove(public.apih_fases(false), 'Cierre');
  vivo := estado not in ('Finalizado', 'Cancelado', 'Stand By');
  fin_plan := public.apih_fecha(j, 'finPlan');
  fc := coalesce(case when public.apih_vacio(j, 'finEst') then null else public.apih_fecha(j, 'finEst') end, fin_plan);
  select max(public.apih_fecha(e, 'fecha')) into ti from jsonb_array_elements(hs) e where e ->> 'completado' is distinct from 'true';
  if ti is not null and fase = any (fases) and (fc is null or ti > fc) then fc := ti; end if;
  if vivo and fase = any (fases) and public.apih_num(j, 'avance') < 100 and (fc is null or fc < hoy) then fc := hoy; end if;
  ci := jsonb_build_object('forecast', fc, 'desv', case when fin_plan is not null and fc is not null then greatest(0, fc - fin_plan) else 0 end);

  for wk in reverse 7 .. 0 loop   -- de la más antigua a la actual, como la serie de la pantalla
    w := w0 - 7 * wk;
    o := case when coalesce(left(j ->> 'creada', 10), '0') > (w + 6)::text then null else public.apih_cielo_estrellas(ctx, j, p_id, w, hoy, ci) end;
    on_ := on_ || (select count(*)::int from unnest(array['dia', 'hit', 'cmp']) q where o ->> q = 'on');
    off_ := off_ || (select count(*)::int from unnest(array['dia', 'hit', 'cmp']) q where o ->> q = 'off');
    if wk = 0 then actual := o; end if;
  end loop;
  if actual is null then return; end if;
  t := public.apih_areas(v_area);
  return query select p_id::text, t,
    not exists (select 1 from unnest(t) x where x not like '@%') or 'Transversal' = any(t),
    exists (select 1 from unnest(t) x where x like '@%'),
    coalesce(string_to_array(j ->> 'area', ','), '{}'),
    (select count(*)::int from unnest(array['dia', 'hit', 'cmp', 'rsk', 'gob']) q where actual ->> q = 'on'),
    (select count(*)::int from unnest(array['dia', 'hit', 'cmp', 'rsk', 'gob']) q where actual ->> q = 'off'),
    coalesce(public.apih_cielo_lleno(actual), false), on_ || off_, v_raro;
end $$;

CREATE OR REPLACE FUNCTION public.apih_hallazgos(c jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare hm jsonb; rm jsonb;   -- hitos y riesgos por iniciativa, leídos una sola vez

  hoy date := public.apih_hoy(); cfg jsonb := public.apih_cfg();
  cap int := greatest(1, coalesce(nullif(cfg ->> 'capacidadMax', '')::numeric, 5)::int); esc int := coalesce(nullif(cfg ->> 'decEscalaDias', '')::int, 7);
  M jsonb := '{}'::jsonb;            -- id -> iniciativa (con _prop)
  ids text[] := '{}'; r record; j jsonb; k text; x jsonb; ci jsonb;
  out jsonb; hz jsonb[] := '{}'; pun jsonb := '{}'::jsonb;
  vivo boolean; es_prop boolean; hecho boolean; sb boolean;
  carga jsonb := '{}'::jsonb;        -- líder -> [ids de proyectos vivos en fases activas]
  nl int; tol numeric; thr numeric; d int; sug text; fc date; fp date; b jsonb; pv numeric; ev numeric; ac numeric; spi numeric; cpi numeric; dfin int;
  hv jsonb; nhv int; mx int; du int; why text[]; rc int; e numeric; dep text; dj jsonb; ii text;
  amb numeric; roj numeric; dias int; falta text[]; pq int; fq int; py int; fy int; fe date; cnt int;
  cand record; semm jsonb := '{}'::jsonb; camm jsonb := '{}'::jsonb; per public.perfiles; evmm jsonb := '{}'::jsonb; em jsonb; mov int; nue int; bh jsonb;
begin
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into hm from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(zv order by zn) za from (select row_number() over () zn, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into rm from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(jsonb_build_object('id', id, 'x', zv) order by zn) za from (select row_number() over () zn, id, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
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
              from (select ze h from jsonb_array_elements(coalesce(hm -> k, '[]'::jsonb)) ze) q where h ->> 'ini' = k) t;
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
        hz := hz || public.apih_hf('PMO', 'Proyecto atrasado', case when d > 30 then 3 else 2 end, k, jsonb_build_array(k),
          (j ->> 'titulo') || ' está atrasado (+' || d || ' d)',
          'Fin plan ' || public.apih_fd(public.apih_fecha(j, 'finPlan')) || ', proyectado ' || public.apih_fd(nullif(ci ->> 'forecast', '')::date) || '. Avance ' || public.apih_pct((ci ->> 'avance')::numeric) || ' vs ' || public.apih_pct((ci ->> 'esperado')::numeric) || ' esperado.',
          case when j ->> 'rag' is distinct from sug then jsonb_build_array(jsonb_build_object('t', 'Marcar RAG ' || sug, 'a', 'fxrag', 'id', k, 'rag', sug))
               else jsonb_build_array(jsonb_build_object('t', 'Crear acción de recuperación', 'a', 'fxacc', 'id', k)) end);
      end if;
      em := evmm -> k;
      if em is not null then
        spi := nullif(em ->> 'spi', '')::numeric; cpi := nullif(em ->> 'cpi', '')::numeric; dfin := (em ->> 'dfin')::int;
        if (spi is not null and spi < .85) or (cpi is not null and cpi < .85) then
          hz := hz || public.apih_hf('PMO', 'Desempeño vs línea base', case when (spi is not null and spi < .7) or (cpi is not null and cpi < .7) then 3 else 2 end, k, jsonb_build_array(k),
            (j ->> 'titulo') || ': desempeño bajo la línea base',
            'SPI ' || coalesce(to_char(spi, 'FM990.00'), '—') || ' · CPI ' || coalesce(to_char(cpi, 'FM990.00'), '—') || ' · ' || case when dfin > 0 then '+' || dfin || ' d' else 'sin atraso' end || ' vs fin base.',
            jsonb_build_array(jsonb_build_object('t', 'Abrir proyecto', 'a', 'fxsel', 'id', k)));
        end if;
      end if;
      du := coalesce((ci ->> 'dsu')::int, 999); thr := public.apih_umbral(j, 'diasSinUpdate');
      if du > thr then
        hz := hz || public.apih_hf('PMO', 'Sin actualización', case when du > thr * 2 then 2 else 1 end, k, jsonb_build_array(k),
          (j ->> 'titulo') || ' sin actualización hace ' || du || ' d',
          case when public.apih_vacio(j, 'ultimoInforme') then 'Sin informes de avance desde ' else 'Último informe de avance: ' end || public.apih_fd(public.apih_ref_avance(j)) || '. Responsable: ' || coalesce(j ->> 'lider', '') || '. Umbral: ' || thr::int || ' d.',
          jsonb_build_array(jsonb_build_object('t', 'Solicitar actualización', 'a', 'fxnudge', 'id', k)));
      end if;
    end if;
    if j ->> 'estado' = 'Pausado' and not public.apih_vacio(j, 'estadoRev') and public.apih_fecha(j, 'estadoRev') < hoy then
      hz := hz || public.apih_hf('PMO', 'Proyecto atrasado', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ': revisión de “Pausado” vencida (' || public.apih_fd(public.apih_fecha(j, 'estadoRev')) || ')',
        'Motivo: ' || coalesce(nullif(j ->> 'estadoMotivo', ''), '—') || '. Decidir si se reanuda o se cancela.', jsonb_build_array(jsonb_build_object('t', 'Abrir proyecto', 'a', 'fxsel', 'id', k)));
    end if;
    if not hecho and j ->> 'estado' = 'En curso' then
      select coalesce(jsonb_agg(h order by h ->> 'fecha', h ->> 'id'), '[]'::jsonb) into hv
        from (select ze h from jsonb_array_elements(coalesce(hm -> k, '[]'::jsonb)) ze) q
       where h ->> 'ini' = k and h ->> 'completado' is distinct from 'true' and public.apih_fecha(h, 'fecha') < hoy;
      nhv := jsonb_array_length(hv);
      if nhv > 0 then
        mx := hoy - public.apih_fecha(hv -> 0, 'fecha');
        hz := hz || public.apih_hf('PMO', 'Hito vencido', case when mx > 30 or nhv > 2 then 3 else 2 end, k, jsonb_build_array(k),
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
      hz := hz || public.apih_hf('PMO', 'Decisión vencida', 2, j ->> 'ini', case when coalesce(j ->> 'ini', '') <> '' then jsonb_build_array(j ->> 'ini') else '[]'::jsonb end,
        'Decisión vencida hace ' || d || ' d: ' || coalesce(j ->> 'titulo', ''), coalesce(j ->> 'tipo', '') || ' · solicitada por ' || coalesce(j ->> 'solicita', '') || '. Debe resolverse en comité.',
        jsonb_build_array(jsonb_build_object('t', 'Resolver ahora', 'a', 'resolvedec', 'id', r.id)));
    end if;
  end loop;
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Decisiones' and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j; continue when j ->> 'estado' is distinct from 'Pendiente' or public.apih_vacio(j, 'limite');
    continue when coalesce(j ->> 'ini', '') <> '' and not (M ? (j ->> 'ini'));
    d := hoy - public.apih_fecha(j, 'limite');
    if d > esc then
      hz := hz || public.apih_hf('PMO', 'Decisión escalada', 3, j ->> 'ini', case when coalesce(j ->> 'ini', '') <> '' then jsonb_build_array(j ->> 'ini') else '[]'::jsonb end,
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
      hz := hz || public.apih_hf('Riesgos', 'Impacto alto + Probabilidad alta', 3, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Riesgo crítico (' || e::int || '): ' || coalesce(j ->> 'desc', ''), 'Impacto ' || (j ->> 'imp') || '/5 · Probabilidad ' || (j ->> 'prob') || '/5 · ' || coalesce(j ->> 'estado', '') || '. Dueño: ' || coalesce(nullif(j ->> 'dueno', ''), 'sin dueño') || '.',
        jsonb_build_array(jsonb_build_object('t', 'Ver riesgo', 'a', 'fxrisk', 'id', r.id)), r.id);
    elsif public.apih_num(j, 'imp') >= 4 then
      hz := hz || public.apih_hf('Riesgos', 'Impacto alto', 2, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Impacto alto: ' || coalesce(j ->> 'desc', ''), 'Impacto ' || (j ->> 'imp') || '/5 con probabilidad ' || (j ->> 'prob') || '/5 (exposición ' || e::int || ').',
        jsonb_build_array(jsonb_build_object('t', 'Ver riesgo', 'a', 'fxrisk', 'id', r.id)), r.id);
    elsif public.apih_num(j, 'prob') >= 4 then
      hz := hz || public.apih_hf('Riesgos', 'Probabilidad alta', 2, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Probabilidad alta: ' || coalesce(j ->> 'desc', ''), 'Probabilidad ' || (j ->> 'prob') || '/5 con impacto ' || (j ->> 'imp') || '/5 (exposición ' || e::int || ').',
        jsonb_build_array(jsonb_build_object('t', 'Ver riesgo', 'a', 'fxrisk', 'id', r.id)), r.id);
    end if;
    if e >= 10 and public.apih_vacio(j, 'mit') then
      hz := hz || public.apih_hf('Riesgos', 'Sin plan de mitigación', 2, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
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
      select count(*) into rc from jsonb_array_elements(coalesce(rm -> dep, '[]'::jsonb)) ze where coalesce((c -> 'riesgos' -> (ze ->> 'id') ->> 'critico')::boolean, false);
      if rc > 0 then why := array_append(why, ((rc || ' riesgo(s) crítico(s)'))::text); end if;
      if coalesce(array_length(why, 1), 0) > 0 then
        hz := hz || public.apih_hf('Riesgos', 'Dependencias críticas', case when array_length(why, 1) > 1 then 3 else 2 end, k, jsonb_build_array(k),
          (j ->> 'titulo') || ' depende de ' || (dj ->> 'titulo') || ' (' || array_to_string(why, ', ') || ')',
          'Fin proyectado de la predecesora: ' || public.apih_fd(nullif(c -> 'ini' -> dep ->> 'forecast', '')::date) || '. Un retraso se propaga a ' || (j ->> 'titulo') || '.',
          jsonb_build_array(jsonb_build_object('t', 'Registrar riesgo de dependencia', 'a', 'fxdeprisk', 'id', k, 'dep', dep)));
      end if;
    end loop;
  end loop;

  -- ===== Reglas de roadmap =====
  for r in select key l, value a from jsonb_each(carga) order by key loop
    if jsonb_array_length(r.a) > cap then
      hz := hz || public.apih_hf('Roadmap', 'Sobrecarga de líder', 2, null, r.a, r.l || ' lidera ' || jsonb_array_length(r.a) || ' proyectos activos (capacidad ' || cap || ')',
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
          hz := hz || public.apih_hf('Roadmap', 'Secuencia de dependencias', 2, k, jsonb_build_array(k),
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
          hz := hz || public.apih_hf('Roadmap', 'Desfase de trimestre', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ' se desplaza de Q' || pq || ' ' || py || ' a Q' || fq || ' ' || fy,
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
    hz := hz || public.apih_hf('Roadmap', 'Candidatos a iniciar', 1, cand.k, jsonb_build_array(cand.k), 'Propuesta candidata a iniciar: ' || (cand.j ->> 'titulo') || ' (puntaje ' || cand.pt || ')',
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
      hz := hz || public.apih_hf('Roadmap', 'Propuesta estancada', case when dias > roj then 2 else 1 end, k, jsonb_build_array(k), (j ->> 'titulo') || ' lleva ' || dias || ' d en la fase ' || (j ->> 'fase'),
        'Umbral ' || amb::int || ' d (rojo ' || roj::int || ' d). Responsable: ' || coalesce(j ->> 'lider', '') || '. Avanzar, poner en espera o retirar.', x);
    end if;
    if j ->> 'estado' = 'En espera' and not public.apih_vacio(j, 'estadoRev') and public.apih_fecha(j, 'estadoRev') < hoy then
      hz := hz || public.apih_hf('Roadmap', 'Propuesta estancada', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ': revisión de “En espera” vencida (' || public.apih_fd(public.apih_fecha(j, 'estadoRev')) || ')',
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
      hz := hz || public.apih_hf('Roadmap', 'Propuesta incompleta', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ': falta ' || array_to_string(falta, ', '),
        'Completa los datos para poder avanzar a la siguiente fase.', x);
    end if;
  end loop;
  -- proyectos de prioridad baja en Planificación con líder sobrecargado
  foreach k in array ids loop
    j := M -> k; continue when (j ->> '_prop')::boolean or j ->> 'estado' in ('Finalizado', 'Cancelado', 'Stand By');
    if j ->> 'prioridad' = 'Baja' and j ->> 'fase' = 'Planificación' and jsonb_array_length(coalesce(carga -> (j ->> 'lider'), '[]'::jsonb)) > cap then
      hz := hz || public.apih_hf('Roadmap', 'Sobrecarga de líder', 1, k, jsonb_build_array(k), 'Considera pausar ' || (j ->> 'titulo') || ' (prioridad baja, líder sobrecargado)',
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
  out := to_jsonb(hz);
  select coalesce(jsonb_agg(f || jsonb_build_object('uid', 'F' || (o - 1)) order by -(f ->> 'sev')::int, o), '[]'::jsonb) into out from jsonb_array_elements(out) with ordinality t(f, o);
  return jsonb_build_object('hallazgos', out, 'puntajes', pun, 'evm', evmm, 'sem', semm, 'cambios', camm);
end $function$;

create or replace function public.apih_pantalla_resumen(p_filtros jsonb default '{}'::jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  y record; s_area text; s_persona text; suyas text[]; hoy text := public.apih_hoy()::text; dhoy date := public.apih_hoy(); org numeric; propios jsonb; tope text;
  base jsonb; r jsonb; foco jsonb := '[]'; rsk jsonb; n_dec bigint; decs jsonb; q record; j jsonb; why jsonb; umb numeric; dsu int; esp numeric; rc int; hv_n int; d_ini date; d_fin date;
begin
  if public.apih_rol() is null then return '{}'::jsonb; end if;
  y := apih_idx.yo();
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_persona := apih_idx.texto(f, 'persona');
  if s_persona <> '' then suyas := coalesce(apih_idx.inis_de(f), apih_idx.suyas(s_persona)); end if;
  base := public.apih_inicio(f);
  org := public.apih_cfg_num('umbralCritico'); propios := apih_idx.umbrales('umbralCritico');
  select trim_scale(200000 - floor(least(org, coalesce(min((value #>> '{}')::numeric), org))))::text || '}' into tope from jsonb_each(propios);

  with b as materialized (select * from apih_idx.portafolio(s_area, suyas)),
  l as materialized (select * from b where not sb and en and not es_prop),
  cer as (select id, titulo from l where estado = 'Finalizado' and fin_real is not null and dhoy - apih_idx.dia(fin_real) <= 45),
  rec as materialized (
    select h.id, coalesce(h.nombre #>> '{}', '') nombre from apih_idx.hitos h join l on l.id = h.ini join apih_idx.iniciativas i on i.id = h.ini
     where h.completado and h.fecha_real #>> '{}' ~ '^\d{4}-\d{2}-\d{2}' and dhoy - apih_idx.dia(h.fecha_real #>> '{}') <= 30
       and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area))),
  prox as (
    select left(h.fecha_t, 10) fecha, h.id, coalesce(h.nombre #>> '{}', '') nombre, l.titulo from apih_idx.hitos h join l on l.id = h.ini join apih_idx.iniciativas i on i.id = h.ini
     where not h.completado and h.clave >= '0|' || hoy and h.clave < '0|' || (dhoy + 31)::text and h.fecha_t ~ '^\d{4}-\d{2}-\d{2}' and left(h.fecha_t, 10) >= hoy and left(h.fecha_t, 10) <= (dhoy + 30)::text
       and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area))
     order by 1, h.id limit 6)
  select jsonb_build_object(
    'cerrados', jsonb_build_object('n', (select count(*) from cer), 'titulos', (select coalesce(jsonb_agg(titulo order by id collate "C"), '[]') from (select * from cer order by id collate "C" limit 10) z)),
    'hitos', jsonb_build_object('n', (select count(*) from rec), 'nombres', (select coalesce(jsonb_agg(nombre order by id collate "C"), '[]') from (select * from rec order by id collate "C" limit 4) z)),
    'proximos', (select coalesce(jsonb_agg(jsonb_build_object('fecha', fecha, 'nombre', nombre, 'proyecto', titulo) order by fecha, id collate "C"), '[]') from prox))
    into r;

  -- focos: los 4 proyectos activos con más puntaje de atención (el mismo orden que Inicio) y por qué
  for q in
    with live as materialized (select * from apih_idx.portafolio(s_area, suyas) where not sb and en and not es_prop and viva and fase in ('Planificación', 'Ejecución', 'Transición')),
    -- hv y ex van como un mapa de una sola fila: cruzarlas por igualdad con «live» (que el motor estima en 1 fila) repetía la agregación por proyecto
    hv as materialized (select coalesce(jsonb_object_agg(a.ini, a.n), '{}') m from (select h.ini, count(*) n from apih_idx.hitos h join live v on v.id = h.ini join apih_idx.iniciativas i on i.id = h.ini
            where not h.completado and h.fecha_t < hoy and h.fecha_t ~ '^\d{4}-\d{2}-\d{2}' and left(h.fecha_t, 10) < hoy and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area)) group by h.ini) a),
    ex as materialized (select coalesce(jsonb_object_agg(b.ini, b.v), '{}') m from (select ini, sum(v) v from (
      select t.ini, t.v from apih_idx.riesgos_ini t join live v on v.id = t.ini
      union all select h.ini, h.prob * h.imp from apih_idx.riesgos h join live v on v.id = h.ini
       where h.raro and h.estado <> 'Cerrado' and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)) z group by ini) b)
    select v.*, coalesce((hv.m ->> v.id)::bigint, 0) n_hv from live v cross join ex cross join hv
     order by (case v.rag when 'Rojo' then 40 when 'Ámbar' then 20 else 0 end) + least(30, v.desv / 2.0) + coalesce((ex.m ->> v.id)::numeric, 0) / 2.0
              + (case v.prioridad when 'Alta' then 12 when 'Media' then 6 else 0 end) + coalesce((hv.m ->> v.id)::bigint, 0) * 4 desc, v.id collate "C" limit 4
  loop
    select apih_idx.json_de(g.datos) into j from public.registros g where g.lista = q.lista and g.id = q.id;
    umb := coalesce((propios ->> lower(btrim(q.lider)))::numeric, org);
    select count(*) into rc from apih_idx.riesgos h where h.ini = q.id and h.estado <> 'Cerrado' and h.prob * h.imp >= umb
       and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas);
    d_ini := apih_idx.dia(j ->> 'inicioPlan'); d_fin := apih_idx.dia(j ->> 'finPlan');
    esp := case when d_ini is null or d_fin is null then 0 else greatest(0, least(100, (dhoy - d_ini)::numeric / greatest(1, d_fin - d_ini) * 100)) end;
    dsu := coalesce(dhoy - public.apih_ref_avance(j), 999);
    why := '[]';
    if q.desv > 30 or q.desv > coalesce((apih_idx.umbrales('tolDesv') ->> lower(btrim(q.lider)))::numeric, public.apih_cfg_num('tolDesv')) then why := why || to_jsonb('desviación de ' || q.desv || ' d'); end if;
    hv_n := q.n_hv;
    if hv_n >= 2 then why := why || to_jsonb(hv_n || ' hitos vencidos'); elsif hv_n = 1 then why := why || to_jsonb('1 hito vencido'::text); end if;
    if rc > 0 then why := why || to_jsonb(rc || ' riesgo(s) crítico(s)'); end if;
    if esp - q.avance_reg::numeric > 25 then why := why || to_jsonb('avance bajo lo esperado'::text); end if;
    if dsu > coalesce((apih_idx.umbrales('diasSinUpdate') ->> lower(btrim(q.lider)))::numeric, public.apih_cfg_num('diasSinUpdate')) * 2 then why := why || to_jsonb('sin actualización'::text); end if;
    foco := foco || jsonb_build_object('titulo', q.titulo, 'rag', q.rag, 'avance', q.avance_reg, 'desv', q.desv, 'why', why);
  end loop;

  -- riesgos críticos (los 4 primeros por código)
  select coalesce(jsonb_agg(jsonb_build_object('desc', z.d_desc, 'proyecto', coalesce(z.titulo, '—'), 'expo', z.expo) order by z.id), '[]') into rsk from (
    select h.id, h.d_desc, i.titulo, h.prob * h.imp expo from apih_idx.riesgos h
      left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     where h.estado <> 'Cerrado' and h.clave < tope and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
       and h.prob * h.imp >= coalesce((propios ->> lower(btrim(i.lider)))::numeric, org)
       and (i.id is null or (coalesce(i.estado, '') <> 'Stand By' and coalesce(i.estado, '') <> all (case when i.es_prop then array['Aprobada', 'Rechazada', 'Retirada'] else array['Finalizado', 'Cancelado'] end)
            and (s_area = '' or s_area = any (i.areas_f)) and (suyas is null or i.id = any (suyas))))
     order by h.id limit 4) z;

  n_dec := (base #>> '{decisiones,pendientes}')::bigint;
  select coalesce(jsonb_agg(jsonb_build_object('tipo', coalesce(z.j ->> 'tipo', ''), 'titulo', coalesce(z.j ->> 'titulo', ''), 'limite', z.j ->> 'limite') order by z.clave), '[]') into decs from (
    select h.clave, apih_idx.json_de(g.datos) j from apih_idx.tramites h
      left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
      join public.registros g on g.lista = h.origen and g.id = h.reg
     where h.clase = 'dec' and h.clave < '1|' and h.abierto and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas) and coalesce(i.estado, '') <> 'Stand By'
     order by h.clave limit 6) z;

  return r || jsonb_build_object(
    'kpis', jsonb_build_object('activos', base #> '{kpis,activos}', 'ontrack', base #> '{kpis,ontrack}', 'atrasados', base #> '{kpis,atrasados}', 'riesgosCrit', base #> '{kpis,riesgosCrit}',
                               'pipe', base #> '{kpis,pipe}', 'propAprob', base #> '{kpis,propAprob}'),
    'montos', jsonb_build_object('pres', base #> '{montos,pres}', 'gas', base #> '{montos,gas}', 'presPipe', base #> '{montos,presPipe}', 'beneficio', base #> '{montos,beneficio}'),
    'foco', foco, 'riesgos', rsk, 'decisiones', jsonb_build_object('n', n_dec, 'primeras', decs));
end $$;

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
               case when public.apih_vacio(j, 'ultimoInforme') then 'Sin informes de avance desde ' else 'Último informe de avance: ' end || apih_idx.fd(public.apih_ref_avance(j)::text) || '. Responsable: ' || coalesce(j ->> 'lider', '') || '. Umbral: ' || round(umb) || ' d.',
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

create or replace function apih_idx.fila_resumen(p_id text, p_lista text, p_area text, j jsonb, hs jsonb, p_fases text[], p_fases_prop text[])
returns apih_idx.resumen language plpgsql immutable as
$$
declare
  r apih_idx.resumen; estado text := coalesce(j ->> 'estado', ''); fase text := coalesce(j ->> 'fase', ''); prop boolean; hecho boolean; vivo boolean; en_fases boolean;
  fin_plan text := apih_idx.fecha_de(j ->> 'finPlan'); fc text; ultimo text; manual float8; avance float8; pr float8; listos int; total int; prox jsonb;
  ff jsonb := case when jsonb_typeof(j -> 'fasesFechas') = 'object' then j -> 'fasesFechas' else '{}'::jsonb end;
  f text; k int := 0; idx int; pesar boolean := true; w float8 := 0; s float8 := 0; peso float8; u float8; cats text[];
  sc jsonb := j -> 'score'; pf float8[]; b jsonb := j -> 'base';
begin
  prop := p_lista = 'APIH_Propuestas' or coalesce(j ->> 'tipo', '') = 'Propuesta';
  hecho := case when prop then estado in ('Aprobada', 'Rechazada', 'Retirada') else estado in ('Finalizado', 'Cancelado') end;
  vivo := not hecho and estado <> 'Stand By';
  en_fases := coalesce(j ->> 'fase' <> 'Cierre' and j ->> 'fase' = any(p_fases), false);
  select count(*), count(*) filter (where x ->> 'completado' = 'true'),
         max(apih_idx.fecha_de(x ->> 'fecha') collate "C") filter (where coalesce(x ->> 'completado', '') <> 'true')
    into total, listos, ultimo from jsonb_array_elements(hs) x;
  select x into prox from jsonb_array_elements(hs) x where coalesce(x ->> 'completado', '') <> 'true' and coalesce(x ->> 'fecha', '') <> ''
   order by (x ->> 'fecha') collate "C", (x ->> 'id') collate "C" limit 1;
  if estado = 'Finalizado' then fc := coalesce(apih_idx.fecha_de(j ->> 'finReal'), apih_idx.fecha_de(j ->> 'finEst'), fin_plan);
  else
    fc := coalesce(apih_idx.fecha_de(j ->> 'finEst'), fin_plan);
    if ultimo is not null and en_fases and (fc is null or ultimo > fc collate "C") then fc := ultimo; end if;
  end if;

  manual := case when not prop and jsonb_typeof(j -> 'avanceManual') = 'number' then greatest(0, least(100, apih_idx.redondear((j ->> 'avanceManual')::float8))) end;
  if prop then avance := public.apih_num(j, 'avance');
  elsif estado = 'Finalizado' then avance := 100;
  elsif manual is not null then avance := manual;
  else   -- avance ponderado por la duración de cada fase
    idx := array_position(p_fases, j ->> 'fase');
    foreach f in array p_fases loop if public.apih_fecha_fase_ok(ff -> f) is not true then pesar := false; end if; end loop;
    foreach f in array p_fases loop
      k := k + 1;
      peso := case when pesar then greatest(1, apih_idx.dia(ff -> f ->> 'fin') - apih_idx.dia(ff -> f ->> 'ini') + 1) else 1 end;
      u := apih_idx.avance_fase(j -> 'subfases', hs, f);
      if u is null then u := case when idx is not null and k < idx then 1 else 0 end; end if;
      w := w + peso; s := s + peso * u;
    end loop;
    avance := case when w > 0 then apih_idx.redondear(s / w * 100) else 0 end;
  end if;
  if j ->> 'fase' = any(case when prop then p_fases_prop else p_fases end) then pr := apih_idx.avance_fase(j -> 'subfases', hs, fase); end if;

  if jsonb_typeof(sc) = 'object' then
    select array_agg(case when btrim(coalesce(sc ->> c, '')) ~ '^-?(\d{1,9}(\.\d{0,9})?|\.\d{1,9})$' then btrim(sc ->> c)::float8 end order by n) into pf
      from unnest(array['valor', 'estrategia', 'esfuerzo', 'riesgo']) with ordinality z(c, n);
    if array_position(pf, null) is not null then pf := null; end if;
  end if;

  r.id := p_id; r.lista := p_lista;
  r.titulo_orden := rtrim(left(lower(coalesce(j ->> 'titulo', '')), 400), E' \t\n\r');
  r.lider := coalesce(j ->> 'lider', ''); r.tini := coalesce(j ->> 'tipoIni', ''); r.fase := fase; r.estado := estado; r.rag := coalesce(j ->> 'rag', '');
  r.prioridad := coalesce(j ->> 'prioridad', ''); r.categoria := coalesce(j ->> 'categoria', ''); r.area := coalesce(j ->> 'area', '');
  -- los catálogos ordenan las columnas de la tabla (la fase además es la columna del tablero)
  r.fase_n := coalesce(array_position(array['Recepción', 'Evaluación', 'Caso de Negocio', 'Aprobación', 'Planificación', 'Ejecución', 'Transición', 'Cierre'], j ->> 'fase'), 0) - 1;
  cats := array['En curso', 'Pausado', 'Stand By', 'Finalizado', 'Cancelado', 'Vigente', 'En espera', 'Stand By', 'Aprobada', 'Rechazada', 'Retirada'];
  r.estado_n := coalesce(array_position(cats, j ->> 'estado'), 0) - 1;
  r.rag_n := coalesce(array_position(array['Verde', 'Ámbar', 'Rojo'], j ->> 'rag'), 0) - 1;
  r.prio_n := coalesce(array_position(array['Alta', 'Media', 'Baja'], j ->> 'prioridad'), 0) - 1;
  r.es_prop := prop; r.hecho := hecho; r.avance := avance; r.afase := case when pr is null then apih_idx.redondear(avance) else apih_idx.redondear(pr * 100) end;
  r.avance_reg := public.apih_num(j, 'avance');
  r.listos := listos; r.total_hitos := total; r.hitos_r := case when total > 0 then listos::float8 / total else -1 end;
  if prox is not null then r.prox_id := prox ->> 'id'; r.prox_nombre := coalesce(nullif(prox -> 'nombre', 'null'), '""'); r.prox_fecha := prox -> 'fecha'; end if;
  r.fc := fc; r.sube := estado <> 'Finalizado' and vivo and en_fases and public.apih_num(j, 'avance') < 100;
  r.fin_alt := left(coalesce(nullif(j ->> 'finEst', ''), j ->> 'finPlan', ''), 10);
  r.fin_plan := fin_plan; r.fin_real := apih_idx.fecha_de(j ->> 'finReal');
  r.inicio := coalesce(j ->> 'inicioPlan', ''); r.fin := coalesce(j ->> 'finPlan', '');
  r.presupuesto := public.apih_num(j, 'presupuesto'); r.gastado := public.apih_num(j, 'gastado'); r.beneficio := public.apih_num(j, 'beneficio');
  r.moneda := case when j ->> 'moneda' in ('CLP', 'USD', 'UF') then j ->> 'moneda' else 'CLP' end;
  r.cuenta_atraso := vivo and en_fases;
  r.cap_ini := coalesce(apih_idx.fecha_de(j ->> 'inicioPlan'), apih_idx.fecha_de(j ->> 'inicioReal'), apih_idx.fecha_de(j ->> 'creada'));
  r.desde := coalesce(apih_idx.fecha_de(j ->> 'faseDesde'), apih_idx.fecha_de(j ->> 'actualizada'), apih_idx.fecha_de(j ->> 'creada'));
  r.act := public.apih_ref_avance(j)::text;
  r.est_rev := case when public.apih_vacio(j, 'estadoRev') then null else apih_idx.fecha_de(j ->> 'estadoRev') end;
  r.pun_f := pf; r.pun_base := pf[1] * 30 + pf[2] * 25 + (6 - pf[3]) * 15 + (6 - pf[4]) * 5; r.con_score := coalesce(jsonb_typeof(sc) = 'object', false);
  r.prioritaria := coalesce(j -> 'prioritaria' = 'true'::jsonb, false); r.atencion := left(coalesce(j ->> 'atencion', ''), 200);
  r.base_pres := 0;
  if jsonb_typeof(b) = 'object' and public.apih_num(b, 'pres') > 0 and not public.apih_vacio(b, 'inicio') and not public.apih_vacio(b, 'fin') then
    r.base_pres := public.apih_num(b, 'pres'); r.base_ini := apih_idx.fecha_de(b ->> 'inicio'); r.base_fin := apih_idx.fecha_de(b ->> 'fin');
  end if;
  r.deps := case when jsonb_typeof(j -> 'deps') = 'array' then array(select d #>> '{}' from jsonb_array_elements(j -> 'deps') d) else '{}' end;
  r.sin_sponsor := public.apih_vacio(j, 'sponsor'); r.sin_bc := public.apih_vacio(j, 'bc');
  r.raro := exists (select 1 from jsonb_array_elements(hs) x where x ->> '_a' is distinct from p_area);
  r.busca := apih_idx.busca_de(concat_ws(' ', p_id, j ->> 'titulo', j ->> 'lider', j ->> 'sponsor', j ->> 'proveedor', j ->> 'desc'));
  r.busca_it := apih_idx.busca_de(concat_ws(' ', p_id, j ->> 'titulo'));
  return r;
end $$;

-- las copias acotadas se arman a partir de las funciones de arriba (20261228003100): se vuelven a armar
do $$
declare
  d text;
  function_de constant text[] := array['apih_calculos_base()', 'apih_trabajo_de(jsonb)', 'apih_cielo_de(jsonb)'];
  f text;
begin
  foreach f in array function_de loop
    d := pg_get_functiondef(('public.' || f)::regprocedure);
    if position('public.registros_v' in d) = 0 then raise exception 'sin registros_v en %', f; end if;
    d := replace(d, 'public.registros_v', 'apih_idx.vista_acotada()');
    d := replace(d, 'FUNCTION public.' || split_part(f, '(', 1), 'FUNCTION apih_idx.acotado_' || split_part(f, '(', 1));
    if f = 'apih_cielo_de(jsonb)' then
      -- el porcentaje de la cartera sale del resumen de tenedores, y solo hay racha de quien llama y de la persona pedida
      if position('pct := case when on_ + off_ > 0 then round(on_::numeric / (on_ + off_) * 100)::int else 0 end;' in d) = 0
         or position('into lids from unnest(ids) i where coalesce(M -> i ->> ''lider'', '''') <> '''';' in d) = 0 then
        raise exception 'apih_cielo_de cambió: revisar la copia acotada';
      end if;
      d := replace(d, 'pct := case when on_ + off_ > 0 then round(on_::numeric / (on_ + off_) * 100)::int else 0 end;', 'pct := current_setting(''apih.pct'')::int;');
      d := replace(d, 'into lids from unnest(ids) i where coalesce(M -> i ->> ''lider'', '''') <> '''';',
                      'into lids from unnest(ids) i where coalesce(M -> i ->> ''lider'', '''') <> '''' and M -> i ->> ''lider'' in (me, current_setting(''apih.persona''));');
    end if;
    execute d;
  end loop;
end $$;

-- Los informes anteriores están en la bitácora: se copia la fecha del último a cada proyecto. Y se rehacen los resúmenes (cambia `act`).
do $$
begin
  perform set_config('apih.interno', 'on', true);
  update public.registros p set datos = 'p1.' || (substr(p.datos, 4)::jsonb || jsonb_build_object('ultimoInforme', b.f))::text
    from (select x.j ->> 'ini' ini, max(left(x.j ->> 'ts', 10)) f
            from (select substr(datos, 4)::jsonb j from public.registros where lista = 'APIH_Bitacora' and left(substr(datos, 4), 1) = '{') x
           where x.j ->> 'tipo' = 'Actualización' and x.j ->> 'texto' like 'Actualización semanal%' and x.j ->> 'ts' ~ '^\d{4}-\d{2}-\d{2}' group by 1) b
   where p.lista = 'APIH_Proyectos' and p.id = b.ini and left(substr(p.datos, 4), 1) = '{' and not (substr(p.datos, 4)::jsonb ? 'ultimoInforme');
  perform set_config('apih.interno', '', true);
end $$;
select apih_idx.reconstruir_resumen();
select apih_idx.reconstruir_tenedores();
