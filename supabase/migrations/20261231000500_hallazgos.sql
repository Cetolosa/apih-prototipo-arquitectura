-- =====================================================================================
-- Entrega 4.1 · Hallazgos R1, R2, R3, R5 y R7 de la revisión independiente (I01, I02, I04, I05): paridad con el Corporativo.
--   R1 editar una solicitud de cambio es un comando del servidor (antes solo cambiaba la memoria del navegador)
--   R2 importar iniciativas: todo dato del archivo se aplica o se informa; el estado se respeta o la iniciativa no entra
--   R3 un área en uso no se quita aunque esté combinada («A,B») o asignada a una persona activa
--   R5 eliminar o restablecer una fase no fusiona subfases homónimas
--   R7 carga por lote: la fila repetida se informa como repetida, no como cambio de otra persona
-- Parte de las definiciones vigentes; se puede repetir.
-- =====================================================================================
create or replace function pg_temp.parche(fn text, viejo text, nuevo text) returns void language plpgsql as
$$ declare d text := pg_get_functiondef(fn::regprocedure);
begin
  if position(viejo in d) = 0 then raise exception 'parche no aplicable en %: %', fn, viejo; end if;
  execute replace(d, viejo, nuevo);
end $$;

-- ---------- R3: catálogos en uso ----------
select pg_temp.parche('public.apih_cfg_en_uso()', $a$else r.lista <> 'APIH_Hitos' and r.j ->> q.k = q.v end;$a$,
  $b$when q.k = 'area' then r.lista <> 'APIH_Hitos' and q.v = any (public.apih_areas(r.j ->> 'area'))
       else r.lista <> 'APIH_Hitos' and r.j ->> q.k = q.v end;
    if q.k = 'area' then
      declare np int;
      begin
        select count(*) into np from public.perfiles p where p.activo and q.v = any (p.areas);
        if n + np > 0 then
          perform public.apih_err('no se puede quitar el área «' || q.v || '»: la usan ' || concat_ws(' y ', case when n > 0 then n || ' registro(s)' end, case when np > 0 then np || ' persona(s) con esa área asignada' end) || '; cámbialos antes', q.campo);
        end if;
        continue;
      end;
    end if;$b$);

-- ---------- R5: subfases homónimas ----------
select pg_temp.parche('public.apih_migrar_fase(jsonb,text,text)', $a$begin
  if jsonb_typeof(j -> 'subfases')$a$,
  $b$begin
  -- dos subfases con el mismo nombre no pueden quedar en una fase: serían indistinguibles
  if jsonb_typeof(j -> 'subfases') = 'array' then
    select s ->> 'nombre' into v_txt from jsonb_array_elements(j -> 'subfases') s where s ->> 'fase' = de
       and exists (select 1 from jsonb_array_elements(j -> 'subfases') t where t ->> 'fase' = a and public.apih_norm(t ->> 'nombre') = public.apih_norm(s ->> 'nombre')) limit 1;
    if found then
      perform public.apih_err('en «' || coalesce(nullif(j ->> 'titulo', ''), j ->> 'id') || '» hay una subfase «' || v_txt || '» en «' || de || '» y otra en «' || a || '»: renombra una antes de continuar', 'fase'); end if;
  end if;
  if jsonb_typeof(j -> 'subfases')$b$);
-- la unicidad se exige al crear, renombrar o mover: datos ya repetidos siguen siendo editables
select pg_temp.parche('public.apih_guardar_subfase__i(text,text,jsonb)', $a$if exists (select 1 from jsonb_array_elements(subs) e where e ->> 'id' is distinct from p_id$a$,
  $b$if (ex is null or ex ->> 'fase' is distinct from fase or public.apih_norm(ex ->> 'nombre') <> public.apih_norm(nom)) and exists (select 1 from jsonb_array_elements(subs) e where e ->> 'id' is distinct from p_id$b$);

-- ---------- R7: el control de fila repetida va antes que el de cambios ajenos (como en el Corporativo) ----------
do $do$
declare d text := pg_get_functiondef('public.apih_cargar_lote(text,text,jsonb,boolean)'::regprocedure); a int; b int; bloque text;
  ancla constant text := $a$case k
          when 'ini'  then r := public.apih_guardar_iniciativa(id_, null, datos);$a$;
begin
  a := position($a$if jsonb_typeof(it -> 'antes') = 'object' then$a$ in d); b := position($a$if id_ is not null then   -- la segunda fila$a$ in d);
  if a = 0 or b = 0 or position(ancla in d) = 0 then raise exception 'parche no aplicable en apih_cargar_lote'; end if;
  if a < b then
    bloque := substr(d, a, b - a);
    d := replace(d, bloque, '');
    execute replace(d, ancla, bloque || ancla);
  end if;
end $do$;

-- ---------- R2: importar iniciativas ----------
create or replace function public.apih_estado_pide_motivo(e text) returns boolean language sql immutable as
$$ select e = any (array['En espera', 'Pausado', 'Stand By', 'Rechazada', 'Retirada', 'Cancelado']) $$;
create or replace function public.apih_estado_pide_rev(e text) returns boolean language sql immutable as
$$ select e = any (array['En espera', 'Pausado']) $$;
select pg_temp.parche('public.apih_transicion__i(text,text,text,text,date,boolean,text,boolean)', $a$necesita_mot := p_estado = any(array['En espera', 'Pausado', 'Stand By', 'Rechazada', 'Retirada', 'Cancelado']);$a$, $b$necesita_mot := public.apih_estado_pide_motivo(p_estado);$b$);
select pg_temp.parche('public.apih_transicion__i(text,text,text,text,date,boolean,text,boolean)', $a$necesita_rev := p_estado = any(array['En espera', 'Pausado']);$a$, $b$necesita_rev := public.apih_estado_pide_rev(p_estado);$b$);

-- el estado del archivo se respeta o la iniciativa no entra: entrar como activa una pausada o cerrada alteraría las cifras
create or replace function public.apih_imp_estado(x jsonb, es_prop boolean) returns jsonb language plpgsql immutable as
$$ declare e text := btrim(coalesce(x ->> 'estado', '')); motivo text := btrim(coalesce(x ->> 'estadoMotivo', '')); rev jsonb := public.apih_imp_fec(x -> 'estadoRev');
begin
  if e = '' or e = (case when es_prop then 'Vigente' else 'En curso' end) then return '{}'::jsonb; end if;
  if not e = any (case when es_prop then array['Vigente', 'En espera', 'Stand By', 'Rechazada', 'Retirada'] else array['En curso', 'Pausado', 'Stand By', 'Cancelado'] end) then
    raise exception 'APIH: el estado «%» no se puede fijar al importar: quita «estado» y cámbialo en la app, que valida sus condiciones', left(e, 40) using errcode = '22023'; end if;
  if public.apih_estado_pide_motivo(e) and motivo = '' then raise exception 'APIH: el estado «%» necesita «estadoMotivo»: agrégalo y vuelve a importar', e using errcode = '22023'; end if;
  if public.apih_estado_pide_rev(e) and rev is null then raise exception 'APIH: el estado «%» necesita «estadoRev» (fecha de revisión AAAA-MM-DD): agrégala y vuelve a importar', e using errcode = '22023'; end if;
  return jsonb_strip_nulls(jsonb_build_object('estado', e, 'estadoMotivo', nullif(motivo, ''), 'estadoRev', case when public.apih_estado_pide_rev(e) then rev end));
end $$;
create or replace function public.apih_imp_opc(v jsonb, opciones text[]) returns jsonb language sql immutable as
$$ select case when (public.apih_imp_enm(v) #>> '{}') = any (opciones) then public.apih_imp_enm(v) end $$;
create or replace function public.apih_imp_score(v jsonb) returns jsonb language plpgsql immutable as
$$ declare k text; o jsonb := '{}'::jsonb; n jsonb;
begin
  if jsonb_typeof(v) is distinct from 'object' then return null; end if;
  foreach k in array array['estrategia', 'valor', 'esfuerzo', 'riesgo'] loop
    n := public.apih_imp_num(v -> k, 1, 5); if n is not null then o := o || jsonb_build_object(k, n); end if;
  end loop;
  if o = '{}'::jsonb or (select count(*) from jsonb_object_keys(o)) <> (select count(*) from jsonb_object_keys(v)) then return null; end if;
  return o;
end $$;
-- lo que cada fila admite: cualquier otro dato del archivo se informa, nunca se descarta en silencio
create or replace function public.apih_imp_no_admitido(rot text, o jsonb, clase text) returns jsonb language sql immutable as
$$ select coalesce(jsonb_agg(to_jsonb(rot || ': «' || k || '» no se importa (no se admite por esta vía)')), '[]'::jsonb)
     from jsonb_each(o) e(k, v)
    where left(k, 1) <> '_' and v not in ('null'::jsonb, '""'::jsonb) and not k = any (case clase
      when 'ini' then array['titulo','desc','logros','proximos','bc','resumen','issue','riesgoTxt','problema','objetivos','resultadoNota','motivoAlta','lider','sponsor','negocio','proveedor','area','categoria','prioridad','moneda','rag','fase','avance','presupuesto','gastado','beneficio','inicioPlan','finPlan','finEst','creada','faseDesde','inicioReal','finReal','clasif','gasto','contrato','usuarios','solicitante','ahorroReal','tipoIni','score','deps','tags','tipo','estado','estadoMotivo','estadoRev','hitos','riesgos','subfases','faseNota']
      when 'hito' then array['nombre','fase','fecha','dias','completado','fechaReal','resp','cat','desc','subfase','peso']
      when 'riesgo' then array['desc','cat','dueno','mit','estado','prob','imp','fIdent','fRev']
      else array['id','nombre','fase','inicio','fin','resp','desc'] end) $$;
create or replace function public.apih_vacio_dato(v jsonb) returns boolean language sql immutable as
$$ select v is null or v in ('null'::jsonb, '""'::jsonb) $$;
create or replace function public.apih_imp_descartado(tit text, x jsonb, san jsonb) returns jsonb language sql immutable as
$$ select coalesce((select jsonb_agg(to_jsonb(tit || ': «' || k || '» con un valor no válido (se ignora)') order by o)
       from unnest(array['titulo','desc','logros','proximos','bc','resumen','issue','riesgoTxt','problema','objetivos','resultadoNota','motivoAlta','lider','sponsor','negocio','proveedor','area','categoria','prioridad','moneda','rag','fase','avance','presupuesto','gastado','beneficio','inicioPlan','finPlan','finEst','creada','faseDesde','inicioReal','finReal','clasif','gasto','contrato','usuarios','solicitante','ahorroReal','tipoIni','score']) with ordinality u(k, o)
      where not public.apih_vacio_dato(x -> k) and not san ? k), '[]'::jsonb)
    || case when not public.apih_vacio_dato(x -> 'tipo') and coalesce(x ->> 'tipo', '') not in ('Proyecto', 'Propuesta') then jsonb_build_array(tit || ': «tipo» con un valor no válido (se ignora)') else '[]'::jsonb end
    || coalesce((select jsonb_agg(to_jsonb(tit || ': «' || k || '» no se importa (el estado de la iniciativa no lo usa o no es válido)') order by o)
         from unnest(array['estadoMotivo','estadoRev']) with ordinality u(k, o) where not public.apih_vacio_dato(x -> k) and not san ? k), '[]'::jsonb)
    || public.apih_imp_no_admitido(tit, x, 'ini') $$;

select pg_temp.parche('public.apih_imp_limites(jsonb)', $a$array['desc','logros','proximos','bc','resumen','issue','riesgoTxt']$a$,
  $b$array['desc','logros','proximos','bc','resumen','issue','riesgoTxt','problema','objetivos','resultadoNota','motivoAlta','estadoMotivo']$b$);
select pg_temp.parche('public.apih_importar_iniciativas(jsonb,boolean)', $a$tt0 := btrim(x ->> 'titulo');$a$,
  $b$tt0 := btrim(x ->> 'titulo');
    san := san || jsonb_strip_nulls(jsonb_build_object(
      'problema', public.apih_imp_txt(x -> 'problema', 500), 'objetivos', public.apih_imp_txt(x -> 'objetivos', 500), 'resultadoNota', public.apih_imp_txt(x -> 'resultadoNota', 500), 'motivoAlta', public.apih_imp_txt(x -> 'motivoAlta', 500),
      'clasif', public.apih_imp_opc(x -> 'clasif', array['Táctico', 'Estratégico']), 'gasto', public.apih_imp_opc(x -> 'gasto', array['OPEX', 'CAPEX']), 'contrato', public.apih_imp_opc(x -> 'contrato', array['Sin contrato', 'Con contrato', 'En negociación']),
      'usuarios', public.apih_imp_enm(x -> 'usuarios'), 'solicitante', public.apih_imp_enm(x -> 'solicitante'), 'ahorroReal', public.apih_imp_num(x -> 'ahorroReal', 0, 1e12),
      'tipoIni', case when exists (select 1 from jsonb_array_elements(case when jsonb_typeof(cfg #> '{metodo,tipos}') = 'array' then cfg #> '{metodo,tipos}' else '[]'::jsonb end) t where t ->> 'nombre' = public.apih_imp_enm(x -> 'tipoIni') #>> '{}') then public.apih_imp_enm(x -> 'tipoIni') end,
      'score', public.apih_imp_score(x -> 'score'))) || public.apih_imp_estado(x, pr);$b$);
select pg_temp.parche('public.apih_importar_iniciativas(jsonb,boolean)', $a$avisos := avisos || public.apih_imp_no_valido(dep, h, 'resp', 'enm')$a$,
  $b$if not public.apih_vacio_dato(h -> 'completado') and coalesce(h ->> 'completado', '') not in ('true', 'false') then avisos := avisos || to_jsonb(dep || ': «completado» con un valor no válido (se ignora)'); end if;
        if not ok and public.apih_imp_fec(h -> 'fechaReal') is not null then avisos := avisos || to_jsonb(dep || ': «fechaReal» no se importa (el hito no está completado)'); end if;
        avisos := avisos || public.apih_imp_no_admitido(dep, h, 'hito') || public.apih_imp_no_valido(dep, h, 'peso', 'num', 0, 100) || public.apih_imp_no_valido(dep, h, 'resp', 'enm')$b$);
select pg_temp.parche('public.apih_importar_iniciativas(jsonb,boolean)', $a$if not ok then hq := hq || jsonb_build_object('fechaReal', null); end if;$a$,
  $b$if not ok then hq := hq || jsonb_build_object('fechaReal', null); end if;
        if public.apih_imp_num(h -> 'peso', 0, 100) is not null then hq := hq || jsonb_build_object('peso', public.apih_imp_num(h -> 'peso', 0, 100)); end if;$b$);
select pg_temp.parche('public.apih_importar_iniciativas(jsonb,boolean)', $a$avisos := avisos || public.apih_imp_no_valido(dep, s, 'resp', 'enm')$a$,
  $b$avisos := avisos || public.apih_imp_no_admitido(dep, s, 'subfase') || public.apih_imp_no_valido(dep, s, 'resp', 'enm')$b$);
select pg_temp.parche('public.apih_importar_iniciativas(jsonb,boolean)', $a$avisos := avisos || public.apih_imp_no_valido(dep, r, 'cat', 'enm')$a$,
  $b$avisos := avisos || public.apih_imp_no_admitido(dep, r, 'riesgo') || public.apih_imp_no_valido(dep, r, 'cat', 'enm')$b$);

-- ---------- R1: solicitudes de cambio; una sola regla al registrar y al editar ----------
create or replace function public.apih_validar_texto_cambio(p_tipo text, p_desc text, p_motivo text, p_pnue numeric) returns void language plpgsql immutable as
$$ begin
  if coalesce(p_tipo, '') not in ('Alcance', 'Fecha', 'Presupuesto', 'Recursos', 'Otro') then raise exception 'APIH: tipo de cambio inválido (%)', p_tipo using errcode = '22023', hint = 'tipo'; end if;
  if btrim(coalesce(p_desc, '')) = '' then raise exception 'APIH: indica qué cambia' using errcode = '22023', hint = 'desc'; end if;
  if btrim(coalesce(p_motivo, '')) = '' then raise exception 'APIH: indica por qué (motivo)' using errcode = '22023', hint = 'motivo'; end if;
  if coalesce(p_pnue, 0) < 0 then raise exception 'APIH: el presupuesto no puede ser negativo' using errcode = '22023', hint = 'pNue'; end if;
end $$;
create or replace function public.apih_ini_de_cambio(p_ini text) returns public.registros language plpgsql security definer set search_path = public as
$$ declare ir public.registros;
begin
  select * into ir from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = p_ini;
  if not found then raise exception 'APIH: la iniciativa % no existe', p_ini using errcode = 'P0002', hint = 'ini'; end if;
  if not public.apih_edita_area(ir.area) then raise exception 'APIH: sin permiso sobre el área de la iniciativa' using errcode = '42501'; end if;
  return ir;
end $$;
create or replace function public.apih_validar_efecto_cambio(p_lista text, i jsonb, p_fnue date, p_pnue numeric) returns void language plpgsql security definer set search_path = public as
$$ declare m jsonb; s jsonb; w jsonb;
begin
  if p_fnue is null then return; end if;
  if p_fnue = nullif(i ->> 'finPlan', '')::date and coalesce(p_pnue, 0) = 0 then raise exception 'APIH: la nueva fecha es igual a la actual' using errcode = '22023', hint = 'fNue'; end if;
  if nullif(i ->> 'inicioPlan', '') is not null and p_fnue < (i ->> 'inicioPlan')::date then
    raise exception 'APIH: la nueva fecha de fin no puede ser anterior al inicio plan (%)', i ->> 'inicioPlan' using errcode = '22023', hint = 'fNue'; end if;
  if p_lista <> 'APIH_Proyectos' or i ->> 'tipo' = 'Propuesta' then return; end if;
  -- el nuevo fin no puede dejar subfases fuera de su fase
  m := public.apih_mover_fin_plan(i, p_fnue::text, public.apih_fases(false));
  for s in select * from jsonb_array_elements(case when jsonb_typeof(m -> 'subfases') = 'array' then m -> 'subfases' else '[]'::jsonb end) loop
    w := m -> 'fasesFechas' -> (s ->> 'fase');
    if w is not null and (coalesce(s ->> 'inicio', '') < (w ->> 'ini') or coalesce(s ->> 'fin', '') > (w ->> 'fin')) then
      raise exception 'APIH: la subfase «%» (% → %) quedaría fuera de % (% → %): reprograma la subfase antes de cambiar el fin', s ->> 'nombre', s ->> 'inicio', s ->> 'fin', s ->> 'fase', w ->> 'ini', w ->> 'fin' using errcode = '22023', hint = 'fNue'; end if;
  end loop;
end $$;

create or replace function public.apih_solicitar_cambio(p_ini text, p_tipo text, p_desc text, p_motivo text, p_impacto text default '',
                                                        p_fnue date default null, p_pnue numeric default 0)
returns jsonb language plpgsql security definer set search_path = public as
$$
declare
  hoy date := (now() at time zone 'America/Santiago')::date;
  per public.perfiles; ir public.registros; i jsonb; id text; c jsonb; efecto text[] := '{}'; fant date;
begin
  select * into per from public.perfiles where email = public.apih_email() and activo;
  if per.email is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  perform public.apih_validar_texto_cambio(p_tipo, p_desc, p_motivo, p_pnue);
  ir := public.apih_ini_de_cambio(p_ini);
  if coalesce(p_pnue, 0) > 0 and not public.apih_ve_montos() then raise exception 'APIH: sin permiso para proponer montos' using errcode = '42501', hint = 'pNue'; end if;
  i := substr(ir.datos, 4)::jsonb;
  fant := nullif(i ->> 'finPlan', '')::date;
  perform public.apih_validar_efecto_cambio(ir.lista, i, p_fnue, p_pnue);

  perform set_config('apih.interno', 'on', true);
  id := public.apih_siguiente('CHG', 'APIH_Cambios');
  c := jsonb_build_object('id', id, 'ini', p_ini, 'tipo', p_tipo, 'desc', btrim(p_desc), 'motivo', btrim(p_motivo), 'impacto', coalesce(p_impacto, ''),
        'fNue', p_fnue::text, 'pNue', coalesce(p_pnue, 0), 'solicita', coalesce(per.nombre, per.email), 'fAnt', fant::text, 'pAnt', coalesce((i ->> 'presupuesto')::numeric, 0),
        'estado', 'Solicitado', 'aprobador', '', 'fDec', null, 'nota', '', 'creada', hoy::text);
  insert into public.registros(lista, id, datos) values ('APIH_Cambios', id, 'p1.' || c::text);
  if p_fnue is not null then efecto := array_append(efecto, 'Fin plan ' || coalesce(fant::text, '—') || ' → ' || p_fnue::text); end if;
  if coalesce(p_pnue, 0) > 0 then efecto := array_append(efecto, 'Cambio de presupuesto'::text); end if;
  perform public.apih_bitacora(p_ini, 'Cambio', 'Solicitud de cambio ' || id || ' (' || p_tipo || '): ' || btrim(p_desc) || '. ' || coalesce(nullif(array_to_string(efecto, ' · '), ''), 'Sin efecto en fecha ni presupuesto'));
  perform set_config('apih.interno', 'off', true);
  return jsonb_build_object('id', id);
end $$;

-- quien no ve montos no envía ni compara el monto propuesto
create or replace function public.apih_cambio_sin_ajenos(p_id text, p_antes jsonb, p_datos jsonb) returns void language plpgsql security definer set search_path = public as
$$ begin
  if jsonb_typeof(p_datos) is distinct from 'object' then return; end if;
  perform public.apih_sin_cambios_ajenos(array['APIH_Cambios'], p_id, p_antes, case when public.apih_ve_montos() then p_datos else p_datos - 'pNue' end);
end $$;

-- la referencia (fAnt/pAnt) solo se vuelve a tomar si cambia lo que se propone
create or replace function public.apih_guardar_cambio(p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare r public.registros; ir public.registros; i jsonb; c0 jsonb; c jsonb; d jsonb := '{}'::jsonb; k text; fnue date; pnue numeric; otra_ini boolean; otra_fecha boolean; otro_monto boolean;
begin
  perform public.apih_cambio_sin_ajenos(p_id, p_antes, p_datos);
  if not exists (select 1 from public.perfiles where email = public.apih_email() and activo) then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  r := public.apih_bloqueada(array['APIH_Cambios'], p_id);
  if r.id is null then raise exception 'APIH: el cambio % no existe', p_id using errcode = 'P0002'; end if;
  if not public.apih_edita_area(r.area) then raise exception 'APIH: sin permiso sobre el área de la solicitud' using errcode = '42501'; end if;
  c0 := substr(r.datos, 4)::jsonb;
  if c0 ->> 'estado' is distinct from 'Solicitado' then perform public.apih_err('una solicitud de cambio ya resuelta no se edita (' || coalesce(c0 ->> 'estado', '') || ')', 'estado'); end if;
  for k in select jsonb_object_keys(case when jsonb_typeof(p_datos) = 'object' then p_datos else '{}'::jsonb end) loop
    if not exists (select 1 from public.apih_campos where lista = 'APIH_Cambios' and campo = k) then raise exception 'APIH: campo desconocido «%» en APIH_Cambios', k using errcode = '22023', hint = k; end if;
    if k in ('ini', 'tipo', 'desc', 'motivo', 'impacto', 'fNue', 'pNue') then d := d || jsonb_build_object(k, p_datos -> k); end if;
  end loop;
  if d ? 'pNue' then
    if coalesce(d ->> 'pNue', '') <> '' and d ->> 'pNue' !~ '^-?\d+(\.\d+)?$' then perform public.apih_err('el presupuesto no puede ser negativo', 'pNue'); end if;
    d := d || jsonb_build_object('pNue', coalesce(nullif(d ->> 'pNue', '')::numeric, 0));
    if not public.apih_ve_montos() then   -- no ve el monto: se conserva
      if (d ->> 'pNue')::numeric <> 0 then raise exception 'APIH: sin permiso para proponer montos' using errcode = '42501', hint = 'pNue'; end if;
      d := d - 'pNue';
    end if;
  end if;
  if d ? 'desc' then d := d || jsonb_build_object('desc', btrim(coalesce(d ->> 'desc', ''))); end if;
  if d ? 'motivo' then d := d || jsonb_build_object('motivo', btrim(coalesce(d ->> 'motivo', ''))); end if;
  if d ? 'impacto' then d := d || jsonb_build_object('impacto', coalesce(d ->> 'impacto', '')); end if;
  if d ? 'fNue' then d := d || jsonb_build_object('fNue', nullif(d ->> 'fNue', '')); end if;
  c := c0 || d;
  pnue := coalesce(nullif(c ->> 'pNue', '')::numeric, 0);
  perform public.apih_validar_texto_cambio(c ->> 'tipo', c ->> 'desc', c ->> 'motivo', pnue);
  if nullif(c ->> 'fNue', '') is not null and c ->> 'fNue' !~ '^\d{4}-\d{2}-\d{2}$' then perform public.apih_err('fecha inválida', 'fNue'); end if;
  fnue := nullif(c ->> 'fNue', '')::date;
  ir := public.apih_ini_de_cambio(c ->> 'ini'); i := substr(ir.datos, 4)::jsonb;
  otra_ini := (c ->> 'ini') is distinct from (c0 ->> 'ini');
  otra_fecha := otra_ini or (c ->> 'fNue') is distinct from nullif(c0 ->> 'fNue', '');
  otro_monto := otra_ini or pnue <> coalesce(nullif(c0 ->> 'pNue', '')::numeric, 0);
  if otra_fecha or otro_monto then perform public.apih_validar_efecto_cambio(ir.lista, i, fnue, pnue); end if;
  if otra_fecha then c := c || jsonb_build_object('fAnt', nullif(i ->> 'finPlan', '')); end if;
  if otro_monto then c := c || jsonb_build_object('pAnt', coalesce(nullif(i ->> 'presupuesto', '')::numeric, 0)); end if;
  perform public.apih_escribir_cmd('APIH_Cambios', p_id, c);
  perform public.apih_bitacora_cmd(c ->> 'ini', 'Cambio', 'Solicitud de cambio ' || p_id || ' editada (' || (c ->> 'tipo') || '): ' || (c ->> 'desc'));
  return jsonb_build_object('id', p_id);
end $$;
revoke all on function public.apih_guardar_cambio(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_cambio(text, jsonb, jsonb) to authenticated;

-- no se resuelve algo distinto de lo que se veía
drop function if exists public.apih_resolver_cambio__i(text, text, text);
alter function public.apih_resolver_cambio(text, text, text) rename to apih_resolver_cambio__i;
revoke all on function public.apih_resolver_cambio__i(text, text, text) from public, anon, authenticated;
create or replace function public.apih_resolver_cambio(p_id text, p_estado text, p_nota text default '', p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
begin
  perform public.apih_cambio_sin_ajenos(p_id, p_antes, p_antes);
  return public.apih_resolver_cambio__i(p_id, p_estado, p_nota);
end $$;
revoke all on function public.apih_resolver_cambio(text, text, text, jsonb) from public, anon;
grant execute on function public.apih_resolver_cambio(text, text, text, jsonb) to authenticated;

revoke all on function public.apih_estado_pide_motivo(text), public.apih_estado_pide_rev(text), public.apih_imp_estado(jsonb, boolean), public.apih_imp_opc(jsonb, text[]), public.apih_imp_score(jsonb),
  public.apih_imp_no_admitido(text, jsonb, text), public.apih_imp_descartado(text, jsonb, jsonb), public.apih_vacio_dato(jsonb), public.apih_validar_texto_cambio(text, text, text, numeric),
  public.apih_ini_de_cambio(text), public.apih_validar_efecto_cambio(text, jsonb, date, numeric), public.apih_cambio_sin_ajenos(text, jsonb, jsonb) from public, anon, authenticated;
notify pgrst, 'reload schema';
