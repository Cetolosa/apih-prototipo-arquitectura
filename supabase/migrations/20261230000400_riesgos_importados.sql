-- H50: la importación no duplica riesgos abiertos del mismo proyecto con la misma descripción.
create or replace function public.apih_importar_proyecto(p_ini text, p_archivo jsonb, p_simular boolean default false) returns jsonb language plpgsql security definer set search_path = public as
$$
declare
  ir public.registros; i jsonb; o jsonb; t text; m text[]; es_prop boolean; fs text[]; hoy date := public.apih_hoy();
  ficha text[] := array['titulo','desc','bc','sponsor','lider','negocio','categoria','resumen','logros','proximos','issue','riesgoTxt','avance','presupuesto','gastado','beneficio','inicioPlan','finPlan','finEst','rag','prioridad','moneda'];
  kh text[] := array['nombre','fase','resp','fecha','fechaReal','cat','desc','subfase','completado'];
  kr text[] := array['desc','cat','prob','imp','estado','dueno','fIdent','fRev','mit'];
  ks text[] := array['nombre','fase','inicio','fin','resp','desc'];
  pf jsonb; dI jsonb := '{}'::jsonb; k text; v jsonb; omitidos text[] := '{}'; notas text[] := '{}'; ftx text[] := '{}'; fn jsonb; cam boolean := false;
  ip text; fp text; bloqueo text; pasos jsonb := '[]'::jsonb; x jsonb; ex jsonb; d jsonb; c text[]; h0 jsonb[]; r0 jsonb[]; nw jsonb; subs0 jsonb;
  p jsonb; ok int := 0; errores text[] := '{}'; cambios text[] := '{}'; malos text[]; nfil int;
begin
  ir := public.apih_puede_ini(p_ini); i := substr(ir.datos, 4)::jsonb;
  if public.apih_solo_lectura() then raise exception 'APIH: tu rol no permite editar este proyecto' using errcode = '42501'; end if;
  -- el archivo: objeto, o texto (también dentro de un bloque ```json)
  if jsonb_typeof(p_archivo) = 'object' then o := p_archivo;
  elsif jsonb_typeof(p_archivo) = 'string' then
    t := btrim(p_archivo #>> '{}'); m := regexp_match(t, '```(?:json)?\s*([\s\S]*?)```'); if m is not null then t := btrim(m[1]); end if;
    begin o := t::jsonb; exception when others then o := null; end;
    if jsonb_typeof(o) is distinct from 'object' then perform public.apih_err('el archivo no es un JSON válido', ''); end if;
  else perform public.apih_err('falta el archivo', ''); end if;
  if o ->> 'formato' is distinct from 'apih-proyecto-archivo' then perform public.apih_err('no es un archivo apih-proyecto-archivo', ''); end if;
  if o ->> 'proyecto_id' is distinct from p_ini then perform public.apih_err('el archivo es de ' || coalesce(o ->> 'proyecto_id', '—') || ', no de ' || p_ini, ''); end if;
  es_prop := ir.lista = 'APIH_Propuestas'; fs := public.apih_fases(es_prop);
  nfil := coalesce(jsonb_array_length(case when jsonb_typeof(o -> 'hitos') = 'array' then o -> 'hitos' end), 0) + coalesce(jsonb_array_length(case when jsonb_typeof(o -> 'riesgos') = 'array' then o -> 'riesgos' end), 0)
        + coalesce(jsonb_array_length(case when jsonb_typeof(o -> 'subfases') = 'array' then o -> 'subfases' end), 0);
  if nfil > 2000 then perform public.apih_err('el archivo supera 2000 filas', ''); end if;

  -- 1) ficha y notas de fase
  pf := case when jsonb_typeof(o -> 'proyecto') = 'object' then o -> 'proyecto' else '{}'::jsonb end;
  for k, v in select * from jsonb_each(pf) loop
    if not k = any(ficha) then omitidos := omitidos || ('Campo no editable por esta vía: ' || k); continue; end if;
    if k = any(array['presupuesto', 'gastado', 'beneficio', 'ahorroReal']) and not public.apih_ve_montos() then omitidos := omitidos || ('Campo sin permiso de montos: ' || k); continue; end if;
    if not public.apih_igual(i -> k, v) then dI := dI || jsonb_build_object(case when k = 'avance' then 'avanceManual' else k end, v); ftx := ftx || (k || ': ' || public.apih_ver(i -> k) || ' → ' || public.apih_ver(v)); end if;
  end loop;
  ip := coalesce(case when pf ? 'inicioPlan' then pf ->> 'inicioPlan' else i ->> 'inicioPlan' end, ''); fp := coalesce(case when pf ? 'finPlan' then pf ->> 'finPlan' else i ->> 'finPlan' end, '');
  if ip <> '' and fp <> '' and fp < ip then bloqueo := 'finPlan es anterior a inicioPlan: no se aplica nada hasta corregir el archivo'; end if;
  if jsonb_typeof(o -> 'notas_de_fase') = 'object' then
    fn := case when jsonb_typeof(i -> 'faseNota') = 'object' then i -> 'faseNota' else '{}'::jsonb end;
    for k, v in select * from jsonb_each(o -> 'notas_de_fase') loop
      if not k = any(fs) then omitidos := omitidos || ('Nota de fase: «' || k || '» no es una fase de ' || case when es_prop then 'propuesta' else 'proyecto' end); continue; end if;
      if jsonb_typeof(v) <> 'string' then omitidos := omitidos || ('Nota de fase ' || k || ': texto inválido'); continue; end if;
      if coalesce(fn ->> k, '') = btrim(v #>> '{}') then continue; end if;
      fn := case when btrim(v #>> '{}') <> '' then fn || jsonb_build_object(k, btrim(v #>> '{}')) else fn - k end; cam := true; notas := notas || ('Nota de fase ' || k);
    end loop;
    if cam then dI := dI || jsonb_build_object('faseNota', fn); end if;
  end if;
  if dI <> '{}'::jsonb then pasos := pasos || jsonb_build_object('t', 'ficha', 'tx', 'ficha', 'cam', to_jsonb(ftx || notas), 'd', dI); end if;

  -- 2) subfases
  subs0 := case when jsonb_typeof(i -> 'subfases') = 'array' then i -> 'subfases' else '[]'::jsonb end;
  for x in select e from jsonb_array_elements(case when jsonb_typeof(o -> 'subfases') = 'array' then o -> 'subfases' else '[]'::jsonb end) e loop
    if jsonb_typeof(x) <> 'object' or jsonb_typeof(x -> 'nombre') <> 'string' then omitidos := omitidos || 'Subfase sin nombre válido'::text; continue; end if;
    select s into ex from jsonb_array_elements(subs0) s where (coalesce(x ->> 'id', '') <> '' and s ->> 'id' = x ->> 'id') or (s ->> 'fase' = x ->> 'fase' and public.apih_norm(s ->> 'nombre') = public.apih_norm(x ->> 'nombre')) limit 1;
    d := public.apih_sub(x, ks);
    if ex is not null and not exists (select 1 from jsonb_each(d) e(k2, v2) where not public.apih_igual(ex -> k2, v2)) then continue; end if;
    t := case when ex is not null then 'Subfase ' || (ex ->> 'nombre') || ': ' else 'Subfase NUEVA: ' end || (x ->> 'nombre') || ' · ' || coalesce(x ->> 'fase', '');
    pasos := pasos || jsonb_build_object('t', 'subfase', 'tx', t, 'cam', jsonb_build_array(t), 'id', ex ->> 'id', 'd', coalesce(ex, '{}'::jsonb) || d);
  end loop;

  -- 3) hitos
  select coalesce(array_agg(substr(datos, 4)::jsonb), '{}') into h0 from public.registros where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'ini' = p_ini;
  for x in select e from jsonb_array_elements(case when jsonb_typeof(o -> 'hitos') = 'array' then o -> 'hitos' else '[]'::jsonb end) e loop
    if jsonb_typeof(x) <> 'object' then continue; end if;
    d := public.apih_sub(x, kh);
    if coalesce(x ->> 'id', '') <> '' then
      select y into ex from unnest(h0) y where y ->> 'id' = x ->> 'id' limit 1;
      if ex is null then omitidos := omitidos || ('Hito ' || (x ->> 'id') || ' no pertenece a este proyecto'); continue; end if;
      c := public.apih_difs(ex, d); if cardinality(c) = 0 then continue; end if;
      t := 'Hito ' || (x ->> 'id') || ': ' || array_to_string(c, '; ');
      pasos := pasos || jsonb_build_object('t', 'hito', 'tx', 'hito ' || (x ->> 'id'), 'cam', jsonb_build_array(t), 'id', x ->> 'id', 'd', d, 'fase', coalesce(d ->> 'fase', ex ->> 'fase'));
    else
      if jsonb_typeof(x -> 'nombre') = 'string' and exists (select 1 from unnest(h0) y where public.apih_norm(y ->> 'nombre') = public.apih_norm(x ->> 'nombre')) then
        omitidos := omitidos || ('Hito nuevo «' || (x ->> 'nombre') || '» ya existe (se omite)'); continue; end if;
      nw := jsonb_build_object('ini', p_ini, 'fase', i ->> 'fase', 'resp', coalesce(i ->> 'lider', ''), 'completado', false) || d;
      pasos := pasos || jsonb_build_object('t', 'hito', 'tx', 'hito nuevo «' || public.apih_ver(x -> 'nombre') || '»', 'cam', jsonb_build_array('Hito NUEVO: ' || public.apih_ver(x -> 'nombre') || ' · ' || coalesce(nw ->> 'fase', '') || ' · ' || public.apih_ver(x -> 'fecha')), 'id', null, 'd', nw, 'fase', nw ->> 'fase');
    end if;
  end loop;

  -- 4) riesgos
  select coalesce(array_agg(substr(datos, 4)::jsonb), '{}') into r0 from public.registros where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'ini' = p_ini;
  for x in select e from jsonb_array_elements(case when jsonb_typeof(o -> 'riesgos') = 'array' then o -> 'riesgos' else '[]'::jsonb end) e loop
    if jsonb_typeof(x) <> 'object' then continue; end if;
    d := public.apih_sub(x, kr);
    if coalesce(x ->> 'id', '') <> '' then
      select y into ex from unnest(r0) y where y ->> 'id' = x ->> 'id' limit 1;
      if ex is null then omitidos := omitidos || ('Riesgo ' || (x ->> 'id') || ' no pertenece a este proyecto'); continue; end if;
      c := public.apih_difs(ex, d); if cardinality(c) = 0 then continue; end if;
      pasos := pasos || jsonb_build_object('t', 'riesgo', 'tx', 'riesgo ' || (x ->> 'id'), 'cam', jsonb_build_array('Riesgo ' || (x ->> 'id') || ': ' || array_to_string(c, '; ')), 'id', x ->> 'id', 'd', d);
    else
      nw := jsonb_build_object('ini', p_ini, 'dueno', coalesce(i ->> 'lider', ''), 'fIdent', hoy::text, 'fRev', (hoy + 30)::text) || d;
      pasos := pasos || jsonb_build_object('t', 'riesgo', 'tx', 'riesgo nuevo «' || left(public.apih_ver(x -> 'desc'), 30) || '»',
        'cam', jsonb_build_array('Riesgo NUEVO: ' || public.apih_ver(x -> 'desc') || ' · ' || public.apih_ver(coalesce(x -> 'prob', '3')) || '×' || public.apih_ver(coalesce(x -> 'imp', '3'))), 'id', null, 'd', nw);
    end if;
  end loop;

  if bloqueo is not null then
    return jsonb_build_object('vistaPrevia', coalesce(p_simular, false), 'bloqueo', bloqueo, 'cambios', coalesce((select jsonb_agg(c2) from jsonb_array_elements(pasos) p2, jsonb_array_elements_text(p2 -> 'cam') c2), '[]'::jsonb), 'omitidos', to_jsonb(omitidos), 'ok', 0, 'errores', '[]'::jsonb);
  end if;

  -- 5) aplicar (o simular): cada paso con su punto de restauración; la simulación deshace todo al final
  begin
    for p in select e from jsonb_array_elements(pasos) e loop
      begin
        if p ->> 't' = 'ficha' then
          begin perform public.apih_guardar_iniciativa(p_ini, null, p -> 'd');
          exception when others then
            malos := '{}';
            for k, v in select * from jsonb_each(p -> 'd') loop
              begin perform public.apih_guardar_iniciativa(p_ini, null, jsonb_build_object(k, v)); exception when others then malos := malos || (k || ': ' || public.apih_sin_prefijo(sqlerrm)); end;
            end loop;
            if cardinality(malos) = (select count(*) from jsonb_object_keys(p -> 'd')) then raise exception '%', array_to_string(malos, ' | '); end if;
            omitidos := omitidos || (select array_agg('Ficha ' || y) from unnest(malos) y);
          end;
        elsif p ->> 't' = 'subfase' then perform public.apih_guardar_subfase(p_ini, p ->> 'id', p -> 'd');
        elsif p ->> 't' = 'hito' then
          d := p -> 'd'; if d ? 'subfase' then d := d || jsonb_build_object('subfase', public.apih_sf_ref(p_ini, d ->> 'subfase', p ->> 'fase')); end if;
          perform public.apih_guardar_hito(p ->> 'id', d);
        -- identidad de un riesgo nuevo: proyecto + descripción, entre los no cerrados (guardados y ya aplicados de este archivo)
        elsif p ->> 'id' is null and jsonb_typeof(p -> 'd' -> 'desc') = 'string' and exists (select 1 from public.registros q where q.lista = 'APIH_Riesgos' and left(substr(q.datos, 4), 1) = '{'
              and substr(q.datos, 4)::jsonb ->> 'ini' = p_ini and coalesce(substr(q.datos, 4)::jsonb ->> 'estado', '') <> 'Cerrado' and public.apih_norm(substr(q.datos, 4)::jsonb ->> 'desc') = public.apih_norm(p -> 'd' ->> 'desc')) then
          omitidos := omitidos || ('Riesgo «' || left(p -> 'd' ->> 'desc', 60) || '» ya existe (se omite)'); continue;
        else perform public.apih_guardar_riesgo(p ->> 'id', p -> 'd'); end if;
        ok := ok + 1; cambios := cambios || array(select jsonb_array_elements_text(p -> 'cam'));
      exception when others then errores := errores || (p ->> 'tx' || ': ' || public.apih_sin_prefijo(sqlerrm));
      end;
    end loop;
    if coalesce(p_simular, false) then raise exception using errcode = 'P0099', message = 'apih: vista previa'; end if;
  exception when sqlstate 'P0099' then null;   -- deshace todo lo aplicado en la vista previa
  end;
  if coalesce(p_simular, false) then
    return jsonb_build_object('vistaPrevia', true, 'bloqueo', null, 'cambios', to_jsonb(cambios), 'omitidos', to_jsonb(omitidos || errores), 'ok', ok, 'errores', '[]'::jsonb);
  end if;
  if ok > 0 then perform public.apih_bitacora_cmd(p_ini, 'Cambio', 'Completado con archivo: ' || ok || ' cambio(s) aplicados'
      || case when cardinality(errores) + cardinality(omitidos) > 0 then ', ' || (cardinality(errores) + cardinality(omitidos)) || ' omitidos' else '' end); end if;
  return jsonb_build_object('vistaPrevia', false, 'bloqueo', null, 'cambios', to_jsonb(cambios), 'omitidos', to_jsonb(omitidos), 'ok', ok, 'errores', to_jsonb(errores));
end $$;

-- H07: el guardado de preferencias no pisa los pendientes que escriben sus propios comandos.
create or replace function public.apih_guardar_ajuste(p_clave text, p_valor jsonb) returns jsonb language plpgsql security definer set search_path = public as
$$
declare k text := btrim(coalesce(p_clave, '')); t text := jsonb_typeof(p_valor); r int[]; e record; prev text; cur_sem jsonb; mio jsonb;
begin
  if public.apih_rol() is null then raise exception 'APIH: sin acceso' using errcode = '42501'; end if;
  if k !~ '^(cfg|ptema|eventos|pres|ptpl|seq|cfgU:[^[:space:]]{3,200}|psnap:[A-Za-z0-9_.-]{1,60})$' then perform public.apih_err('clave de configuración no válida', 'p_clave'); end if;
  if not public.apih_puede_config(k) then raise exception 'APIH: sin permiso para guardar «%»', k using errcode = '42501'; end if;
  if k like 'psnap:%' and public.apih_rol() <> 'admin' and exists (select 1 from public.registros where lista = 'APIH_Config' and id = k and propietario is distinct from public.apih_email()) then
    raise exception 'APIH: sin permiso para guardar «%» (es de otra persona)', k using errcode = '42501'; end if;   -- las presentaciones congeladas son de su dueña
  if p_valor is null or length(p_valor::text) > 2000000 then perform public.apih_err('el valor es demasiado grande (máximo 2 MB)', 'p_valor'); end if;
  if k in ('cfg', 'ptema', 'seq') or k like 'psnap:%' then
    if t is distinct from 'object' then perform public.apih_err('«' || k || '» debe ser un objeto', 'p_valor'); end if;
  elsif k like 'cfgU:%' then
    if t is distinct from 'object' or jsonb_typeof(p_valor -> 'v') is distinct from 'object' or jsonb_typeof(p_valor -> 'n') is distinct from 'string' then perform public.apih_err('la preferencia personal debe traer nombre (n) y valores (v)', 'p_valor'); end if;
  elsif t not in ('array', 'object') then perform public.apih_err('«' || k || '» debe ser una lista o un objeto', 'p_valor');
  end if;
  if k = 'cfg' then
    for e in select key, value from jsonb_each(p_valor) loop
      r := public.apih_cfg_rango(e.key);
      if r is not null and jsonb_typeof(e.value) <> 'null' then
        if jsonb_typeof(e.value) <> 'number' or (e.value #>> '{}')::numeric < r[1] or (e.value #>> '{}')::numeric > r[2] then
          perform public.apih_err('«' || e.key || '» debe ser un número entre ' || r[1] || ' y ' || r[2], 'cfg.' || e.key); end if;
      end if;
    end loop;
    if p_valor ? 'areas' and jsonb_typeof(p_valor -> 'areas') <> 'array' then perform public.apih_err('«areas» debe ser una lista', 'cfg.areas'); end if;
    if p_valor ? 'atencion' and jsonb_typeof(p_valor -> 'atencion') <> 'null' then
      if jsonb_typeof(p_valor -> 'atencion') <> 'array' or jsonb_array_length(p_valor -> 'atencion') not between 1 and 6
         or exists (select 1 from jsonb_array_elements(p_valor -> 'atencion') x where jsonb_typeof(x) <> 'object' or length(btrim(coalesce(x ->> 'n', ''))) not between 1 and 60 or coalesce(x ->> 'c', '') !~ '^#[0-9A-Fa-f]{6}$') then
        perform public.apih_err('«niveles de atención» admite de 1 a 6 niveles, cada uno con nombre y color', 'cfg.atencion'); end if;
    end if;
  end if;
  -- los pendientes (sem.t) y la importancia de los pasos (sem.aj) solo los cambian sus comandos (apih_sem_poner)
  if k like 'cfgU:%' and coalesce(current_setting('apih.sem', true), 'off') <> 'on' then
    select case when left(datos, 4) = 'p1.{' then substr(datos, 4)::jsonb -> 'v' -> 'sem' end into cur_sem from public.registros where lista = 'APIH_Config' and id = k;
    if jsonb_typeof(cur_sem) = 'object' then
      mio := case when jsonb_typeof(p_valor -> 'v' -> 'sem') = 'object' then p_valor -> 'v' -> 'sem' else '{}'::jsonb end - 't' - 'aj';
      mio := mio || (select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) from jsonb_each(cur_sem) where key in ('t', 'aj'));
      p_valor := jsonb_set(p_valor, '{v,sem}', mio, true);
    end if;
  end if;
  prev := coalesce(current_setting('apih.interno', true), 'off');
  perform set_config('apih.interno', 'on', true);
  delete from public.registros where lista = 'APIH_Config' and left(id, length(k) + 1) = k || '#';   -- trozos de versiones anteriores
  if exists (select 1 from public.registros where lista = 'APIH_Config' and id = k) then
    update public.registros set datos = 'p1.' || p_valor::text where lista = 'APIH_Config' and id = k;
  else insert into public.registros(lista, id, datos) values ('APIH_Config', k, 'p1.' || p_valor::text); end if;
  perform set_config('apih.interno', prev, true);
  return jsonb_build_object('clave', k);
end $$;

create or replace function public.apih_sem_poner(p_sem jsonb) returns void language plpgsql security definer set search_path = public as
$$
declare mail text := public.apih_email(); k text := 'cfgU:' || public.apih_email(); r public.registros; cur jsonb; nom text;
begin
  if not public.apih_puede_config(k) or public.apih_rol() = 'lector' then raise exception 'APIH: sin permiso para editar tus preferencias' using errcode = '42501'; end if;
  select * into r from public.registros where lista = 'APIH_Config' and id = k;
  cur := case when found and left(r.datos, 4) = 'p1.{' then substr(r.datos, 4)::jsonb else '{}'::jsonb end;
  select coalesce(nullif(p.nombre, ''), p.email) into nom from public.perfiles p where p.email = mail;
  cur := jsonb_build_object('n', coalesce(nullif(cur ->> 'n', ''), nom),
           'v', jsonb_set(case when jsonb_typeof(cur -> 'v') = 'object' then cur -> 'v' else '{}'::jsonb end, '{sem}', p_sem, true));
  perform set_config('apih.sem', 'on', true);
  perform public.apih_guardar_ajuste(k, cur);
  perform set_config('apih.sem', 'off', true);
end $$;
