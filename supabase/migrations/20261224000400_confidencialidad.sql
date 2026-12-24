-- =====================================================================================
-- APIH Prototipo · Confidencialidad: bitácora y registros hijos heredan el alcance vigente de su iniciativa, los montos no salen
-- por texto ni anidados, y no hay altas globales ni acciones del Reglas PMO sin permiso.
-- =====================================================================================

create or replace function public.apih_area_de(lista text, j jsonb) returns text language plpgsql stable security definer set search_path = public as
$$ declare a text;
begin
  if lista in ('APIH_Proyectos','APIH_Propuestas') then
    a := public.apih_area_vis(nullif(j ->> 'area', ''));
    if nullif(j ->> 'id', '') is not null then a := coalesce(a || ',', '') || '@' || (j ->> 'id'); end if;
    return a;
  end if;
  if lista in ('APIH_Hitos','APIH_Riesgos','APIH_Decisiones','APIH_Compromisos','APIH_Cambios','APIH_Documentos','APIH_Notas','APIH_Bitacora') and nullif(j ->> 'ini','') is not null then
    select r.area into a from public.registros r where r.lista in ('APIH_Proyectos','APIH_Propuestas') and r.id = j ->> 'ini' limit 1;
    -- iniciativa inexistente: nunca es «común». Solo la conserva quien la está eliminando; si no, la ven Administra/Responsable/«ve todo»
    if not found then return coalesce(nullif(current_setting('apih.area_fija', true), ''), '@__huerfano'); end if;
    return a;
  end if;
  return null;
end $$;

create or replace function public.apih_ve_area(a text) returns boolean language plpgsql stable security definer set search_path = public as
$$ begin return (
     select coalesce((select case
                       when p.rol = 'admin' then true
                       when '@__huerfano' = any(public.apih_areas(a)) and not public.apih_restringido(p) then p.app_rol = 'Responsable' or p.ve_todo
                       when public.apih_restringido(p) then public.apih_areas(a) && public.apih_tok(p.proyectos)
                            or not exists (select 1 from unnest(public.apih_areas(a)) x where x like '@%')
                       else p.app_rol = 'Responsable' or p.ve_todo or cardinality(public.apih_areas(public.apih_area_vis(a))) = 0
                            or 'Transversal' = any(public.apih_areas(a)) or public.apih_areas(a) && p.areas end
                      from public.perfiles p where p.email = (select public.apih_email()) and p.activo), false)
   ); end $$;

create or replace function public.apih_edita_area(a text) returns boolean language sql stable security definer set search_path = public as
$$ select coalesce((select case
                       when public.apih_impersonando() or public.apih_congelado() then false
                       when p.rol = 'admin' then true
                       when p.rol = 'lector' then false
                       when '@__huerfano' = any(public.apih_areas(a)) then false
                       when public.apih_restringido(p) then public.apih_areas(a) && public.apih_tok(p.proyectos)
                       else cardinality(public.apih_areas(public.apih_area_vis(a))) = 0 or 'Transversal' = any(public.apih_areas(a)) or public.apih_areas(a) && p.areas end
                      from public.perfiles p where p.email = (select public.apih_email()) and p.activo), false) $$;

create or replace function public.apih_escribe(p_lista text, p_id text, p_area text) returns boolean
language sql stable security definer set search_path = public as
$$ select coalesce((
     select case
       when p_lista = 'APIH_Config' then false
       when public.apih_impersonando() then false
       when public.apih_congelado() then false
       when p.rol = 'admin' then true
       when p_lista in ('APIH_Roles','APIH_Claves') then false
       when '@__huerfano' = any(public.apih_areas(p_area)) then false
       when p_lista = 'APIH_Comites' then (p.rol = 'editor' and public.apih_gobierna())
       when p.rol = 'editor' and public.apih_restringido(p) then public.apih_areas(p_area) && public.apih_tok(p.proyectos) or not exists (select 1 from unnest(public.apih_areas(p_area)) x where x like '@%')
       when p.rol = 'editor' then (cardinality(public.apih_areas(public.apih_area_vis(p_area))) = 0 or 'Transversal' = any(public.apih_areas(p_area)) or public.apih_areas(p_area) && p.areas)
       else false end
     from public.perfiles p where p.email = (select public.apih_email()) and p.activo), false) $$;

create or replace function public.apih_fila() returns trigger language plpgsql security definer set search_path = public as
$$
declare jn jsonb; jo jsonb; k text; tocó boolean := false; ver boolean := public.apih_ve_montos() or auth.jwt() is null or coalesce(auth.jwt() ->> 'role','') = 'service_role'
                  or coalesce(current_setting('apih.interno', true), '') = 'on';   -- comandos del servidor (apih_*) ya validaron permisos
  privilegiado boolean := coalesce(current_setting('apih.interno', true), '') = 'on' or auth.jwt() is null or coalesce(auth.jwt() ->> 'role','') = 'service_role' or public.apih_rol() = 'admin';
  fs0 text[]; est0 text; fsn text[]; ffn jsonb; ffo jsonb; expl boolean; f_ text; cc int;
begin
  -- Solo cambia el alcance heredado de la iniciativa (mismos datos): no es una edición de nadie
  if tg_op = 'UPDATE' and coalesce(current_setting('apih.derivado', true), '') = 'on' and new.datos = old.datos then
    new.actualizado := old.actualizado; new.modificado_por := old.modificado_por; return new;
  end if;
  -- Actualización derivada (el avance de un proyecto cuando cambia uno de sus hitos): no es una edición de nadie, conserva versión y autor
  if tg_op = 'UPDATE' and new.lista = 'APIH_Proyectos' and coalesce(current_setting('apih.derivado', true), '') = 'on' then
    new.actualizado := old.actualizado; new.modificado_por := old.modificado_por; return new;
  end if;
  new.modificado_por := public.apih_email();
  new.actualizado    := clock_timestamp();
  begin jn := substr(new.datos, 4)::jsonb; exception when others then raise exception 'APIH: JSON inválido en %/%', new.lista, new.id using errcode = '22023'; end;
  if jsonb_typeof(jn) <> 'object' then
    if new.lista not in ('APIH_Config', 'APIH_Roles') then raise exception 'APIH: se esperaba un objeto JSON en %/%', new.lista, new.id using errcode = '22023'; end if;
    new.area := null;      -- la configuración puede ser una lista (eventos, presentaciones…): sin área ni montos
    insert into public.auditoria(email, accion, lista, id_registro, area) values (new.modificado_por, lower(tg_op), new.lista, new.id, null);
    return new;
  end if;

  perform public.apih_validar(new.lista, new.id, jn);
  perform public.apih_validar_ciclo(new.lista, jn);
  if tg_op = 'UPDATE' then jo := substr(old.datos, 4)::jsonb; else jo := '{}'::jsonb; end if;
  -- validación mínima de proyectos y propuestas
  if new.lista in ('APIH_Proyectos','APIH_Propuestas') then
    if coalesce(jn ->> 'titulo','') = '' then raise exception 'APIH: titulo obligatorio' using errcode = '22023'; end if;
    foreach k in array array['presupuesto','gastado','beneficio','ahorroReal','avance'] loop
      if jn ? k and jsonb_typeof(jn -> k) not in ('number','null') then raise exception 'APIH: % debe ser numérico', k using errcode = '22023'; end if;
    end loop;
    if jn ? 'avance' and jsonb_typeof(jn -> 'avance') = 'number' and ((jn ->> 'avance')::numeric < 0 or (jn ->> 'avance')::numeric > 100) then
      raise exception 'APIH: avance fuera de 0..100' using errcode = '22023'; end if;
    if not privilegiado then
      if tg_op = 'UPDATE' then
        foreach k in array array['fase','estado','estadoMotivo','estadoRev','faseDesde','proyecto','propuestaOrigen'] loop
          if coalesce(jn ->> k, '') is distinct from coalesce(jo ->> k, '') then
            raise exception 'APIH: «%» solo cambia con «Cambiar etapa» (comando del servidor)', k using errcode = '42501', hint = k; end if;
        end loop;
      else
        fs0 := public.apih_fases(new.lista = 'APIH_Propuestas');
        if coalesce(jn ->> 'fase', fs0[1]) <> fs0[1] then raise exception 'APIH: una iniciativa nueva empieza en la fase %', fs0[1] using errcode = '42501', hint = 'fase'; end if;
        est0 := (case when new.lista = 'APIH_Propuestas' then 'Vigente' else 'En curso' end);
        if coalesce(jn ->> 'estado', est0) <> est0 then
          raise exception 'APIH: una iniciativa nueva empieza en su estado inicial' using errcode = '42501', hint = 'estado'; end if;
        if coalesce(jn ->> 'proyecto', '') <> '' or coalesce(jn ->> 'propuestaOrigen', '') <> '' then
          raise exception 'APIH: el vínculo propuesta-proyecto lo crea la aprobación' using errcode = '42501'; end if;
      end if;
    end if;
  end if;

  -- montos: quien no los ve no puede crearlos ni cambiarlos; se conservan los existentes
  for k in select clave from public.claves_monto loop
    if (jn -> k) is distinct from (jo -> k) then
      tocó := true;
      if not ver then
        if jo ? k then jn := jsonb_set(jn, array[k], jo -> k); else jn := jn - k; end if;
      end if;
    end if;
  end loop;
  if not ver and tocó then tocó := false; end if;       -- se revirtió: no cuenta como cambio
  -- Plan y avance de un proyecto: los deriva el servidor, nadie los escribe por separado
  if new.lista = 'APIH_Proyectos' then
    fsn := public.apih_fases(false); ffn := jn -> 'fasesFechas'; ffo := jo -> 'fasesFechas';
    -- las fechas de fase ya fijadas no se pierden porque quien guarda no las traiga (la copia de la app puede ir un paso atrás)
    if tg_op = 'UPDATE' and jsonb_typeof(ffo) = 'object' and coalesce(jsonb_typeof(ffn), 'null') <> 'object' then jn := jn || jsonb_build_object('fasesFechas', ffo); ffn := ffo; end if;
    expl := jsonb_typeof(ffn) = 'object';
    if expl then foreach f_ in array fsn loop if not public.apih_fecha_fase_ok(ffn -> f_) then expl := false; end if; end loop; end if;
    if expl and ffn is distinct from ffo then
      -- fechas de fase explícitas: el rango del proyecto es el de sus fases
      jn := jn || jsonb_build_object('inicioPlan', (select min(v ->> 'ini') from jsonb_each(ffn) e(k2, v) where k2 = any(fsn)),
                                     'finPlan',    (select max(v ->> 'fin') from jsonb_each(ffn) e(k2, v) where k2 = any(fsn)));
    elsif ffn is not distinct from ffo and ((jn ->> 'inicioPlan') is distinct from (jo ->> 'inicioPlan') or (jn ->> 'finPlan') is distinct from (jo ->> 'finPlan')) then
      -- cambió el rango del proyecto: reparte o reescala las fases
      jn := public.apih_set_rango_plan(jn, coalesce(jn ->> 'inicioPlan', ''), coalesce(jn ->> 'finPlan', ''), fsn);
    end if;
    -- ajuste manual del avance igual al calculado = sin ajuste
    if jsonb_typeof(jn -> 'avanceManual') = 'number' and (jn -> 'avanceManual') is distinct from (jo -> 'avanceManual') then
      cc := public.apih_avance_calc(jn, new.id);
      if round((jn ->> 'avanceManual')::numeric)::int = cc then jn := jn || jsonb_build_object('avanceManual', null); end if;
    end if;
    jn := public.apih_avance_fila(jn, new.id, public.apih_hoy());
  end if;

  new.datos := 'p1.' || jn::text;
  new.area  := public.apih_area_de(new.lista, jn);
  insert into public.auditoria(email, accion, lista, id_registro, area, toco_montos)
    values (new.modificado_por, lower(tg_op), new.lista, new.id, new.area, tocó);
  return new;
end $$;

create or replace function public.apih_hijos_area() returns trigger language plpgsql security definer set search_path = public as
$$
declare i0 text := coalesce(current_setting('apih.interno', true), ''); d0 text := coalesce(current_setting('apih.derivado', true), '');
begin
  if tg_op = 'UPDATE' and old.area is not distinct from new.area then return null; end if;
  perform set_config('apih.interno', 'on', true); perform set_config('apih.derivado', 'on', true);
  update public.registros set area = new.area
   where lista in ('APIH_Hitos','APIH_Riesgos','APIH_Decisiones','APIH_Compromisos','APIH_Cambios','APIH_Documentos','APIH_Notas','APIH_Bitacora')
     and area is distinct from new.area
     and case when left(substr(datos, 4), 1) = '{' then substr(datos, 4)::jsonb ->> 'ini' end = new.id;
  perform set_config('apih.interno', i0, true); perform set_config('apih.derivado', d0, true);
  return null;
end $$;
revoke all on function public.apih_hijos_area() from public, anon, authenticated;
drop trigger if exists apih_hijos_area on public.registros;
create trigger apih_hijos_area after insert or update on public.registros for each row
  when (new.lista in ('APIH_Proyectos', 'APIH_Propuestas')) execute function public.apih_hijos_area();

create or replace function public.apih_eliminar_iniciativa(p_id text) returns jsonb language plpgsql security definer set search_path = public as
$$ declare r public.registros; x jsonb; n int; decs text[];
begin
  if public.apih_rol() is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  r := public.apih_ini(p_id);
  if r.id is null then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002'; end if;
  if not public.apih_edita_area(r.area) then raise exception 'APIH: sin permiso sobre el área de la iniciativa' using errcode = '42501'; end if;
  x := substr(r.datos, 4)::jsonb;
  select coalesce(array_agg(id), '{}') into decs from public.registros where lista = 'APIH_Decisiones' and substr(datos, 4)::jsonb ->> 'ini' = p_id;
  perform set_config('apih.interno', 'on', true);
  -- sin huérfanos: comités y dependencias de otras iniciativas
  update public.registros set datos = 'p1.' || jsonb_set(substr(datos, 4)::jsonb, '{decisiones}',
      coalesce((select jsonb_agg(v) from jsonb_array_elements(substr(datos, 4)::jsonb -> 'decisiones') v where not (v #>> '{}') = any (decs)), '[]'::jsonb))::text
    where lista = 'APIH_Comites' and jsonb_typeof(substr(datos, 4)::jsonb -> 'decisiones') = 'array' and cardinality(decs) > 0;
  update public.registros set datos = 'p1.' || jsonb_set(substr(datos, 4)::jsonb, '{deps}',
      coalesce((select jsonb_agg(v) from jsonb_array_elements(substr(datos, 4)::jsonb -> 'deps') v where v #>> '{}' <> p_id), '[]'::jsonb))::text
    where lista in ('APIH_Proyectos', 'APIH_Propuestas') and jsonb_typeof(substr(datos, 4)::jsonb -> 'deps') = 'array' and substr(datos, 4)::jsonb -> 'deps' ? p_id;
  delete from public.registros where lista in ('APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones', 'APIH_Compromisos', 'APIH_Cambios', 'APIH_Notas', 'APIH_Documentos')
    and substr(datos, 4)::jsonb ->> 'ini' = p_id;
  get diagnostics n = row_count;
  delete from public.registros where lista = r.lista and id = p_id;
  perform set_config('apih.interno', 'off', true);
  -- la anotación conserva el alcance que tenía la iniciativa: su título no pasa a la bitácora común
  perform set_config('apih.area_fija', coalesce(r.area, ''), true);
  perform public.apih_bitacora_cmd(p_id, 'Cambio', case when r.lista = 'APIH_Propuestas' then 'Propuesta' else 'Proyecto' end || ' eliminada: ' || coalesce(x ->> 'titulo', p_id), n || ' registro(s) asociados');
  perform set_config('apih.area_fija', '', true);
  return jsonb_build_object('id', p_id, 'registros', n);
end $$;

-- montos escritos dentro del texto de la bitácora
create or replace function public.apih_sin_montos(t text) returns text language sql immutable as
$$ select regexp_replace(regexp_replace(regexp_replace(t,
     '(Presupuesto|Costo estimado): [^;]*', '\1: (reservado)', 'g'),
     '(\[Misión del mes · Presupuesto\] (Consumido|Consumo confirmado sin cambios)).*$', '\1'),
     '( presupuesto )-?[0-9][0-9.,]*', '\1(reservado)', 'g') $$;
-- lo que ve de un registro quien no tiene permiso de montos (incluye línea base anidada y texto de bitácora)
create or replace function public.apih_datos_sin_montos(p_lista text, p_datos text) returns text language plpgsql stable security definer set search_path = public as
$$
declare j jsonb := substr(p_datos, 4)::jsonb;
begin
  j := j - (select coalesce(array_agg(clave), '{}') from public.claves_monto);
  if jsonb_typeof(j) = 'object' then
    if jsonb_typeof(j -> 'base') = 'object' then j := jsonb_set(j, '{base}', (j -> 'base') - 'pres'); end if;
    if jsonb_typeof(j -> 'baseHist') = 'array' then
      j := jsonb_set(j, '{baseHist}', coalesce((select jsonb_agg(case when jsonb_typeof(b) = 'object' then b - 'pres' else b end order by n) from jsonb_array_elements(j -> 'baseHist') with ordinality t(b, n)), '[]'::jsonb)); end if;
    if p_lista = 'APIH_Bitacora' and jsonb_typeof(j -> 'texto') = 'string' then j := jsonb_set(j, '{texto}', to_jsonb(public.apih_sin_montos(j ->> 'texto'))); end if;
  end if;
  return 'p1.' || j::text;
end $$;
revoke all on function public.apih_sin_montos(text) from public, anon;
revoke all on function public.apih_datos_sin_montos(text, text) from public, anon;
grant execute on function public.apih_sin_montos(text), public.apih_datos_sin_montos(text, text) to authenticated;

create or replace view public.registros_v as
select r.lista, r.id, r.actualizado, r.modificado_por, r.area,
       case when public.apih_ve_montos() then r.datos
            else public.apih_datos_sin_montos(r.lista, r.datos) end as datos,
       (public.apih_escribe(r.lista, r.id, r.area) and public.apih_es_dueno(r.lista, r.id, r.propietario)) as puede_editar
from public.registros r
where public.apih_rol() is not null and public.apih_ve_area(r.area) and r.lista <> 'APIH_Claves' and public.apih_lee_config(r.lista, r.id)
  and public.apih_es_dueno(r.lista, r.id, r.propietario);
revoke all on public.registros_v from public, anon, authenticated;
grant select on public.registros_v to authenticated;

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
  if not public.apih_ve_montos() then d := d - array['presupuesto', 'gastado', 'beneficio', 'ahorroReal']; end if;   -- sin permiso de montos no se escriben ni se comparan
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

create or replace function public.apih_confirmar_consumo(p_id text) returns jsonb language plpgsql security definer set search_path = public as
$$
declare ir public.registros; i jsonb;
begin
  ir := public.apih_puede_ini(p_id); i := substr(ir.datos, 4)::jsonb;
  if not public.apih_ve_montos() then raise exception 'APIH: tu rol no registra montos' using errcode = '42501'; end if;
  perform public.apih_bitacora_cmd(p_id, 'Comentario', '[Misión del mes · Presupuesto] Consumo confirmado sin cambios (' || public.apih_fmt_n(nullif(i ->> 'gastado', '')::numeric) || ' de ' || public.apih_fmt_n(nullif(i ->> 'presupuesto', '')::numeric) || ')');
  return jsonb_build_object('id', p_id);
end $$;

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

create or replace function public.apih_guardar_decision(p_id text, p_datos jsonb) returns jsonb language plpgsql security definer set search_path = public as
$$
declare hoy date := public.apih_hoy(); nw boolean := p_id is null or btrim(p_id) = ''; r public.registros; x0 jsonb := '{}'::jsonb; x jsonb;
  ir public.registros; id_ text; maxd int := public.apih_cfg_num('decMaxDias')::int; c0 text; c1 text; es_prop boolean;
begin
  if public.apih_rol() is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  if not nw then
    select * into r from public.registros where lista = 'APIH_Decisiones' and id = p_id for update;
    if not found then raise exception 'APIH: la decisión % no existe', p_id using errcode = 'P0002'; end if;
    x0 := substr(r.datos, 4)::jsonb;
    if not public.apih_edita_area(r.area) then raise exception 'APIH: sin permiso sobre el área de la decisión' using errcode = '42501'; end if;
  end if;
  -- el estado y la resolución solo cambian con apih_resolver_decision
  x := x0 || public.apih_limpiar(p_datos, array['id', 'estado', 'resolucion', 'fResol', 'aplicada', 'escalada', 'area']);
  if nw then x := jsonb_build_object('tipo', 'Iniciar', 'estado', 'Pendiente', 'resolucion', '', 'fResol', null, 'aplicada', false) || x; end if;
  if public.apih_txt(x, 'titulo') is null then perform public.apih_err('escribe la pregunta o decisión', 'titulo'); end if;
  if coalesce(x ->> 'tipo', '') not in ('Iniciar', 'Acelerar', 'Mantener', 'Pausar', 'Cancelar') then perform public.apih_err('tipo de decisión inválido', 'tipo'); end if;
  if public.apih_txt(x, 'limite') is null then perform public.apih_err('la fecha límite es obligatoria', 'limite'); end if;
  if (x ->> 'limite')::date > hoy + maxd then perform public.apih_err('el plazo máximo de una decisión es de ' || maxd || ' días', 'limite'); end if;
  if public.apih_txt(x, 'ini') is null and not public.apih_edita_area(null) then raise exception 'APIH: sin permiso para registrar sin iniciativa' using errcode = '42501', hint = 'ini'; end if;
  if public.apih_txt(x, 'ini') is not null then
    ir := public.apih_puede_ini(x ->> 'ini'); es_prop := ir.lista = 'APIH_Propuestas';
    if x ->> 'tipo' = 'Iniciar' and not es_prop then perform public.apih_err('«Iniciar» aplica solo a propuestas', 'tipo'); end if;
    if x ->> 'tipo' = 'Acelerar' and es_prop then perform public.apih_err('«Acelerar» aplica solo a proyectos', 'tipo'); end if;
    x := x || jsonb_build_object('area', coalesce(public.apih_area_vis(ir.area), 'BISE'));
  else
    x := (x - 'ini') || jsonb_build_object('area', coalesce(x0 ->> 'area', 'BISE'));
  end if;
  if public.apih_txt(x, 'comite') is not null and not exists (select 1 from public.registros where lista = 'APIH_Comites' and id = x ->> 'comite') then
    perform public.apih_err('el comité elegido no existe', 'comite'); end if;
  id_ := case when nw then public.apih_nuevo_id('APIH_Decisiones', 'DEC') else p_id end;
  perform public.apih_escribir('APIH_Decisiones', id_, x);
  -- el comité lleva la lista de sus decisiones: se mueve en la misma transacción
  c0 := public.apih_txt(x0, 'comite'); c1 := public.apih_txt(x, 'comite');
  if c0 is distinct from c1 then
    perform set_config('apih.interno', 'on', true);
    update public.registros set datos = 'p1.' || jsonb_set(substr(datos, 4)::jsonb, '{decisiones}',
        coalesce((select jsonb_agg(v) from jsonb_array_elements(case when jsonb_typeof(substr(datos, 4)::jsonb -> 'decisiones') = 'array' then substr(datos, 4)::jsonb -> 'decisiones' else '[]'::jsonb end) v where v #>> '{}' <> id_), '[]'::jsonb)
        || case when id = c1 then jsonb_build_array(id_) else '[]'::jsonb end)::text
      where lista = 'APIH_Comites' and id in (coalesce(c0, ''), coalesce(c1, ''));
    perform set_config('apih.interno', 'off', true);
  end if;
  if nw then perform public.apih_bitacora_cmd(x ->> 'ini', 'Decisión', 'Decisión solicitada (' || (x ->> 'tipo') || '): ' || (x ->> 'titulo')); end if;
  return jsonb_build_object('id', id_);
end $$;

create or replace function public.apih_guardar_compromiso(p_id text, p_datos jsonb) returns jsonb language plpgsql security definer set search_path = public as
$$
declare hoy date := public.apih_hoy(); nw boolean := p_id is null or btrim(p_id) = ''; r public.registros; x0 jsonb := '{}'::jsonb; x jsonb; id_ text; ir public.registros;
begin
  if public.apih_rol() is null then raise exception 'APIH: sin perfil' using errcode = '42501'; end if;
  if not nw then
    select * into r from public.registros where lista = 'APIH_Compromisos' and id = p_id for update;
    if not found then raise exception 'APIH: el compromiso % no existe', p_id using errcode = 'P0002'; end if;
    x0 := substr(r.datos, 4)::jsonb;
    if not public.apih_edita_area(r.area) then raise exception 'APIH: sin permiso sobre el área del compromiso' using errcode = '42501'; end if;
  end if;
  -- fecha real, creación y estado inicial los pone el servidor
  x := x0 || public.apih_limpiar(p_datos, array['id', 'fechaReal', 'creada', 'area']);
  if nw then x := jsonb_build_object('estado', 'Abierto', 'fechaReal', null, 'creada', hoy, 'origen', coalesce(public.apih_txt(p_datos, 'origen'), 'manual')) || (x - 'estado' - 'origen'); end if;
  if public.apih_txt(x, 'texto') is null then perform public.apih_err('describe qué se comprometió', 'texto'); end if;
  if public.apih_txt(x, 'resp') is null then perform public.apih_err('indica quién es el responsable', 'resp'); end if;
  if public.apih_txt(x, 'limite') is null then perform public.apih_err('la fecha comprometida es obligatoria', 'limite'); end if;
  if coalesce(x ->> 'limite', '') !~ '^\d{4}-\d{2}-\d{2}$' then perform public.apih_err('fecha comprometida inválida', 'limite'); end if;
  if coalesce(x ->> 'estado', '') not in ('Abierto', 'Cumplido', 'Cancelado') then perform public.apih_err('estado inválido', 'estado'); end if;
  x := x || jsonb_build_object('ini', public.apih_txt(x, 'ini'));
  if public.apih_txt(x, 'ini') is null and not public.apih_edita_area(null) then raise exception 'APIH: sin permiso para registrar sin iniciativa' using errcode = '42501', hint = 'ini'; end if;
  if x ->> 'ini' is not null then ir := public.apih_puede_ini(x ->> 'ini'); end if;
  if not nw and (x ->> 'estado') is distinct from (x0 ->> 'estado') then
    x := x || jsonb_build_object('fechaReal', case when x ->> 'estado' = 'Cumplido' then to_jsonb(hoy::text) else 'null'::jsonb end);
  end if;
  id_ := case when nw then public.apih_nuevo_id('APIH_Compromisos', 'ACU') else p_id end;
  perform public.apih_escribir('APIH_Compromisos', id_, x);
  if nw then
    perform public.apih_bitacora_cmd(x ->> 'ini', 'Cambio', 'Compromiso registrado: ' || (x ->> 'texto') || ' — ' || (x ->> 'resp') || ', ' || to_char((x ->> 'limite')::date, 'DD-MM-YYYY'));
  elsif (x ->> 'estado') is distinct from (x0 ->> 'estado') then
    perform public.apih_bitacora_cmd(x ->> 'ini', 'Cambio', 'Compromiso ' || id_ || ' → ' || (x ->> 'estado') || ': ' || (x ->> 'texto'));
  end if;
  return jsonb_build_object('id', id_);
end $$;

create or replace function public.apih_recordar_avance(p_id text) returns jsonb language plpgsql security definer set search_path = public as
$$
declare ir public.registros; i jsonb;
begin
  if not public.apih_gobierna() then raise exception 'APIH: solo quien gobierna envía recordatorios' using errcode = '42501'; end if;
  if public.apih_solo_lectura() then raise exception 'APIH: en solo lectura no se registran acciones' using errcode = '42501'; end if;
  ir := public.apih_ini(p_id);
  if ir.id is null or not public.apih_ve_area(ir.area) then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002'; end if;
  i := substr(ir.datos, 4)::jsonb;
  perform public.apih_bitacora_cmd(p_id, 'Comentario', 'Recordatorio del Reglas PMO: solicitar actualización de avance a ' || coalesce(i ->> 'lider', '—') || '.');
  return jsonb_build_object('id', p_id, 'lider', i ->> 'lider');
end $$;

create or replace function public.apih_accion_recuperacion(p_id text) returns jsonb language plpgsql security definer set search_path = public as
$$
declare ir public.registros; i jsonb; cr public.registros; c jsonb; aid text := 'ACC-' || substr(md5(random()::text), 1, 4);
begin
  if not public.apih_gobierna() then raise exception 'APIH: solo quien gobierna crea acciones de comité' using errcode = '42501'; end if;
  if public.apih_solo_lectura() then raise exception 'APIH: en solo lectura no se registran acciones' using errcode = '42501'; end if;
  ir := public.apih_ini(p_id);
  if ir.id is null or not public.apih_ve_area(ir.area) then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002'; end if;
  i := substr(ir.datos, 4)::jsonb;
  select * into cr from public.registros r where r.lista = 'APIH_Comites' and left(substr(r.datos, 4), 1) = '{' and substr(r.datos, 4)::jsonb ->> 'estado' = 'Programado'
    order by substr(r.datos, 4)::jsonb ->> 'fecha' limit 1 for update;
  if not found then raise exception 'APIH: no hay un comité programado' using errcode = '22023'; end if;
  c := substr(cr.datos, 4)::jsonb;
  c := c || jsonb_build_object('acciones', coalesce(case when jsonb_typeof(c -> 'acciones') = 'array' then c -> 'acciones' end, '[]'::jsonb)
        || jsonb_build_array(jsonb_build_object('id', aid, 'texto', 'Plan de recuperación de cronograma: ' || (i ->> 'titulo'), 'resp', i ->> 'lider',
                                                'limite', (public.apih_hoy() + 7)::text, 'estado', 'Abierta', 'ini', p_id)));
  perform public.apih_escribir('APIH_Comites', cr.id, c);
  perform public.apih_bitacora_cmd(p_id, 'Cambio', 'Acción de recuperación creada por el Reglas PMO');
  return jsonb_build_object('id', aid, 'comite', cr.id);
end $$;

-- Datos existentes: recalcular el alcance heredado (los huérfanos quedan restringidos) y las anotaciones de eliminación
select set_config('apih.interno', 'on', false);
select set_config('apih.derivado', 'on', false);
update public.registros r set area = public.apih_area_de(r.lista, substr(r.datos, 4)::jsonb)
 where r.lista in ('APIH_Hitos','APIH_Riesgos','APIH_Decisiones','APIH_Compromisos','APIH_Cambios','APIH_Documentos','APIH_Notas','APIH_Bitacora')
   and case when left(substr(r.datos, 4), 1) = '{' then coalesce(substr(r.datos, 4)::jsonb ->> 'ini', '') <> '' else false end
   and r.area is distinct from public.apih_area_de(r.lista, substr(r.datos, 4)::jsonb);
update public.registros set area = '@__huerfano'
 where lista = 'APIH_Bitacora' and area is null
   and case when left(substr(datos, 4), 1) = '{' then substr(datos, 4)::jsonb ->> 'texto' ~ '^(Proyecto|Propuesta) eliminada: ' else false end;
select set_config('apih.derivado', '', false);
select set_config('apih.interno', '', false);
