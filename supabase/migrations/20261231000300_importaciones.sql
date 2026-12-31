-- =====================================================================================
-- Entrega 4.1 · Importaciones y duplicados (I03, I04) y paridad con el Corporativo de H23–H27, H29, H30 y H34.
--   Identidad exacta normalizada (apih_norm): iniciativa = título · hito = iniciativa + nombre + fase ·
--   riesgo = iniciativa + descripción (no cerrados) · subfase = iniciativa + fase + nombre.
--   Toda importación admite p_simular: hace lo mismo y lo deshace (vista previa = guardado = informe).
-- =====================================================================================
create or replace function public.apih_hito_repetido(p_ini text, p_nombre text, p_fase text) returns boolean language sql stable security definer set search_path = public as
$$ select public.apih_norm(p_nombre) <> '' and exists (select 1 from public.registros q where q.lista = 'APIH_Hitos' and left(substr(q.datos, 4), 1) = '{'
     and substr(q.datos, 4)::jsonb ->> 'ini' = p_ini and public.apih_norm(substr(q.datos, 4)::jsonb ->> 'nombre') = public.apih_norm(p_nombre)
     and (coalesce(p_fase, '') = '' or substr(q.datos, 4)::jsonb ->> 'fase' = p_fase)) $$;
create or replace function public.apih_riesgo_repetido(p_ini text, p_desc text) returns boolean language sql stable security definer set search_path = public as
$$ select public.apih_norm(p_desc) <> '' and exists (select 1 from public.registros q where q.lista = 'APIH_Riesgos' and left(substr(q.datos, 4), 1) = '{'
     and substr(q.datos, 4)::jsonb ->> 'ini' = p_ini and coalesce(substr(q.datos, 4)::jsonb ->> 'estado', '') <> 'Cerrado' and public.apih_norm(substr(q.datos, 4)::jsonb ->> 'desc') = public.apih_norm(p_desc)) $$;
create or replace function public.apih_json(p_lista text, p_id text, p_alt text default null) returns jsonb language sql stable security definer set search_path = public as
$$ select substr(datos, 4)::jsonb from public.registros where lista = coalesce(p_alt, p_lista) and id = p_id $$;
-- lo informado es lo que quedó guardado, no lo pedido
create or replace function public.apih_efectivos(antes jsonb, despues jsonb, ks text[]) returns text[] language sql immutable as
$$ select coalesce(array_agg(k || ': ' || public.apih_ver(antes -> k) || ' → ' || public.apih_ver(despues -> k) order by o), '{}')
     from unnest(ks) with ordinality u(k, o) where not public.apih_igual(antes -> k, despues -> k) and (antes -> k) is distinct from (despues -> k) $$;
create or replace function public.apih_imp_con_datos(o jsonb, sin text) returns boolean language sql immutable as
$$ select case when jsonb_typeof(o) is distinct from 'object' then true
               else exists (select 1 from jsonb_each(o) e(k, v) where k <> sin and not public.apih_vacio(v)) end $$;
-- campos de una fila (hito, subfase, riesgo) que no superan la depuración: se informan uno a uno
create or replace function public.apih_imp_no_valido(rot text, o jsonb, k text, tipo text, lo numeric default null, hi numeric default null) returns jsonb language sql immutable as
$$ select case when public.apih_vacio(o -> k) then '[]'::jsonb
     when (case tipo when 'enm' then public.apih_imp_enm(o -> k) when 'fec' then public.apih_imp_fec(o -> k) else public.apih_imp_num(o -> k, lo, hi) end) is not null then '[]'::jsonb
     else jsonb_build_array(rot || ': «' || k || '» con un valor no válido (se ignora)') end $$;
revoke all on function public.apih_imp_no_valido(text, jsonb, text, text, numeric, numeric) from public, anon, authenticated;
-- lo que la depuración descarta se informa
create or replace function public.apih_imp_descartado(tit text, x jsonb, san jsonb) returns jsonb language sql immutable as
$$ select coalesce(jsonb_agg(m order by g, o), '[]'::jsonb) from (
     select 2 as g, o, to_jsonb(tit || ': «' || k || '» con un valor no válido (se ignora)') as m
       from unnest(array['titulo','desc','logros','proximos','bc','resumen','issue','riesgoTxt','lider','sponsor','negocio','proveedor','area','categoria','prioridad','moneda','rag','fase','avance','presupuesto','gastado','beneficio','inicioPlan','finPlan','finEst','creada','faseDesde','inicioReal','finReal']) with ordinality u(k, o)
      where not public.apih_vacio(x -> k) and not san ? k) q $$;
revoke all on function public.apih_hito_repetido(text, text, text), public.apih_riesgo_repetido(text, text), public.apih_json(text, text, text) from public, anon, authenticated;
revoke all on function public.apih_efectivos(jsonb, jsonb, text[]), public.apih_imp_con_datos(jsonb, text), public.apih_imp_descartado(text, jsonb, jsonb) from public, anon, authenticated;

-- H34: un solo cierre automático; quien aplica varias filas lo evalúa al final
create or replace function public.apih_cierre_automatico(p_ini text) returns boolean language plpgsql security definer set search_path = public as
$$
declare hoy date := (now() at time zone 'America/Santiago')::date; ir public.registros; i jsonb; fs text[] := public.apih_fases(false); prev text := coalesce(current_setting('apih.interno', true), 'off');
begin
  select * into ir from public.registros where lista = 'APIH_Proyectos' and id = p_ini;
  if not found then return false; end if;
  i := substr(ir.datos, 4)::jsonb;
  if i ->> 'estado' is distinct from 'En curso' or i ->> 'fase' is distinct from fs[cardinality(fs)] then return false; end if;
  if cardinality(public.apih_faltan_transicion(ir.id, 'Cierre')) > 0 then return false; end if;
  perform set_config('apih.interno', 'on', true);
  i := public.apih_avance_fila(i || jsonb_build_object('estado', 'Finalizado', 'finReal', hoy::text, 'estadoMotivo', '', 'estadoRev', null, 'actualizada', hoy::text), ir.id, hoy);
  update public.registros set datos = 'p1.' || i::text where lista = ir.lista and id = ir.id;
  perform public.apih_bitacora(p_ini, 'Cambio', 'Estado: En curso → Finalizado — cierre automático: se completó lo último de la fase ' || (i ->> 'fase'));
  perform set_config('apih.interno', prev, true);
  return true;
end $$;
revoke all on function public.apih_cierre_automatico(text) from public, anon, authenticated;

-- Correcciones puntuales sobre las definiciones vigentes (falla si el texto a corregir ya no está)
create or replace function pg_temp.parche(fn text, viejo text, nuevo text) returns void language plpgsql as
$$ declare d text := pg_get_functiondef(fn::regprocedure);
begin
  if position(viejo in d) = 0 then raise exception 'parche no aplicable en %: %', fn, viejo; end if;
  execute replace(d, viejo, nuevo);
end $$;

-- H23: repetir el estado vigente no es una transición. H34: el cierre puede diferirse.
select pg_temp.parche('public.apih_hito_estado(text,boolean)', $a$h := substr(r.datos, 4)::jsonb;$a$,
  $b$h := substr(r.datos, 4)::jsonb;
  if coalesce(h ->> 'completado' = 'true', false) = p_completado then return jsonb_build_object('completado', p_completado, 'fechaReal', h -> 'fechaReal', 'autoCompletado', false); end if;$b$);
select pg_temp.parche('public.apih_hito_estado(text,boolean)', $a$if p_completado and i ->> 'estado' = 'En curso'$a$,
  $b$if p_completado and coalesce(current_setting('apih.diferir_cierre', true), 'off') <> 'on' and i ->> 'estado' = 'En curso'$b$);
select pg_temp.parche('public.apih_guardar_hito(text,jsonb)', $a$return jsonb_build_object('id', id_, 'avisos', avisos);$a$,
  $b$if nw and comp1 and coalesce(current_setting('apih.diferir_cierre', true), 'off') <> 'on' then perform public.apih_cierre_automatico(h ->> 'ini'); end if;
  return jsonb_build_object('id', id_, 'avisos', avisos);$b$);

-- H29: no se aprueba contra una referencia que ya no rige. H30: la línea base no se modifica.
select pg_temp.parche('public.apih_resolver_cambio(text,text,text)', $a$perform set_config('apih.interno', 'on', true);$a$,
  $b$if ap and ((nullif(c ->> 'fNue', '') is not null and c ? 'fAnt' and coalesce(c ->> 'fAnt', '') <> coalesce(i ->> 'finPlan', ''))
             or (coalesce((c ->> 'pNue')::numeric, 0) > 0 and c ? 'pAnt' and coalesce((c ->> 'pAnt')::numeric, 0) <> coalesce((i ->> 'presupuesto')::numeric, 0))) then
    perform public.apih_err('la referencia cambió desde que se solicitó: ' || concat_ws('; ',
      case when nullif(c ->> 'fNue', '') is not null and c ? 'fAnt' and coalesce(c ->> 'fAnt', '') <> coalesce(i ->> 'finPlan', '') then 'el fin plan era ' || coalesce(public.apih_fmt_d(c ->> 'fAnt'), '—') || ' y hoy es ' || coalesce(public.apih_fmt_d(i ->> 'finPlan'), '—') || ' (se propone ' || public.apih_fmt_d(c ->> 'fNue') || ')' end,
      case when coalesce((c ->> 'pNue')::numeric, 0) > 0 and c ? 'pAnt' and coalesce((c ->> 'pAnt')::numeric, 0) <> coalesce((i ->> 'presupuesto')::numeric, 0) then 'el presupuesto era ' || coalesce(c ->> 'pAnt', '0') || ' y hoy es ' || coalesce(i ->> 'presupuesto', '0') || ' (se propone ' || (c ->> 'pNue') || ')' end)
      || '. Rechaza esta solicitud y registra una nueva para reevaluarla', 'estado');
  end if;
  perform set_config('apih.interno', 'on', true);$b$);
select pg_temp.parche('public.apih_resolver_cambio(text,text,text)', $a$case when ap then 'Línea base actualizada' else null end$a$,
  $b$case when not ap then null when nullif(c ->> 'fNue', '') is null and coalesce((c ->> 'pNue')::numeric, 0) <= 0 then 'Sin efecto en fecha ni presupuesto; la línea base no se modifica'
    else 'Actualizado el ' || concat_ws(' y el ', case when nullif(c ->> 'fNue', '') is not null then 'fin plan' end, case when coalesce((c ->> 'pNue')::numeric, 0) > 0 then 'presupuesto' end) || ' vigente; la línea base no se modifica' end$b$);

-- H24: un plan más corto que sus fases se rechaza con motivo (alta y edición)
select pg_temp.parche('public.apih_guardar_iniciativa(text,text,jsonb)', $a$-- dependencias: iniciativas existentes$a$,
  $b$if not es_prop and public.apih_txt(i, 'inicioPlan') is not null and public.apih_txt(i, 'finPlan') is not null
     and (nw or (i ->> 'inicioPlan') is distinct from (i0 ->> 'inicioPlan') or (i ->> 'finPlan') is distinct from (i0 ->> 'finPlan'))
     and (i ->> 'finPlan')::date - (i ->> 'inicioPlan')::date + 1 < cardinality(public.apih_fases(false)) then
    perform public.apih_err('el rango plan (' || ((i ->> 'finPlan')::date - (i ->> 'inicioPlan')::date + 1) || ' días) no alcanza para las ' || cardinality(public.apih_fases(false)) || ' fases: deja al menos ' || cardinality(public.apih_fases(false)) || ' días entre inicio y fin', 'finPlan');
  end if;
  -- dependencias: iniciativas existentes$b$);

-- plantillas: identidad de hito normalizada
select pg_temp.parche('public.apih_plantilla_hitos(text,text,text[],date,text)', $a$substr(datos, 4)::jsonb ->> 'nombre' = h ->> 'n'$a$, $b$public.apih_norm(substr(datos, 4)::jsonb ->> 'nombre') = public.apih_norm(h ->> 'n')$b$);
select pg_temp.parche('public.apih_aprobar_propuesta(text,text,boolean)', $a$(substr(x.datos, 4)::jsonb ->> 'nombre') = (h ->> 'n')$a$, $b$public.apih_norm(substr(x.datos, 4)::jsonb ->> 'nombre') = public.apih_norm(h ->> 'n')$b$);

-- Carga por lote (Excel): misma identidad, vista previa real y lo repetido o sin efecto informado
drop function if exists public.apih_cargar_lote(text, text, jsonb);
create or replace function public.apih_cargar_lote(p_origen text, p_ini text, p_items jsonb, p_simular boolean default false) returns jsonb language plpgsql security definer set search_path = public as
$$
declare it jsonb; n int := 0; errs jsonb := '[]'::jsonb; om jsonb := '[]'::jsonb; avs jsonb := '[]'::jsonb; r jsonb; cuerpo text; nh int := 0; nr int := 0; np int := 0;
  k text; id_ text; datos jsonb; rot text; antes jsonb; despues jsonb; tocados jsonb := '{}'::jsonb; cerrar text[] := '{}'; sin text[]; x text; lst text; nom text;
begin
  if public.apih_rol() is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  if jsonb_typeof(p_items) <> 'array' then raise exception 'APIH: la carga debe ser una lista' using errcode = '22023'; end if;
  if jsonb_array_length(p_items) > 2000 then raise exception 'APIH: la carga supera 2000 filas' using errcode = '22023'; end if;
  begin
    perform set_config('apih.diferir_cierre', 'on', true);
    for it in select e from jsonb_array_elements(p_items) e loop
      k := it ->> 'k'; id_ := nullif(it ->> 'id', ''); datos := case when jsonb_typeof(it -> 'datos') = 'object' then it -> 'datos' else '{}'::jsonb end;
      rot := coalesce(k, '?') || ' ' || coalesce(id_, datos ->> 'nombre', datos ->> 'desc', 'nuevo');
      begin
        if k is null or k not in ('ini', 'hito', 'riesgo') then raise exception 'tipo de fila desconocido (%)', k; end if;
        if id_ is not null then   -- la segunda fila del mismo registro no pisa en silencio a la primera
          if exists (select 1 from jsonb_object_keys(datos) q where coalesce(tocados -> (k || ':' || id_), '[]'::jsonb) ? q) then
            om := om || to_jsonb(rot || ': fila repetida en la carga (se omite)'); continue; end if;
          tocados := jsonb_set(tocados, array[k || ':' || id_], coalesce(tocados -> (k || ':' || id_), '[]'::jsonb) || coalesce((select jsonb_agg(q) from jsonb_object_keys(datos) q), '[]'::jsonb));
        end if;
        lst := case k when 'hito' then 'APIH_Hitos' when 'riesgo' then 'APIH_Riesgos'
                      else (select lista from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = id_) end;
        antes := case when id_ is null then null else public.apih_json(lst, id_) end;
        if k <> 'ini' then perform public.apih_puede_ini(coalesce(antes, datos) ->> 'ini'); end if;   -- nada se informa sobre lo que no se puede editar
        if k = 'hito' and datos ? 'fechaReal' then
          if coalesce(antes ->> 'fechaReal', '') <> coalesce(datos ->> 'fechaReal', '') then
            om := om || to_jsonb(rot || ': fechaReal ' || public.apih_ver(datos -> 'fechaReal') || ' no se importa (la registra el sistema al completar el hito)'); end if;
          datos := datos - 'fechaReal';
          if id_ is not null and datos = '{}'::jsonb then continue; end if;
        end if;
        if id_ is null and ((k = 'hito' and public.apih_hito_repetido(datos ->> 'ini', datos ->> 'nombre', datos ->> 'fase'))
                         or (k = 'riesgo' and public.apih_riesgo_repetido(datos ->> 'ini', datos ->> 'desc'))) then
          om := om || to_jsonb(rot || ': ya existe (se omite)'); continue; end if;
        case k
          when 'ini'  then r := public.apih_guardar_iniciativa(id_, null, datos);
          when 'hito' then r := public.apih_guardar_hito(id_, datos);
          else r := public.apih_guardar_riesgo(id_, datos);
        end case;
        nom := null;
        if antes is not null then   -- lo informado es lo que quedó guardado
          despues := public.apih_json(lst, id_);
          sin := array(select e.key from jsonb_each(datos) e where jsonb_typeof(e.value) not in ('object', 'array')
                        and coalesce(antes ->> e.key, '') <> coalesce(e.value #>> '{}', '') and coalesce(antes ->> e.key, '') = coalesce(despues ->> e.key, ''));
          if cardinality(sin) > 0 and cardinality(sin) = (select count(*) from jsonb_object_keys(datos)) then
            raise exception using errcode = 'P0098', message = rot || ': no produjo cambios'; end if;
          foreach x in array sin loop om := om || to_jsonb(rot || ': ' || x || ' no se aplica'); end loop;
        end if;
        if k = 'hito' then
          despues := public.apih_json('APIH_Hitos', r ->> 'id');
          if despues ->> 'completado' = 'true' and coalesce(antes ->> 'completado', '') <> 'true' then cerrar := cerrar || (despues ->> 'ini'); end if;
        end if;
        n := n + 1;
        if k = 'ini' then np := np + 1; elsif k = 'hito' then nh := nh + 1; else nr := nr + 1; end if;
        if jsonb_typeof(r -> 'avisos') = 'array' then avs := avs || (r -> 'avisos'); end if;
      exception
        when sqlstate 'P0098' then om := om || to_jsonb(sqlerrm::text);
        when others then errs := errs || to_jsonb(rot || ': ' || regexp_replace(sqlerrm, '^APIH:\s*', ''));
      end;
    end loop;
    perform set_config('apih.diferir_cierre', 'off', true);
    for x in select distinct u from unnest(cerrar) u loop perform public.apih_cierre_automatico(x); end loop;
    if coalesce(p_simular, false) then raise exception using errcode = 'P0099', message = 'apih: vista previa'; end if;
  exception when sqlstate 'P0099' then null;
  end;
  if not coalesce(p_simular, false) and n > 0 then
    cuerpo := n || ' cambio(s) aplicados' || case when jsonb_array_length(errs) + jsonb_array_length(om) > 0 then ', ' || (jsonb_array_length(errs) + jsonb_array_length(om)) || ' omitidos' else '' end
              || ' (' || np || ' ficha(s), ' || nh || ' hito(s), ' || nr || ' riesgo(s))';
    perform public.apih_bitacora_cmd(nullif(p_ini, ''), 'Cambio', left(coalesce(nullif(p_origen, ''), 'Carga'), 120) || ': ' || cuerpo);
  end if;
  return jsonb_build_object('vistaPrevia', coalesce(p_simular, false), 'ok', n, 'errores', errs, 'omitidos', om, 'avisos', avs);
end $$;
revoke all on function public.apih_cargar_lote(text, text, jsonb, boolean) from public, anon;
grant execute on function public.apih_cargar_lote(text, text, jsonb, boolean) to authenticated;

-- Completar con archivo
create or replace function public.apih_importar_proyecto(p_ini text, p_archivo jsonb, p_simular boolean default false) returns jsonb language plpgsql security definer set search_path = public as
$$
declare
  ir public.registros; i jsonb; o jsonb; t text; m text[]; es_prop boolean; fs text[]; hoy date := public.apih_hoy();
  ficha text[] := array['titulo','desc','bc','sponsor','lider','negocio','categoria','resumen','logros','proximos','issue','riesgoTxt','avance','presupuesto','gastado','beneficio','inicioPlan','finPlan','finEst','rag','prioridad','moneda'];
  kh text[] := array['nombre','fase','resp','fecha','cat','desc','subfase','completado'];
  kr text[] := array['desc','cat','prob','imp','estado','dueno','fIdent','fRev','mit'];
  ks text[] := array['nombre','fase','inicio','fin','resp','desc'];
  pf jsonb; dI jsonb := '{}'::jsonb; k text; v jsonb; omitidos text[] := '{}'; notas text[] := '{}'; ftx text[] := '{}'; fn jsonb; cam boolean := false;
  ip text; fp text; bloqueo text; pasos jsonb := '[]'::jsonb; x jsonb; ex jsonb; d jsonb; c text[]; h0 jsonb[]; r0 jsonb[]; nw jsonb; subs0 jsonb;
  vistos jsonb := '{}'::jsonb; firmas text[] := '{}'; firma text; n int; cerrar boolean := false; antes jsonb; despues jsonb; cf text[]; hid text; pedidos text[]; p jsonb; ok int := 0; errores text[] := '{}'; cambios text[] := '{}'; malos text[]; nfil int;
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
    if jsonb_typeof(x) <> 'object' or jsonb_typeof(x -> 'nombre') is distinct from 'string' then omitidos := omitidos || 'Subfase sin nombre válido'::text; continue; end if;
    if coalesce(x ->> 'id', '') <> '' then
      if exists (select 1 from jsonb_object_keys(x - 'id') q where coalesce(vistos -> ('Subfase:' || (x ->> 'id')), '[]'::jsonb) ? q) then omitidos := omitidos || ('Subfase ' || (x ->> 'id') || ': fila repetida en el archivo (se omite)'); continue; end if;
      vistos := jsonb_set(vistos, array['Subfase:' || (x ->> 'id')], coalesce(vistos -> ('Subfase:' || (x ->> 'id')), '[]'::jsonb) || coalesce((select jsonb_agg(q) from jsonb_object_keys(x - 'id') q), '[]'::jsonb));
    end if;
    firma := jsonb_build_array(coalesce(x ->> 'id', ''), x -> 'fase', public.apih_norm(x ->> 'nombre'), coalesce(x ->> 'inicio', ''), coalesce(x ->> 'fin', ''), coalesce(x ->> 'resp', ''), coalesce(x ->> 'desc', ''))::text;
    if firma = any(firmas) then omitidos := omitidos || ('Subfase «' || (x ->> 'nombre') || '»: fila repetida en el archivo (se omite)'); continue; end if;
    firmas := firmas || firma;
    select s into ex from jsonb_array_elements(subs0) s where (coalesce(x ->> 'id', '') <> '' and s ->> 'id' = x ->> 'id') or (s ->> 'fase' = x ->> 'fase' and public.apih_norm(s ->> 'nombre') = public.apih_norm(x ->> 'nombre')) limit 1;
    d := public.apih_sub(x, ks);
    if ex is not null and not exists (select 1 from jsonb_each(d) e(k2, v2) where not public.apih_igual(ex -> k2, v2)) then continue; end if;
    t := case when ex is not null then 'Subfase ' || (ex ->> 'nombre') || ': ' else 'Subfase NUEVA: ' end || (x ->> 'nombre') || ' · ' || coalesce(x ->> 'fase', '');
    pasos := pasos || jsonb_build_object('t', 'subfase', 'tx', t, 'cam', jsonb_build_array(t), 'id', ex ->> 'id', 'd', coalesce(ex, '{}'::jsonb) || d);
  end loop;

  -- 3) hitos
  select coalesce(array_agg(substr(datos, 4)::jsonb), '{}') into h0 from public.registros where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'ini' = p_ini;
  for x, n in select e, ord::int from jsonb_array_elements(case when jsonb_typeof(o -> 'hitos') = 'array' then o -> 'hitos' else '[]'::jsonb end) with ordinality t(e, ord) loop
    if jsonb_typeof(x) <> 'object' then omitidos := omitidos || ('Fila ' || n || ' de hitos: no es un registro (se omite)'); continue; end if;
    if coalesce(x ->> 'id', '') <> '' then
      if exists (select 1 from jsonb_object_keys(x - 'id') q where coalesce(vistos -> ('Hito:' || (x ->> 'id')), '[]'::jsonb) ? q) then omitidos := omitidos || ('Hito ' || (x ->> 'id') || ': fila repetida en el archivo (se omite)'); continue; end if;
      vistos := jsonb_set(vistos, array['Hito:' || (x ->> 'id')], coalesce(vistos -> ('Hito:' || (x ->> 'id')), '[]'::jsonb) || coalesce((select jsonb_agg(q) from jsonb_object_keys(x - 'id') q), '[]'::jsonb));
    end if;
    d := public.apih_sub(x, kh);
    ex := null;
    if coalesce(x ->> 'id', '') <> '' then
      select y into ex from unnest(h0) y where y ->> 'id' = x ->> 'id' limit 1;
      if ex is null then omitidos := omitidos || ('Hito ' || (x ->> 'id') || ' no pertenece a este proyecto'); continue; end if;
    end if;
    -- la fecha real la registra el sistema: nunca se importa y se informa
    if x ? 'fechaReal' and not public.apih_igual(ex -> 'fechaReal', x -> 'fechaReal') then
      omitidos := omitidos || ('Hito ' || coalesce(nullif(x ->> 'id', ''), '«' || public.apih_ver(x -> 'nombre') || '»') || ': fechaReal ' || public.apih_ver(x -> 'fechaReal') || ' no se importa (la registra el sistema al completar el hito)');
    end if;
    if ex is not null then
      c := public.apih_difs(ex, d); if cardinality(c) = 0 then continue; end if;
      t := 'Hito ' || (x ->> 'id') || ': ' || array_to_string(c, '; ');
      pasos := pasos || jsonb_build_object('t', 'hito', 'tx', 'hito ' || (x ->> 'id'), 'cam', jsonb_build_array(t), 'id', x ->> 'id', 'd', d, 'fase', coalesce(d ->> 'fase', ex ->> 'fase'));
    else
      nw := jsonb_build_object('ini', p_ini, 'fase', i ->> 'fase', 'resp', coalesce(i ->> 'lider', ''), 'completado', false) || d;
      pasos := pasos || jsonb_build_object('t', 'hito', 'tx', 'hito nuevo «' || public.apih_ver(x -> 'nombre') || '»', 'cam', jsonb_build_array('Hito NUEVO: ' || public.apih_ver(x -> 'nombre') || ' · ' || coalesce(nw ->> 'fase', '') || ' · ' || public.apih_ver(x -> 'fecha')), 'id', null, 'd', nw, 'fase', nw ->> 'fase',
        'n', n, 'nom', case when jsonb_typeof(x -> 'nombre') = 'string' then x ->> 'nombre' end, 'fz', x ->> 'fase');
    end if;
  end loop;

  -- 4) riesgos
  select coalesce(array_agg(substr(datos, 4)::jsonb), '{}') into r0 from public.registros where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' and substr(datos, 4)::jsonb ->> 'ini' = p_ini;
  for x, n in select e, ord::int from jsonb_array_elements(case when jsonb_typeof(o -> 'riesgos') = 'array' then o -> 'riesgos' else '[]'::jsonb end) with ordinality t(e, ord) loop
    if jsonb_typeof(x) <> 'object' then omitidos := omitidos || ('Fila ' || n || ' de riesgos: no es un registro (se omite)'); continue; end if;
    if coalesce(x ->> 'id', '') <> '' then
      if exists (select 1 from jsonb_object_keys(x - 'id') q where coalesce(vistos -> ('Riesgo:' || (x ->> 'id')), '[]'::jsonb) ? q) then omitidos := omitidos || ('Riesgo ' || (x ->> 'id') || ': fila repetida en el archivo (se omite)'); continue; end if;
      vistos := jsonb_set(vistos, array['Riesgo:' || (x ->> 'id')], coalesce(vistos -> ('Riesgo:' || (x ->> 'id')), '[]'::jsonb) || coalesce((select jsonb_agg(q) from jsonb_object_keys(x - 'id') q), '[]'::jsonb));
    end if;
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

  -- 5) aplicar (o simular): cada paso con su punto de restauración; la simulación deshace todo al final. Se informa lo que quedó guardado.
  begin
    perform set_config('apih.diferir_cierre', 'on', true);
    for p in select e from jsonb_array_elements(pasos) e loop
      begin
        cf := array(select jsonb_array_elements_text(p -> 'cam'));
        if p ->> 't' = 'ficha' then
          antes := public.apih_json('APIH_Proyectos', p_ini, ir.lista); malos := '{}'; pedidos := '{}';
          begin perform public.apih_guardar_iniciativa(p_ini, null, p -> 'd');
          exception when others then
            for k, v in select * from jsonb_each(p -> 'd') loop
              begin perform public.apih_guardar_iniciativa(p_ini, null, jsonb_build_object(k, v)); exception when others then malos := malos || (k || ': ' || public.apih_sin_prefijo(sqlerrm)); pedidos := pedidos || k; end;
            end loop;
            if cardinality(malos) = (select count(*) from jsonb_object_keys(p -> 'd')) then raise exception '%', array_to_string(malos, ' | '); end if;
          end;
          despues := public.apih_json('APIH_Proyectos', p_ini, ir.lista);
          cf := public.apih_efectivos(antes, despues, ficha);
          cf := cf || coalesce((select array_agg('Nota de fase ' || f order by o2) from unnest(fs) with ordinality u(f, o2)
                                 where coalesce(antes -> 'faseNota' ->> f, '') <> coalesce(despues -> 'faseNota' ->> f, '')), '{}');
          omitidos := omitidos || coalesce((select array_agg('Ficha ' || y) from unnest(malos) y), '{}');
          for k in select case when key = 'avanceManual' then 'avance' else key end from jsonb_each(p -> 'd') where key <> 'faseNota' and not key = any(pedidos) loop
            if not exists (select 1 from unnest(cf) y where y like k || ':%') then omitidos := omitidos || ('Ficha ' || k || ': no produjo cambios'); end if;
          end loop;
        elsif p ->> 't' = 'subfase' then perform public.apih_guardar_subfase(p_ini, p ->> 'id', p -> 'd');
        elsif p ->> 't' = 'hito' then
          d := p -> 'd';
          -- identidad de un hito nuevo: proyecto + nombre (+ fase), contra lo guardado y lo ya aplicado de este archivo
          if p ->> 'id' is null and public.apih_hito_repetido(p_ini, p ->> 'nom', p ->> 'fz') then
            omitidos := omitidos || ('Fila ' || (p ->> 'n') || ' de hitos: «' || left(p ->> 'nom', 70) || '» ya existe (se omite)'); continue; end if;
          antes := case when p ->> 'id' is null then null else public.apih_json('APIH_Hitos', p ->> 'id') end;
          if d ? 'subfase' then d := d || jsonb_build_object('subfase', public.apih_sf_ref(p_ini, d ->> 'subfase', p ->> 'fase')); end if;
          hid := public.apih_guardar_hito(p ->> 'id', d) ->> 'id';
          despues := public.apih_json('APIH_Hitos', hid);
          if antes is null then cf := array['Hito NUEVO: ' || public.apih_ver(despues -> 'nombre') || ' · ' || coalesce(despues ->> 'fase', '') || ' · ' || public.apih_ver(despues -> 'fecha')];
          else
            cf := public.apih_efectivos(antes, despues, kh || 'fechaReal'::text);
            if cardinality(cf) = 0 then raise exception using errcode = 'P0098', message = 'Hito ' || hid || ': no produjo cambios'; end if;
            cf := array['Hito ' || hid || ': ' || array_to_string(cf, '; ')];
          end if;
          if despues ->> 'completado' = 'true' and coalesce(antes ->> 'completado', '') <> 'true' then cerrar := true; end if;
        elsif p ->> 'id' is null then
          -- identidad de un riesgo nuevo: proyecto + descripción, entre los no cerrados
          if public.apih_riesgo_repetido(p_ini, p -> 'd' ->> 'desc') then
            omitidos := omitidos || ('Riesgo «' || left(p -> 'd' ->> 'desc', 60) || '» ya existe (se omite)'); continue; end if;
          perform public.apih_guardar_riesgo(null, p -> 'd');
        else
          antes := public.apih_json('APIH_Riesgos', p ->> 'id');
          perform public.apih_guardar_riesgo(p ->> 'id', p -> 'd');
          cf := public.apih_efectivos(antes, public.apih_json('APIH_Riesgos', p ->> 'id'), kr);
          if cardinality(cf) = 0 then raise exception using errcode = 'P0098', message = 'Riesgo ' || (p ->> 'id') || ': no produjo cambios'; end if;
          cf := array['Riesgo ' || (p ->> 'id') || ': ' || array_to_string(cf, '; ')];
        end if;
        if cardinality(cf) > 0 then ok := ok + 1; cambios := cambios || cf; end if;
      exception
        when sqlstate 'P0098' then omitidos := omitidos || sqlerrm::text;
        when others then errores := errores || (p ->> 'tx' || ': ' || public.apih_sin_prefijo(sqlerrm));
      end;
    end loop;
    perform set_config('apih.diferir_cierre', 'off', true);
    if cerrar and public.apih_cierre_automatico(p_ini) then cambios := cambios || 'Estado: En curso → Finalizado (cierre automático)'::text; end if;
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

-- Importar iniciativas
drop function if exists public.apih_importar_iniciativas(jsonb);
create or replace function public.apih_importar_iniciativas(p_items jsonb, p_simular boolean default false) returns jsonb
language plpgsql security definer set search_path = public as
$$
declare
  hoy date := public.apih_hoy(); cfg jsonb := public.apih_cfg(); x jsonb; n jsonb; san jsonb; pr boolean; lst text; pre text; nid text; fs text[]; fall text[];
  cats jsonb := coalesce(case when jsonb_typeof(cfg -> 'hitoCats') = 'array' and jsonb_array_length(cfg -> 'hitoCats') > 0 then cfg -> 'hitoCats' end,
                         '["Entregable","Gobierno","Técnico","Proveedor","Pago","Comunicación","Otro"]'::jsonb);
  creadas jsonb := '[]'::jsonb; omitidas jsonb := '[]'::jsonb; avisos jsonb := '[]'::jsonb; nh int := 0; nr int := 0; ns int := 0; nini int := 0;
  h jsonb; hq jsonb; k int; hid text; hf text; ok boolean; hids text[]; r jsonb; rq jsonb; sf jsonb; s jsonb; subs jsonb; w jsonb; v jsonb; fase_sf text; ini_sf text; fin_sf text; ya int; mxn int; m text;
  fnota jsonb; fx text; ref text; hh jsonb; sfx jsonb; cur jsonb; av text; tt0 text; faseh text; vistos text[]; abiertos text[]; hay jsonb; dep text; res jsonb; s_nh int; s_nr int; s_ns int; s_nini int; s_av int;
begin
  if not exists (select 1 from public.perfiles where email = public.apih_email_real() and rol = 'admin' and activo) or public.apih_impersonando() then
    raise exception 'APIH: solo el rol Administra puede importar iniciativas' using errcode = '42501'; end if;
  if public.apih_congelado() then raise exception 'APIH: la organización está en modo solo lectura' using errcode = '42501'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'APIH: el archivo no trae iniciativas' using errcode = '22023'; end if;
  fall := public.apih_fases(false) || public.apih_fases(true);
  perform set_config('apih.interno', 'on', true);

  begin
  for x in select * from jsonb_array_elements(p_items) loop
   s_nh := nh; s_nr := nr; s_ns := ns; s_nini := nini; s_av := jsonb_array_length(avisos);
   begin
    if jsonb_typeof(x) is distinct from 'object' or btrim(coalesce(x ->> 'titulo', '')) = '' then omitidas := omitidas || to_jsonb('(sin título)'::text); continue; end if;
    if exists (select 1 from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and left(substr(datos, 4), 1) = '{'
                 and public.apih_norm(substr(datos, 4)::jsonb ->> 'titulo') = public.apih_norm(x ->> 'titulo')) then
      omitidas := omitidas || to_jsonb(btrim(x ->> 'titulo')); continue; end if;
    pr := x ->> 'tipo' = 'Propuesta'; lst := case when pr then 'APIH_Propuestas' else 'APIH_Proyectos' end; pre := case when pr then 'PROP' else 'PRJ' end;
    fs := public.apih_fases(pr); perform public.apih_imp_limites(x);   -- un texto que no cabe no se recorta
    -- campos permitidos y depurados
    san := jsonb_strip_nulls(jsonb_build_object(
      'titulo', public.apih_imp_txt(x -> 'titulo', 200),
      'desc', public.apih_imp_txt(x -> 'desc', 500), 'logros', public.apih_imp_txt(x -> 'logros', 500), 'proximos', public.apih_imp_txt(x -> 'proximos', 500),
      'bc', public.apih_imp_txt(x -> 'bc', 500), 'resumen', public.apih_imp_txt(x -> 'resumen', 500), 'issue', public.apih_imp_txt(x -> 'issue', 500), 'riesgoTxt', public.apih_imp_txt(x -> 'riesgoTxt', 500),
      'lider', public.apih_imp_enm(x -> 'lider'), 'sponsor', public.apih_imp_enm(x -> 'sponsor'), 'negocio', public.apih_imp_enm(x -> 'negocio'), 'proveedor', public.apih_imp_enm(x -> 'proveedor'),
      'area', public.apih_imp_enm(x -> 'area'), 'categoria', public.apih_imp_enm(x -> 'categoria'), 'prioridad', public.apih_imp_enm(x -> 'prioridad'), 'moneda', public.apih_imp_enm(x -> 'moneda'), 'rag', public.apih_imp_enm(x -> 'rag'),
      'fase', case when (x ->> 'fase') = any (fs) then x -> 'fase' end,
      'avance', public.apih_imp_num(x -> 'avance', 0, 100), 'presupuesto', public.apih_imp_num(x -> 'presupuesto', 0, 1e12), 'gastado', public.apih_imp_num(x -> 'gastado', 0, 1e12), 'beneficio', public.apih_imp_num(x -> 'beneficio', 0, 1e12),
      'inicioPlan', public.apih_imp_fec(x -> 'inicioPlan'), 'finPlan', public.apih_imp_fec(x -> 'finPlan'), 'finEst', public.apih_imp_fec(x -> 'finEst'), 'creada', public.apih_imp_fec(x -> 'creada'),
      'faseDesde', public.apih_imp_fec(x -> 'faseDesde'), 'inicioReal', public.apih_imp_fec(x -> 'inicioReal'), 'finReal', public.apih_imp_fec(x -> 'finReal'),
      'deps', case when jsonb_typeof(x -> 'deps') = 'array' then (select coalesce(jsonb_agg(d), '[]'::jsonb) from jsonb_array_elements(x -> 'deps') d where jsonb_typeof(d) = 'string' and (d #>> '{}') ~ '^[A-Za-z0-9_-]{1,20}$') end,
      'tags', case when jsonb_typeof(x -> 'tags') = 'array' then (select coalesce(jsonb_agg(to_jsonb(left(btrim(t #>> '{}'), 40))), '[]'::jsonb) from jsonb_array_elements(x -> 'tags') t where jsonb_typeof(t) = 'string' and btrim(t #>> '{}') <> '') end));
    tt0 := btrim(x ->> 'titulo');
    foreach dep in array array['deps', 'tags'] loop
      if jsonb_typeof(x -> dep) = 'array' and jsonb_array_length(x -> dep) > coalesce(jsonb_array_length(san -> dep), 0) then
        avisos := avisos || to_jsonb(tt0 || ': «' || dep || '» trae elementos no válidos (se ignoran)');
      elsif not public.apih_vacio(x -> dep) and jsonb_typeof(x -> dep) <> 'array' then
        avisos := avisos || to_jsonb(tt0 || ': «' || dep || '» con un valor no válido (se ignora)');
      end if;
    end loop;
    avisos := avisos || public.apih_imp_descartado(tt0, x, san);
    if san ? 'deps' then
      hay := '[]'::jsonb;
      for dep in select jsonb_array_elements_text(san -> 'deps') loop
        if exists (select 1 from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = dep) then hay := hay || to_jsonb(dep);
        else avisos := avisos || to_jsonb(tt0 || ': la dependencia ' || dep || ' no existe (se ignora)'); end if;
      end loop;
      san := san || jsonb_build_object('deps', hay);
    end if;
    if not pr and san ? 'inicioPlan' and san ? 'finPlan' and (san ->> 'finPlan') >= (san ->> 'inicioPlan')
       and (san ->> 'finPlan')::date - (san ->> 'inicioPlan')::date + 1 < cardinality(public.apih_fases(false)) then
      perform public.apih_err('el rango plan (' || ((san ->> 'finPlan')::date - (san ->> 'inicioPlan')::date + 1) || ' días) no alcanza para las ' || cardinality(public.apih_fases(false)) || ' fases', 'finPlan');
    end if;
    nid := public.apih_siguiente(pre, lst);
    n := jsonb_build_object('tipo', case when pr then 'Propuesta' else 'Proyecto' end, 'legacy', '', 'creada', hoy::text, 'faseDesde', hoy::text, 'origen', 'importación', 'est', '[]'::jsonb,
           'hist', jsonb_build_array(jsonb_build_array(hoy::text, coalesce((san ->> 'avance')::numeric, 0))), 'tags', '[]'::jsonb, 'rec', null, 'folio', '', 'oc', '', 'ahorroReal', 0, 'inicioReal', null,
           'estado', case when pr then 'Vigente' else 'En curso' end, 'propuestaOrigen', null, 'estadoMotivo', '', 'estadoRev', null, 'rag', 'Verde', 'avance', 0, 'gastado', 0, 'proyecto', null, 'deps', '[]'::jsonb,
           'area', 'BISE', 'fase', fs[1], 'prioridad', 'Media', 'presupuesto', 0, 'logros', '', 'proximos', '', 'sponsor', '', 'lider', '', 'desc', '')
         || san || jsonb_build_object('id', nid, 'actualizada', hoy::text);
    if not pr and not (san ? 'fase') then n := n || jsonb_build_object('fase', 'Planificación'); end if;
    n := n || jsonb_build_object('finEst', coalesce(n -> 'finEst', n -> 'finPlan'));
    insert into public.registros(lista, id, datos) values (lst, nid, 'p1.' || n::text);
    nini := nini + 1;

    -- hitos
    hids := '{}'; k := 0; vistos := '{}';
    if jsonb_typeof(x -> 'hitos') = 'array' then
      for h in select * from jsonb_array_elements(x -> 'hitos') loop
        k := k + 1; hids[k] := '';
        if jsonb_typeof(h) is distinct from 'object' or jsonb_typeof(h -> 'nombre') is distinct from 'string' or btrim(h ->> 'nombre') = '' then
          if public.apih_imp_con_datos(h, 'nombre') then avisos := avisos || to_jsonb(tt0 || ': fila ' || k || ' de hitos sin nombre (se omite)'); end if;
          continue;
        end if;
        m := left(btrim(h ->> 'nombre'), 200); faseh := case when (h ->> 'fase') = any (fall) then h ->> 'fase' else n ->> 'fase' end;
        if (public.apih_norm(m) || '|' || faseh) = any(vistos) then avisos := avisos || to_jsonb(tt0 || ': hito «' || m || '» repetido en ' || faseh || ' (se omite)'); continue; end if;
        vistos := vistos || (public.apih_norm(m) || '|' || faseh);
        if not public.apih_vacio(h -> 'fase') and (h ->> 'fase') is distinct from faseh then avisos := avisos || to_jsonb(tt0 || ': hito «' || m || '»: fase «' || (h ->> 'fase') || '» no válida (queda en ' || faseh || ')'); end if;
        if not public.apih_vacio(h -> 'fecha') and public.apih_imp_fec(h -> 'fecha') is null then avisos := avisos || to_jsonb(tt0 || ': hito «' || m || '»: fecha «' || (h ->> 'fecha') || '» no válida (se calcula)'); end if;
        if not public.apih_vacio(h -> 'cat') and not cats ? coalesce(public.apih_imp_enm(h -> 'cat') #>> '{}', '') then avisos := avisos || to_jsonb(tt0 || ': hito «' || m || '»: categoría «' || (h ->> 'cat') || '» no válida (se ignora)'); end if;
        hf := coalesce(public.apih_imp_fec(h -> 'fecha') #>> '{}', ((case when n ->> 'inicioPlan' ~ '^\d{4}-\d{2}-\d{2}$' then (n ->> 'inicioPlan')::date else hoy end) + coalesce((public.apih_imp_num(h -> 'dias', -3650, 3650) #>> '{}')::numeric::int, 0))::text);
        ok := coalesce(h ->> 'completado' = 'true', false);
        dep := tt0 || ': hito «' || m || '»';
        avisos := avisos || public.apih_imp_no_valido(dep, h, 'resp', 'enm') || public.apih_imp_no_valido(dep, h, 'dias', 'num', -3650, 3650) || public.apih_imp_no_valido(dep, h, 'fechaReal', 'fec');
        hid := public.apih_siguiente('HIT', 'APIH_Hitos');
        hq := jsonb_strip_nulls(jsonb_build_object('id', hid, 'ini', nid, 'nombre', m,
               'fase', faseh, 'fecha', hf, 'completado', ok,
               'fechaReal', case when ok then coalesce(public.apih_imp_fec(h -> 'fechaReal') #>> '{}', hf) end,
               'resp', coalesce(nullif(public.apih_imp_enm(h -> 'resp') #>> '{}', ''), nullif(n ->> 'lider', ''), ''),
               'cat', case when cats ? coalesce(public.apih_imp_enm(h -> 'cat') #>> '{}', '') then public.apih_imp_enm(h -> 'cat') end,
               'desc', case when btrim(coalesce(h ->> 'desc', '')) <> '' then public.apih_imp_txt(h -> 'desc', 500) end));
        if not ok then hq := hq || jsonb_build_object('fechaReal', null); end if;
        insert into public.registros(lista, id, datos) values ('APIH_Hitos', hid, 'p1.' || hq::text);
        hids[k] := hid; nh := nh + 1;
      end loop;
    end if;

    select substr(datos, 4)::jsonb into n from public.registros where lista = lst and id = nid;   -- con lo que derivaron los disparadores (fechas de fase, avance)

    -- notas por fase
    if jsonb_typeof(x -> 'faseNota') = 'object' then
      fnota := '{}'::jsonb;
      foreach fx in array fs loop
        if jsonb_typeof(x -> 'faseNota' -> fx) = 'string' and btrim(x -> 'faseNota' ->> fx) <> '' then fnota := fnota || jsonb_build_object(fx, left(btrim(x -> 'faseNota' ->> fx), 500)); end if;
      end loop;
      if fnota <> '{}'::jsonb then n := n || jsonb_build_object('faseNota', fnota); end if;
    end if;

    if not public.apih_vacio(x -> 'faseNota') then
      if jsonb_typeof(x -> 'faseNota') <> 'object' then avisos := avisos || to_jsonb(tt0 || ': «faseNota» con un valor no válido (se ignora)');
      else
        for fx, v in select * from jsonb_each(x -> 'faseNota') loop
          if not public.apih_vacio(v) and (not fx = any (fs) or jsonb_typeof(v) <> 'string') then avisos := avisos || to_jsonb(tt0 || ': nota de fase «' || fx || '» no válida (se ignora)'); end if;
        end loop;
      end if;
    end if;

    -- subfases: dentro de UNA fase del proyecto; inicio/fin vacíos heredan los de la fase
    subs := '[]'::jsonb;
    if jsonb_typeof(x -> 'subfases') = 'array' then
      select substr(datos, 4)::jsonb into cur from public.registros where lista = lst and id = nid;
      v := public.apih_ventanas(cur, nid, pr);
      for s in select * from jsonb_array_elements(x -> 'subfases') loop
        if jsonb_typeof(s) is distinct from 'object' or jsonb_typeof(s -> 'nombre') is distinct from 'string' then
          if public.apih_imp_con_datos(s, 'nombre') then avisos := avisos || to_jsonb(tt0 || ': subfase sin nombre (se omite)'); end if;
          continue;
        end if;
        m := left(btrim(s ->> 'nombre'), 120);
        if m = '' then avisos := avisos || to_jsonb((n ->> 'titulo') || ': Subfase sin nombre válido (texto de hasta 120 caracteres; se omite)'); continue; end if;
        fase_sf := s ->> 'fase';
        if fase_sf is null or not (fase_sf = any (fs)) then avisos := avisos || to_jsonb((n ->> 'titulo') || ': Subfase «' || m || '»: fase inválida para ' || case when pr then 'propuesta' else 'proyecto' end); continue; end if;
        w := (select e from jsonb_array_elements(v) e where e ->> 'fase' = fase_sf limit 1);
        if w is null or w ->> 'ini' is null or w ->> 'fin' is null then avisos := avisos || to_jsonb((n ->> 'titulo') || ': Subfase «' || m || '»: la fase ' || fase_sf || ' no tiene fechas'); continue; end if;
        dep := tt0 || ': Subfase «' || m || '»';
        avisos := avisos || public.apih_imp_no_valido(dep, s, 'resp', 'enm') || public.apih_imp_no_valido(dep, s, 'inicio', 'fec') || public.apih_imp_no_valido(dep, s, 'fin', 'fec');
        ini_sf := coalesce(public.apih_imp_fec(s -> 'inicio') #>> '{}', w ->> 'ini'); fin_sf := coalesce(public.apih_imp_fec(s -> 'fin') #>> '{}', w ->> 'fin');
        if fin_sf < ini_sf then avisos := avisos || to_jsonb((n ->> 'titulo') || ': Subfase «' || m || '»: fechas inválidas'); continue; end if;
        if ini_sf < (w ->> 'ini') or fin_sf > (w ->> 'fin') then
          avisos := avisos || to_jsonb((n ->> 'titulo') || ': Subfase «' || m || '»: debe quedar dentro de ' || fase_sf || ' (' || to_char((w ->> 'ini')::date, 'DD-MM-YYYY') || ' → ' || to_char((w ->> 'fin')::date, 'DD-MM-YYYY') || ')'); continue; end if;
        ya := (select o - 1 from jsonb_array_elements(subs) with ordinality t(e, o)
                where (coalesce(public.apih_imp_enm(s -> 'id') #>> '{}', '') <> '' and e ->> 'id' = s ->> 'id') or (e ->> 'fase' = fase_sf and public.apih_norm(e ->> 'nombre') = public.apih_norm(m)) limit 1);
        sfx := jsonb_strip_nulls(jsonb_build_object('nombre', m, 'fase', fase_sf, 'inicio', ini_sf, 'fin', fin_sf, 'resp', coalesce(public.apih_imp_enm(s -> 'resp') #>> '{}', ''),
                 'desc', case when btrim(coalesce(s ->> 'desc', '')) <> '' then public.apih_imp_txt(s -> 'desc', 500) end));
        if ya is not null then avisos := avisos || to_jsonb((n ->> 'titulo') || ': Subfase «' || m || '» repetida en ' || fase_sf || ' (se omite)');
        else
          if jsonb_array_length(subs) >= 60 then avisos := avisos || to_jsonb((n ->> 'titulo') || ': Subfase «' || m || '»: máximo 60 por iniciativa'); continue; end if;
          select coalesce(max(substring(e ->> 'id' from 'SF(\d+)$')::int), 0) into mxn from jsonb_array_elements(subs) e;
          subs := subs || jsonb_build_array(sfx || jsonb_build_object('id', nid || '-SF' || (mxn + 1)));
        end if;
      end loop;
      if jsonb_array_length(subs) > 0 then n := n || jsonb_build_object('subfases', subs); ns := ns + jsonb_array_length(subs); end if;
    end if;
    update public.registros set datos = 'p1.' || n::text where lista = lst and id = nid;

    -- referencia de subfase en cada hito: id o nombre (si hay nombres repetidos en distintas fases, se usa la fase del hito)
    k := 0;
    if jsonb_typeof(x -> 'hitos') = 'array' then
      for h in select * from jsonb_array_elements(x -> 'hitos') loop
        k := k + 1;
        continue when hids[k] is null or hids[k] = '' or jsonb_typeof(h) is distinct from 'object' or jsonb_typeof(h -> 'subfase') is distinct from 'string' or btrim(h ->> 'subfase') = '';
        ref := btrim(h ->> 'subfase'); select substr(datos, 4)::jsonb into hh from public.registros where lista = 'APIH_Hitos' and id = hids[k];
        sf := coalesce((select e from jsonb_array_elements(subs) e where e ->> 'id' = ref limit 1),
                       (select e from jsonb_array_elements(subs) e where public.apih_norm(e ->> 'nombre') = public.apih_norm(ref) and e ->> 'fase' = hh ->> 'fase' limit 1),
                       (select e from jsonb_array_elements(subs) e where public.apih_norm(e ->> 'nombre') = public.apih_norm(ref) limit 1));
        if sf is null then avisos := avisos || to_jsonb((n ->> 'titulo') || ': el hito «' || (hh ->> 'nombre') || '» apunta a una subfase que no existe (' || ref || ')'); continue; end if;
        if sf ->> 'fase' <> hh ->> 'fase' then avisos := avisos || to_jsonb((n ->> 'titulo') || ': el hito «' || (hh ->> 'nombre') || '» es de ' || (hh ->> 'fase') || ' y la subfase «' || (sf ->> 'nombre') || '» de ' || (sf ->> 'fase') || ' (sin subfase)'); continue; end if;
        update public.registros set datos = 'p1.' || (hh || jsonb_build_object('subfase', sf ->> 'id'))::text where lista = 'APIH_Hitos' and id = hids[k];
      end loop;
    end if;

    -- riesgos
    if jsonb_typeof(x -> 'riesgos') = 'array' then
      abiertos := '{}'; k := 0;
      for r in select * from jsonb_array_elements(x -> 'riesgos') loop
        k := k + 1;
        if jsonb_typeof(r) is distinct from 'object' or jsonb_typeof(r -> 'desc') is distinct from 'string' or btrim(coalesce(r ->> 'desc', '')) = '' then
          if public.apih_imp_con_datos(r, 'desc') then avisos := avisos || to_jsonb(tt0 || ': fila ' || k || ' de riesgos sin descripción (se omite)'); end if;
          continue;
        end if;
        if coalesce(public.apih_imp_enm(r -> 'estado') #>> '{}', '') <> 'Cerrado' then
          if public.apih_norm(r ->> 'desc') = any(abiertos) then avisos := avisos || to_jsonb(tt0 || ': riesgo «' || left(btrim(r ->> 'desc'), 60) || '» repetido (se omite)'); continue; end if;
          abiertos := abiertos || public.apih_norm(r ->> 'desc');
        end if;
        dep := tt0 || ': riesgo «' || left(btrim(r ->> 'desc'), 60) || '»';
        avisos := avisos || public.apih_imp_no_valido(dep, r, 'cat', 'enm') || public.apih_imp_no_valido(dep, r, 'dueno', 'enm') || public.apih_imp_no_valido(dep, r, 'estado', 'enm')
                  || public.apih_imp_no_valido(dep, r, 'prob', 'num', 1, 5) || public.apih_imp_no_valido(dep, r, 'imp', 'num', 1, 5) || public.apih_imp_no_valido(dep, r, 'fIdent', 'fec') || public.apih_imp_no_valido(dep, r, 'fRev', 'fec');
        rq := jsonb_strip_nulls(jsonb_build_object('desc', public.apih_imp_txt(r -> 'desc', 500), 'cat', public.apih_imp_enm(r -> 'cat'), 'dueno', public.apih_imp_enm(r -> 'dueno'), 'mit', public.apih_imp_txt(r -> 'mit', 500),
                'estado', public.apih_imp_enm(r -> 'estado'), 'prob', public.apih_imp_num(r -> 'prob', 1, 5), 'imp', public.apih_imp_num(r -> 'imp', 1, 5), 'fIdent', public.apih_imp_fec(r -> 'fIdent'), 'fRev', public.apih_imp_fec(r -> 'fRev')));
        hid := public.apih_siguiente('RSK', 'APIH_Riesgos');
        insert into public.registros(lista, id, datos) values ('APIH_Riesgos', hid, 'p1.' || (jsonb_build_object('id', hid, 'ini', nid, 'cat', 'Técnico', 'prob', 3, 'imp', 3, 'estado', 'Abierto', 'dueno', coalesce(n ->> 'lider', ''),
          'fIdent', hoy::text, 'fRev', (hoy + 30)::text, 'mit', '') || rq)::text);
        nr := nr + 1;
      end loop;
    end if;

    perform public.apih_bitacora(nid, 'Cambio', (case when pr then 'Propuesta importada: ' else 'Proyecto importado: ' end) || (n ->> 'titulo')
      || case when jsonb_typeof(x -> 'hitos') = 'array' then ' (' || (nh - s_nh) || ' hitos' || case when jsonb_typeof(x -> 'riesgos') = 'array' then ', ' || (nr - s_nr) || ' riesgos' else '' end || ')' else '' end);
    if nh > s_nh then perform public.apih_cierre_automatico(nid); end if;
    creadas := creadas || jsonb_build_array(jsonb_build_object('id', nid, 'titulo', n ->> 'titulo'));
   exception when others then
    -- una iniciativa inválida no frena al resto: se deshace solo ella y queda el motivo
    nh := s_nh; nr := s_nr; ns := s_ns; nini := s_nini;
    avisos := (select coalesce(jsonb_agg(e), '[]'::jsonb) from (select e from jsonb_array_elements(avisos) with ordinality t(e, o) where o <= s_av order by o) q)
              || to_jsonb(coalesce(btrim(x ->> 'titulo'), '(sin título)') || ': no se importó — ' || regexp_replace(sqlerrm, '^APIH: ', ''));
   end;
  end loop;
  for av in select jsonb_array_elements_text(avisos) loop perform public.apih_bitacora(null, 'Cambio', 'Importación: ' || av); end loop;
  if coalesce(p_simular, false) then raise exception using errcode = 'P0099', message = 'apih: vista previa'; end if;
  exception when sqlstate 'P0099' then null;   -- deshace todo lo importado en la vista previa
  end;
  perform set_config('apih.interno', 'off', true);
  return jsonb_build_object('creadas', creadas, 'omitidas', omitidas, 'avisos', avisos, 'hitos', nh, 'riesgos', nr, 'subfases', ns, 'vistaPrevia', coalesce(p_simular, false));
end $$;
revoke all on function public.apih_importar_iniciativas(jsonb, boolean) from public, anon;
grant execute on function public.apih_importar_iniciativas(jsonb, boolean) to authenticated;
