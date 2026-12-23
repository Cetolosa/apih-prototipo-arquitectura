-- Hoja de ruta de iniciativas prioritarias: marca y nivel de atención (solo Administra), texto generado y texto de la lámina.
--   apih_hoja_ruta_guardar(p_id, p_datos) → {id, nuevo}   es la ÚNICA vía que cambia «prioritaria», «atencion» y «ruta».
--   p_datos: { prioritaria?, atencion?, generado?: {campo: valor}, final?: {campo: valor}, usar?: [campos] }
--   Al volver a generar, lo que la persona editó no se pisa: el campo queda anotado en ruta.nuevo.
insert into public.apih_campos (lista, campo) values
  ('APIH_Proyectos', 'prioritaria'), ('APIH_Proyectos', 'atencion'), ('APIH_Proyectos', 'ruta'),
  ('APIH_Propuestas', 'prioritaria'), ('APIH_Propuestas', 'atencion'), ('APIH_Propuestas', 'ruta')
on conflict do nothing;

create or replace function public.apih_atenciones() returns jsonb language sql stable security definer set search_path = public as
$$ select coalesce(case when jsonb_typeof(public.apih_cfg() -> 'atencion') = 'array' and jsonb_array_length(public.apih_cfg() -> 'atencion') > 0 then public.apih_cfg() -> 'atencion' end,
                   '[{"n":"Urgencia actual","c":"#FCE4E8"},{"n":"En seguimiento prioritario","c":"#FFE9B0"}]'::jsonb) $$;

-- Valida las columnas de la lámina; devuelve solo las conocidas
create or replace function public.apih_ruta_campos(p jsonb, p_origen text) returns jsonb language plpgsql immutable as
$$ declare k text; v jsonb; b jsonb; out jsonb := '{}'::jsonb; bs jsonb;
begin
  if p is null or jsonb_typeof(p) <> 'object' then perform public.apih_err('«' || p_origen || '» debe ser un objeto', p_origen); end if;
  for k, v in select * from jsonb_each(p) loop
    if k in ('nombre', 'desc', 'foco', 'avance', 'hito', 'riesgo') then
      if jsonb_typeof(v) <> 'string' then perform public.apih_err('«' || k || '» debe ser texto', k); end if;
      if length(v #>> '{}') > 300 then perform public.apih_err('«' || k || '» admite hasta 300 caracteres', k); end if;
      out := out || jsonb_build_object(k, btrim(v #>> '{}'));
    elsif k = 'barras' then
      if jsonb_typeof(v) <> 'array' or jsonb_array_length(v) > 6 then perform public.apih_err('la línea de tiempo admite hasta 6 tramos', k); end if;
      bs := '[]'::jsonb;
      for b in select * from jsonb_array_elements(v) loop
        if jsonb_typeof(b) <> 'object' or btrim(coalesce(b ->> 't', '')) = '' or length(b ->> 't') > 80 then perform public.apih_err('cada tramo necesita un texto de hasta 80 caracteres', k); end if;
        if coalesce(b ->> 'de', '') !~ '^\d{4}-(0[1-9]|1[0-2])$' or coalesce(b ->> 'a', '') !~ '^\d{4}-(0[1-9]|1[0-2])$' or (b ->> 'a') < (b ->> 'de') then
          perform public.apih_err('cada tramo necesita meses «de» y «a» (AAAA-MM), en orden', k); end if;
        if coalesce(b ->> 'e', '') not in ('actual', 'siguiente', 'diseno', 'hito') then perform public.apih_err('el tipo de tramo es actual, siguiente, diseno o hito', k); end if;
        bs := bs || jsonb_build_array(jsonb_build_object('t', btrim(b ->> 't'), 'de', b ->> 'de', 'a', b ->> 'a', 'e', b ->> 'e'));
      end loop;
      out := out || jsonb_build_object(k, bs);
    end if;
  end loop;
  return out;
end $$;

create or replace function public.apih_hoja_ruta_guardar(p_id text, p_datos jsonb) returns jsonb language plpgsql security definer set search_path = public as
$$
declare r public.registros; i jsonb; ru jsonb; gen jsonb; fin jsonb; nuevo text[]; g jsonb; f jsonb; k text; at text; marca text[] := '{}';
begin
  if public.apih_rol() is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  r := public.apih_ini(p_id);
  if r.id is null then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002'; end if;
  perform 1 from public.registros where lista = r.lista and id = r.id for update;
  if not public.apih_edita_area(r.area) then raise exception 'APIH: sin permiso sobre el área de la iniciativa' using errcode = '42501'; end if;
  if p_datos is null or jsonb_typeof(p_datos) <> 'object' then perform public.apih_err('no hay datos que guardar', 'p_datos'); end if;
  r := public.apih_ini(p_id);
  i := substr(r.datos, 4)::jsonb;
  if (p_datos ? 'prioritaria' or p_datos ? 'atencion') and public.apih_rol() <> 'admin' then
    raise exception 'APIH: solo el rol Administra cambia la prioridad y el nivel de atención' using errcode = '42501'; end if;
  if p_datos ? 'prioritaria' then
    if jsonb_typeof(p_datos -> 'prioritaria') <> 'boolean' then perform public.apih_err('«prioritaria» es sí o no', 'prioritaria'); end if;
    if coalesce(i ->> 'prioritaria', 'false') <> (p_datos ->> 'prioritaria') then
      marca := array_append(marca, case when (p_datos ->> 'prioritaria')::boolean then 'marcada como prioritaria' else 'ya no es prioritaria' end); end if;
    i := i || jsonb_build_object('prioritaria', p_datos -> 'prioritaria');
  end if;
  if p_datos ? 'atencion' then
    at := coalesce(p_datos ->> 'atencion', '');
    if at <> '' and not exists (select 1 from jsonb_array_elements(public.apih_atenciones()) x where x ->> 'n' = at) then
      perform public.apih_err('nivel de atención no válido', 'atencion'); end if;
    if coalesce(i ->> 'atencion', '') <> at then marca := array_append(marca, 'nivel de atención: ' || coalesce(nullif(at, ''), 'sin nivel')); end if;
    i := i || jsonb_build_object('atencion', at);
  end if;
  ru := case when jsonb_typeof(i -> 'ruta') = 'object' then i -> 'ruta' else '{}'::jsonb end;
  gen := coalesce(ru -> 'gen', '{}'::jsonb); fin := coalesce(ru -> 'fin', '{}'::jsonb);
  select coalesce(array_agg(x), '{}') into nuevo from jsonb_array_elements_text(coalesce(ru -> 'nuevo', '[]'::jsonb)) x;
  if p_datos ? 'generado' then
    g := public.apih_ruta_campos(p_datos -> 'generado', 'generado');
    if g = '{}'::jsonb then perform public.apih_err('el texto generado no trae ninguna columna', 'generado'); end if;
    for k in select jsonb_object_keys(g) loop
      if not (fin ? k) or (fin -> k) is not distinct from (gen -> k) or (fin -> k) = (g -> k) then
        fin := fin || jsonb_build_object(k, g -> k); nuevo := array_remove(nuevo, k);
      elsif (gen -> k) is distinct from (g -> k) then
        nuevo := array_append(array_remove(nuevo, k), k);
      end if;
    end loop;
    gen := gen || g;
    ru := ru || jsonb_build_object('genFecha', public.apih_hoy()::text);
  end if;
  if p_datos ? 'final' then
    f := public.apih_ruta_campos(p_datos -> 'final', 'final');
    fin := fin || f;
    for k in select jsonb_object_keys(f) loop nuevo := array_remove(nuevo, k); end loop;
  end if;
  if p_datos ? 'usar' then
    for k in select jsonb_array_elements_text(p_datos -> 'usar') loop
      if gen ? k then fin := fin || jsonb_build_object(k, gen -> k); nuevo := array_remove(nuevo, k); end if;
    end loop;
  end if;
  if p_datos ?| array['generado', 'final', 'usar'] then
    i := i || jsonb_build_object('ruta', ru || jsonb_build_object('gen', gen, 'fin', fin, 'nuevo', to_jsonb(nuevo)));
  end if;
  perform public.apih_escribir_cmd(r.lista, r.id, i);
  if cardinality(marca) > 0 then perform public.apih_bitacora_cmd(r.id, 'Cambio', 'Hoja de ruta: ' || array_to_string(marca, '; ')); end if;
  return jsonb_build_object('id', r.id, 'nuevo', to_jsonb(nuevo));
end $$;

-- Las escrituras directas (sin comando) no pueden tocar estos campos
create or replace function public.apih_ruta_guarda() returns trigger language plpgsql security definer set search_path = public as
$$ declare jn jsonb; jo jsonb := '{}'::jsonb; k text;
begin
  if coalesce(current_setting('apih.interno', true), '') = 'on' or auth.jwt() is null or coalesce(auth.jwt() ->> 'role', '') = 'service_role' then return new; end if;
  begin jn := substr(new.datos, 4)::jsonb; if tg_op = 'UPDATE' then jo := substr(old.datos, 4)::jsonb; end if; exception when others then return new; end;
  foreach k in array array['prioritaria', 'atencion', 'ruta'] loop
    if (jn -> k) is distinct from (jo -> k) then raise exception 'APIH: «%» se cambia desde la hoja de ruta', k using errcode = '42501', hint = k; end if;
  end loop;
  return new;
end $$;
drop trigger if exists apih_ruta_guarda on public.registros;
create trigger apih_ruta_guarda before insert or update on public.registros for each row
  when (new.lista in ('APIH_Proyectos', 'APIH_Propuestas')) execute function public.apih_ruta_guarda();

-- Mismo comando de antes; ahora ignora los campos de la hoja de ruta
create or replace function public.apih_guardar_iniciativa(p_id text, p_tipo text, p_datos jsonb) returns jsonb language plpgsql security definer set search_path = public as
$$
declare hoy date := public.apih_hoy(); nw boolean := p_id is null or btrim(p_id) = ''; r public.registros; i0 jsonb := '{}'::jsonb; i jsonb; d jsonb;
  es_prop boolean; lst text; id_ text; area text; k text; fs text[]; nh int := 0; diffs text[] := '{}'; et text; base date;
begin
  if public.apih_rol() is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  if nw then
    if coalesce(p_tipo, '') not in ('Proyecto', 'Propuesta') then raise exception 'APIH: tipo de iniciativa inválido (%)', p_tipo using errcode = '22023'; end if;
    es_prop := p_tipo = 'Propuesta';
  else
    r := public.apih_ini(p_id);
    if r.id is null then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002'; end if;
    perform 1 from public.registros where lista = r.lista and id = r.id for update;
    if not public.apih_edita_area(r.area) then raise exception 'APIH: sin permiso sobre el área de la iniciativa' using errcode = '42501'; end if;
    i0 := substr(r.datos, 4)::jsonb; es_prop := r.lista = 'APIH_Propuestas';
  end if;
  lst := case when es_prop then 'APIH_Propuestas' else 'APIH_Proyectos' end;
  -- lo que gobiernan otros comandos o calcula el servidor no viene del formulario
  d := public.apih_limpiar(p_datos, array['id', 'tipo', 'fase', 'estado', 'estadoMotivo', 'estadoRev', 'faseDesde', 'proyecto', 'propuestaOrigen',
         'avance', 'avanceCalc', 'hist', 'fasesFechas', 'michelin', 'base', 'baseHist', 'escalada', 'snapFase', 'creada', 'actualizada', 'est', 'origen', 'legacy',
         'areaArr', 'sE', 'sV', 'sF', 'sR', 'score',
         'prioritaria', 'atencion', 'ruta']);   -- hoja de ruta: solo apih_hoja_ruta_guardar
  -- áreas: lista del formulario (areaArr) o texto; por defecto BISE
  area := case when jsonb_typeof(p_datos -> 'areaArr') = 'array' and jsonb_array_length(p_datos -> 'areaArr') > 0
               then (select string_agg(btrim(x #>> '{}'), ',') from jsonb_array_elements(p_datos -> 'areaArr') x where btrim(x #>> '{}') <> '')
               else coalesce(public.apih_txt(p_datos, 'area'), public.apih_txt(i0, 'area')) end;
  d := d || jsonb_build_object('area', coalesce(area, 'BISE'));
  if not (public.apih_edita_area(d ->> 'area') or (not nw and public.apih_areas(d ->> 'area') = public.apih_areas(public.apih_area_vis(r.area)))) then raise exception 'APIH: sin permiso sobre el área elegida' using errcode = '42501', hint = 'areaArr'; end if;
  -- puntaje de priorización de una propuesta
  if es_prop and (p_datos ? 'sE' or p_datos ? 'sV' or p_datos ? 'sF' or p_datos ? 'sR') then
    foreach k in array array['sE', 'sV', 'sF', 'sR'] loop
      if (p_datos ->> k) !~ '^[1-5]$' then perform public.apih_err('el puntaje va de 1 a 5', k); end if;
    end loop;
    d := d || jsonb_build_object('score', jsonb_build_object('estrategia', (p_datos ->> 'sE')::int, 'valor', (p_datos ->> 'sV')::int, 'esfuerzo', (p_datos ->> 'sF')::int, 'riesgo', (p_datos ->> 'sR')::int));
  end if;
  -- montos: números no negativos
  foreach k in array array['presupuesto', 'gastado', 'beneficio', 'ahorroReal'] loop
    if d ? k then
      if coalesce(d ->> k, '') = '' then d := d - k;
      elsif (d ->> k) !~ '^\d+(\.\d+)?$' then perform public.apih_err('los montos deben ser números no negativos', k);
      else d := jsonb_set(d, array[k], to_jsonb((d ->> k)::numeric)); end if;
    end if;
  end loop;
  -- avance: el servidor lo calcula; aquí solo el ajuste manual (vacío = calculado)
  if not es_prop and d ? 'avanceManual' then
    if coalesce(d ->> 'avanceManual', '') = '' then d := jsonb_set(d, '{avanceManual}', 'null');
    elsif (d ->> 'avanceManual') !~ '^\d+(\.\d+)?$' or (d ->> 'avanceManual')::numeric > 100 then perform public.apih_err('el ajuste de avance debe estar entre 0 y 100', 'avanceManual');
    else d := jsonb_set(d, '{avanceManual}', to_jsonb(round((d ->> 'avanceManual')::numeric)::int)); end if;
  elsif es_prop then d := d - 'avanceManual'; end if;
  i := i0 || d;
  if public.apih_txt(i, 'titulo') is null then perform public.apih_err('el título es obligatorio', 'titulo'); end if;
  if public.apih_txt(i, 'lider') is null then perform public.apih_err('indica el líder o responsable', 'lider'); end if;
  if nw and not es_prop and public.apih_txt(i, 'motivoAlta') is null then perform public.apih_err('indica el motivo de la creación directa (sin propuesta previa)', 'motivoAlta'); end if;
  if public.apih_txt(i, 'inicioPlan') is not null and public.apih_txt(i, 'finPlan') is not null and (i ->> 'finPlan')::date < (i ->> 'inicioPlan')::date then
    perform public.apih_err('el fin plan no puede ser anterior al inicio', 'finPlan'); end if;
  -- dependencias: iniciativas existentes, sin la propia y sin ciclos
  if jsonb_typeof(i -> 'deps') = 'array' then
    if exists (select 1 from jsonb_array_elements(i -> 'deps') x where (x #>> '{}') = coalesce(p_id, '') or public.apih_ini(x #>> '{}') is null or (public.apih_ini(x #>> '{}')).id is null) then
      perform public.apih_err('una dependencia no existe o es la misma iniciativa', 'deps'); end if;
    if not nw and public.apih_ciclo_deps(p_id, i -> 'deps') then perform public.apih_err('las dependencias generan un ciclo', 'deps'); end if;
  else i := i || jsonb_build_object('deps', '[]'::jsonb); end if;
  i := i || jsonb_build_object('finEst', case when es_prop then null else coalesce(i -> 'finEst', i -> 'finPlan') end, 'actualizada', hoy::text);
  -- si cambia el rango del proyecto, las fechas de sus fases se reescalan aquí (si no, las fases guardadas devolverían el rango anterior)
  if not nw and not es_prop and ((i ->> 'inicioPlan') is distinct from (i0 ->> 'inicioPlan') or (i ->> 'finPlan') is distinct from (i0 ->> 'finPlan')) then
    i := public.apih_set_rango_plan(i, coalesce(i ->> 'inicioPlan', ''), coalesce(i ->> 'finPlan', ''), public.apih_fases(false)); end if;
  if nw then
    fs := public.apih_fases(es_prop);
    i := jsonb_build_object('tipo', case when es_prop then 'Propuesta' else 'Proyecto' end, 'legacy', '', 'creada', hoy::text, 'faseDesde', hoy::text, 'origen', 'usuario',
           'est', '[]'::jsonb, 'hist', '[]'::jsonb, 'tags', '[]'::jsonb, 'rec', null, 'folio', '', 'oc', '', 'ahorroReal', 0, 'inicioReal', null,
           'estado', case when es_prop then 'Vigente' else 'En curso' end, 'propuestaOrigen', null, 'estadoMotivo', '', 'estadoRev', null,
           'rag', 'Verde', 'prioridad', 'Media', 'avance', 0, 'gastado', 0, 'proyecto', null, 'fase', fs[1]) || i;
    id_ := public.apih_nuevo_id(lst, case when es_prop then 'PROP' else 'PRJ' end);
  else
    id_ := p_id;
    -- marcas de «estimado» (est) que siguen valiendo: las de campos que no cambiaron
    i := i || jsonb_build_object('est', coalesce((select jsonb_agg(x) from jsonb_array_elements(case when jsonb_typeof(i0 -> 'est') = 'array' then i0 -> 'est' else '[]'::jsonb end) x
                                                 where x #>> '{}' <> 'all' and (i0 -> (x #>> '{}')) is not distinct from (i -> (x #>> '{}'))), '[]'::jsonb));
    foreach k in array array['rag', 'prioridad', 'lider', 'finPlan', 'finEst', 'presupuesto'] loop
      if (i0 -> k) is distinct from (i -> k) then
        diffs := array_append(diffs, (case k when 'rag' then 'RAG' when 'prioridad' then 'Prioridad' when 'lider' then 'Líder' when 'finPlan' then case when es_prop then 'Fecha objetivo' else 'Fin plan' end
                                  when 'finEst' then 'Fin estimado' else case when es_prop then 'Costo estimado' else 'Presupuesto' end end)
                            || ': ' || coalesce(i0 ->> k, '—') || ' → ' || coalesce(i ->> k, '—'));
      end if;
    end loop;
  end if;
  perform public.apih_escribir(lst, id_, i);
  -- plantilla del tipo: al crear, o al elegir un tipo en una iniciativa sin hitos
  if public.apih_txt(i, 'tipoIni') is not null and (nw or ((i0 ->> 'tipoIni') is distinct from (i ->> 'tipoIni')
       and not exists (select 1 from public.registros where lista = 'APIH_Hitos' and substr(datos, 4)::jsonb ->> 'ini' = id_))) then
    base := case when es_prop then hoy else coalesce(public.apih_fecha(i, 'inicioPlan'), hoy) end;
    nh := public.apih_plantilla_hitos(id_, i ->> 'tipoIni', public.apih_fases(es_prop), base, i ->> 'lider');
  end if;
  et := case when nw then (case when nh > 0 then '[' || nh || ' hitos precargados del tipo «' || (i ->> 'tipoIni') || '»] ' else '' end)
                          || case when es_prop then 'Propuesta creada: ' else 'Proyecto creado directamente: ' end || (i ->> 'titulo')
                          || coalesce(' — ' || public.apih_txt(i, 'motivoAlta'), '')
             when cardinality(diffs) > 0 then 'Actualizada: ' || array_to_string(diffs, '; ')
             else 'Ficha actualizada' end;
  perform public.apih_bitacora_cmd(id_, 'Cambio', et);
  return jsonb_build_object('id', id_, 'hitosPlantilla', nh);
end $$;

-- Ajustes: valida también la lista de niveles de atención
create or replace function public.apih_guardar_ajuste(p_clave text, p_valor jsonb) returns jsonb language plpgsql security definer set search_path = public as
$$
declare k text := btrim(coalesce(p_clave, '')); t text := jsonb_typeof(p_valor); r int[]; e record; prev text;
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
  prev := coalesce(current_setting('apih.interno', true), 'off');
  perform set_config('apih.interno', 'on', true);
  delete from public.registros where lista = 'APIH_Config' and left(id, length(k) + 1) = k || '#';   -- trozos de versiones anteriores
  if exists (select 1 from public.registros where lista = 'APIH_Config' and id = k) then
    update public.registros set datos = 'p1.' || p_valor::text where lista = 'APIH_Config' and id = k;
  else insert into public.registros(lista, id, datos) values ('APIH_Config', k, 'p1.' || p_valor::text); end if;
  perform set_config('apih.interno', prev, true);
  return jsonb_build_object('clave', k);
end $$;
revoke all on function public.apih_guardar_ajuste(text, jsonb) from public, anon;
grant execute on function public.apih_guardar_ajuste(text, jsonb) to authenticated;

revoke all on function public.apih_hoja_ruta_guardar(text, jsonb), public.apih_atenciones(), public.apih_ruta_campos(jsonb, text), public.apih_ruta_guarda(), public.apih_guardar_iniciativa(text, text, jsonb) from public, anon, authenticated;
grant execute on function public.apih_hoja_ruta_guardar(text, jsonb), public.apih_guardar_iniciativa(text, text, jsonb) to authenticated;
