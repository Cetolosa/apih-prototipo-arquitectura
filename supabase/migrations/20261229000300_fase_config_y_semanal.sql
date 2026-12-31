-- APIH · Renombrar una fase es una sola operación (también renombra en cfg.metodo) y, en la actualización semanal,
-- campo ausente se conserva y vacío explícito borra.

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

create or replace function public.apih_fase_cascada(p_accion text, p_de text, p_a text default null) returns jsonb language plpgsql security definer set search_path = public as
$$ declare r public.registros; j jsonb; j0 jsonb; prop boolean; f text; ni int := 0; nh int := 0; v jsonb;
  cfg jsonb; m jsonb; k text;
  base_prop text[] := array['Recepción','Evaluación','Caso de Negocio','Aprobación']; base_prj text[] := array['Planificación','Ejecución','Transición','Cierre'];
begin
  if public.apih_rol() is distinct from 'admin' then raise exception 'APIH: solo Administra cambia la metodología' using errcode = '42501'; end if;
  if coalesce(p_accion, '') not in ('renombrar','eliminar','restablecer') then perform public.apih_err('acción inválida', 'accion'); end if;
  if p_accion <> 'restablecer' and (coalesce(p_de, '') = '' or coalesce(p_a, '') = '') then perform public.apih_err('indica la fase actual y la nueva', 'fase'); end if;
  -- primero la configuración, en la misma transacción; si ya trae el nombre nuevo no hay nada que renombrar
  if p_accion = 'renombrar' then
    cfg := public.apih_cfg(); m := cfg -> 'metodo';
    if coalesce((m -> 'fasesProp') ? p_de, false) or coalesce((m -> 'fasesPrj') ? p_de, false) then
      if exists (select 1 from jsonb_array_elements_text(coalesce(m -> 'fasesProp', '[]') || coalesce(m -> 'fasesPrj', '[]')) x where x <> p_de and lower(x) = lower(p_a)) then
        perform public.apih_err('ya existe una fase con ese nombre', 'fase'); end if;
      foreach k in array array['fasesProp','fasesPrj'] loop
        if jsonb_typeof(m -> k) = 'array' then
          m := m || jsonb_build_object(k, (select coalesce(jsonb_agg(case when x = p_de then p_a else x end order by n), '[]') from jsonb_array_elements_text(m -> k) with ordinality e(x, n)));
        end if;
      end loop;
      v := public.apih_renombrar_clave(m -> 'faseDesc', p_de, p_a); if v is not null then m := m || jsonb_build_object('faseDesc', v); end if;
      if jsonb_typeof(m -> 'tipos') = 'array' then
        m := m || jsonb_build_object('tipos', (select coalesce(jsonb_agg(case when jsonb_typeof(t -> 'hitos') = 'array' then t || jsonb_build_object('hitos',
                 (select coalesce(jsonb_agg(case when h ->> 'fase' = p_de then h || jsonb_build_object('fase', p_a) else h end order by hn), '[]') from jsonb_array_elements(t -> 'hitos') with ordinality eh(h, hn)))
               else t end order by tn), '[]') from jsonb_array_elements(m -> 'tipos') with ordinality et(t, tn)));
      end if;
      k := coalesce(current_setting('apih.interno', true), 'off');
      perform set_config('apih.interno', 'on', true);
      delete from public.registros where lista = 'APIH_Config' and left(id, 4) = 'cfg#';
      update public.registros set datos = 'p1.' || (cfg || jsonb_build_object('metodo', m))::text where lista = 'APIH_Config' and id = 'cfg';
      perform set_config('apih.interno', k, true);
    end if;
  end if;
  for r in select * from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas') and left(substr(datos, 4), 1) = '{' order by lista, id loop
    j := substr(r.datos, 4)::jsonb; j0 := j; prop := r.lista = 'APIH_Propuestas' or j ->> 'tipo' = 'Propuesta';
    if p_accion = 'renombrar' then
      if j ->> 'fase' = p_de then j := j || jsonb_build_object('fase', p_a); end if;
      if jsonb_typeof(j -> 'subfases') = 'array' then
        j := j || jsonb_build_object('subfases', (select jsonb_agg(case when jsonb_typeof(s) = 'object' and s ->> 'fase' = p_de then s || jsonb_build_object('fase', p_a) else s end order by n) from jsonb_array_elements(j -> 'subfases') with ordinality e(s, n)));
      end if;
      v := public.apih_renombrar_clave(j -> 'faseNota', p_de, p_a); if v is not null then j := j || jsonb_build_object('faseNota', v); end if;
      v := public.apih_renombrar_clave(j -> 'fasesFechas', p_de, p_a); if v is not null then j := j || jsonb_build_object('fasesFechas', v); end if;
    elsif p_accion = 'eliminar' then
      if j ->> 'fase' = p_de then perform public.apih_err('hay iniciativas en «' || p_de || '»: muévelas de fase antes de eliminarla', 'fase'); end if;
    else
      f := j ->> 'fase';
      if f is not null and not f = any(case when prop then base_prop else base_prj end) then j := j || jsonb_build_object('fase', case when prop then 'Evaluación' else 'Ejecución' end); end if;
    end if;
    if j is distinct from j0 then perform public.apih_escribir_cmd(r.lista, r.id, j); ni := ni + 1; end if;
  end loop;
  for r in select * from public.registros where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' order by id loop
    j := substr(r.datos, 4)::jsonb; f := j ->> 'fase';
    if (p_accion = 'restablecer' and coalesce(f, '') <> '' and not f = any(base_prop || base_prj)) or (p_accion <> 'restablecer' and f = p_de) then
      perform public.apih_escribir_cmd('APIH_Hitos', r.id, j || jsonb_build_object('fase', case when p_accion = 'restablecer' then '' else p_a end)); nh := nh + 1;
    end if;
  end loop;
  if ni + nh > 0 then perform public.apih_bitacora_cmd(null, 'Cambio', 'Metodología: ' || p_accion || case when coalesce(p_de, '') <> '' then ' «' || p_de || '»' else '' end
      || case when coalesce(p_a, '') <> '' then ' → «' || p_a || '»' else '' end || ' (' || ni || ' iniciativas, ' || nh || ' hitos)'); end if;
  return jsonb_build_object('iniciativas', ni, 'hitos', nh);
end $$;
