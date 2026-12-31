-- H07 · Edición concurrente: el Prototipo aplica la misma regla que el Corporativo (api/src/domain/concurrencia.ts).
-- p_antes = cómo estaba cada dato cambiado al abrir; p_version = versión de la fila de ajustes leída.
-- Si lo guardado ya no es eso (ni lo que se quiere dejar) se rechaza con HTTP 409 sin escribir.
-- Cada comando conserva su función original (renombrada a …__i, sin acceso desde la API) y se le antepone el control,
-- con la fila bloqueada, en la misma transacción. La migración se puede repetir.

create or replace function public.apih_conflicto(campo text) returns void language plpgsql as
$$ begin raise exception 'APIH: otra persona cambió «%» mientras editabas: cierra, revisa el valor actual y vuelve a guardar', campo using errcode = 'PT409', hint = campo; end $$;

-- valor comparable: vacío, falso y ausente son lo mismo; el texto sin espacios sobrantes
create or replace function public.apih_norma(v jsonb) returns text language sql immutable as
$$ select case when v is null or v in ('null'::jsonb, '""'::jsonb, 'false'::jsonb, '[]'::jsonb) then ''
              when jsonb_typeof(v) = 'string' then btrim(replace(v #>> '{}', E'\r\n', E'\n'), E' \t\n\r') else v::text end $$;
create or replace function public.apih_canon(v jsonb) returns text language plpgsql immutable as
$$ begin
  if jsonb_typeof(v) = 'array' and v <> '[]'::jsonb then
    return (select jsonb_agg(to_jsonb(public.apih_canon(x)) order by n)::text from jsonb_array_elements(v) with ordinality t(x, n)); end if;
  if jsonb_typeof(v) = 'object' then
    return coalesce((select jsonb_object_agg(key, public.apih_canon(value))::text from jsonb_each(v)), '{}'); end if;
  return public.apih_norma(v);
end $$;
create or replace function public.apih_sin_cambios(actual jsonb, previo jsonb, nuevo jsonb, campo text) returns void language plpgsql as
$$ begin
  if public.apih_canon(actual) <> public.apih_canon(previo) and public.apih_canon(actual) <> public.apih_canon(nuevo) then perform public.apih_conflicto(campo); end if;
end $$;
create or replace function public.apih_conjunto(v jsonb) returns text language sql immutable as
$$ select coalesce((select string_agg(btrim(x), ',' order by btrim(x) collate "C") from jsonb_array_elements_text(case when jsonb_typeof(v) = 'array' then v else '[]'::jsonb end) x where btrim(x) <> ''), '') $$;

create or replace function public.apih_comparar_antes(j jsonb, antes jsonb, datos jsonb, montos boolean default true) returns void language plpgsql as
$$
declare k text; actual text; previo text; nuevo text;
begin
  if jsonb_typeof(antes) is distinct from 'object' or jsonb_typeof(datos) is distinct from 'object' then return; end if;
  for k in select jsonb_object_keys(datos) loop
    continue when not antes ? k or (not montos and k in ('presupuesto', 'gastado', 'beneficio', 'ahorroReal'));
    if k = 'areaArr' then
      actual := public.apih_conjunto(to_jsonb(public.apih_areas(j ->> 'area'))); previo := public.apih_conjunto(antes -> k); nuevo := public.apih_conjunto(datos -> k);
    elsif j ? k or k in ('desc', 'peso', 'subfase', 'ini', 'comite') then   -- el servidor no guarda estos datos vacíos: si faltan, alguien los borró
      actual := public.apih_norma(j -> k); previo := public.apih_norma(antes -> k); nuevo := public.apih_norma(datos -> k);
    else continue;
    end if;
    if actual <> previo and actual <> nuevo then perform public.apih_conflicto(k); end if;
  end loop;
end $$;

-- datos de una fila, bloqueada hasta el final de la transacción
create or replace function public.apih_bloqueada(p_listas text[], p_id text) returns public.registros language plpgsql security definer set search_path = public as
$$ declare r public.registros;
begin
  perform pg_advisory_xact_lock(hashtext('apih_escritura'));
  select * into r from public.registros where lista = any (p_listas) and id = p_id limit 1 for update;
  return r;
end $$;
create or replace function public.apih_fila_json(datos text) returns jsonb language sql immutable as
$$ select case when left(datos, 4) = 'p1.{' then substr(datos, 4)::jsonb else '{}'::jsonb end $$;

create or replace function public.apih_sin_cambios_ajenos(p_listas text[], p_id text, p_antes jsonb, p_datos jsonb) returns void language plpgsql security definer set search_path = public as
$$ declare r public.registros;
begin
  if p_id is null or jsonb_typeof(p_antes) is distinct from 'object' or jsonb_typeof(p_datos) is distinct from 'object' then return; end if;
  r := public.apih_bloqueada(p_listas, p_id);
  if r.id is null or not public.apih_ve_area(r.area) then return; end if;   -- quien no ve el registro no puede sondear sus valores
  perform public.apih_comparar_antes(public.apih_fila_json(r.datos), p_antes, p_datos, public.apih_ve_montos());
end $$;

drop function if exists public.apih_guardar_iniciativa__i(text, text, jsonb);
alter function public.apih_guardar_iniciativa(text, text, jsonb) rename to apih_guardar_iniciativa__i;
revoke all on function public.apih_guardar_iniciativa__i(text, text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_iniciativa(p_id text, p_tipo text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  perform public.apih_sin_cambios_ajenos(array['APIH_Proyectos', 'APIH_Propuestas'], p_id, p_antes, p_datos);
  return public.apih_guardar_iniciativa__i(p_id, p_tipo, p_datos);
end $$;
revoke all on function public.apih_guardar_iniciativa(text, text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_iniciativa(text, text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_guardar_hito__i(text, jsonb);
alter function public.apih_guardar_hito(text, jsonb) rename to apih_guardar_hito__i;
revoke all on function public.apih_guardar_hito__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_hito(p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  perform public.apih_sin_cambios_ajenos(array['APIH_Hitos'], p_id, p_antes, p_datos);
  return public.apih_guardar_hito__i(p_id, p_datos);
end $$;
revoke all on function public.apih_guardar_hito(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_hito(text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_guardar_riesgo__i(text, jsonb);
alter function public.apih_guardar_riesgo(text, jsonb) rename to apih_guardar_riesgo__i;
revoke all on function public.apih_guardar_riesgo__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_riesgo(p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  perform public.apih_sin_cambios_ajenos(array['APIH_Riesgos'], p_id, p_antes, p_datos);
  return public.apih_guardar_riesgo__i(p_id, p_datos);
end $$;
revoke all on function public.apih_guardar_riesgo(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_riesgo(text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_guardar_decision__i(text, jsonb);
alter function public.apih_guardar_decision(text, jsonb) rename to apih_guardar_decision__i;
revoke all on function public.apih_guardar_decision__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_decision(p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  perform public.apih_sin_cambios_ajenos(array['APIH_Decisiones'], p_id, p_antes, p_datos);
  return public.apih_guardar_decision__i(p_id, p_datos);
end $$;
revoke all on function public.apih_guardar_decision(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_decision(text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_guardar_compromiso__i(text, jsonb);
alter function public.apih_guardar_compromiso(text, jsonb) rename to apih_guardar_compromiso__i;
revoke all on function public.apih_guardar_compromiso__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_compromiso(p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  perform public.apih_sin_cambios_ajenos(array['APIH_Compromisos'], p_id, p_antes, p_datos);
  return public.apih_guardar_compromiso__i(p_id, p_datos);
end $$;
revoke all on function public.apih_guardar_compromiso(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_compromiso(text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_guardar_comite__i(text, jsonb);
alter function public.apih_guardar_comite(text, jsonb) rename to apih_guardar_comite__i;
revoke all on function public.apih_guardar_comite__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_comite(p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  perform public.apih_sin_cambios_ajenos(array['APIH_Comites'], p_id, p_antes, p_datos);
  return public.apih_guardar_comite__i(p_id, p_datos);
end $$;
revoke all on function public.apih_guardar_comite(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_comite(text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_nota_guardar__i(text, jsonb);
alter function public.apih_nota_guardar(text, jsonb) rename to apih_nota_guardar__i;
revoke all on function public.apih_nota_guardar__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_nota_guardar(p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  perform public.apih_sin_cambios_ajenos(array['APIH_Notas'], p_id, p_antes, p_datos);
  return public.apih_nota_guardar__i(p_id, p_datos);
end $$;
revoke all on function public.apih_nota_guardar(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_nota_guardar(text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_guardar_documento__i(text, text, jsonb);
alter function public.apih_guardar_documento(text, text, jsonb) rename to apih_guardar_documento__i;
revoke all on function public.apih_guardar_documento__i(text, text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_documento(p_ini text, p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  perform public.apih_sin_cambios_ajenos(array['APIH_Documentos'], p_id, p_antes, p_datos);
  return public.apih_guardar_documento__i(p_ini, p_id, p_datos);
end $$;
revoke all on function public.apih_guardar_documento(text, text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_documento(text, text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_actualizacion_semanal__i(text, jsonb, boolean);
alter function public.apih_actualizacion_semanal(text, jsonb, boolean) rename to apih_actualizacion_semanal__i;
revoke all on function public.apih_actualizacion_semanal__i(text, jsonb, boolean) from public, anon, authenticated;
create or replace function public.apih_actualizacion_semanal(p_id text, p_datos jsonb default '{}'::jsonb, p_sin_novedades boolean default false, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  perform public.apih_sin_cambios_ajenos(array['APIH_Proyectos', 'APIH_Propuestas'], p_id, p_antes, p_datos);
  return public.apih_actualizacion_semanal__i(p_id, p_datos, p_sin_novedades);
end $$;
revoke all on function public.apih_actualizacion_semanal(text, jsonb, boolean, jsonb) from public, anon;
grant execute on function public.apih_actualizacion_semanal(text, jsonb, boolean, jsonb) to authenticated;

drop function if exists public.apih_guardar_subfase__i(text, text, jsonb);
alter function public.apih_guardar_subfase(text, text, jsonb) rename to apih_guardar_subfase__i;
revoke all on function public.apih_guardar_subfase__i(text, text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_subfase(p_ini text, p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare r public.registros; ex jsonb;
begin
  if jsonb_typeof(p_antes) = 'object' then
    r := public.apih_bloqueada(array['APIH_Proyectos', 'APIH_Propuestas'], p_ini);
    if r.id is not null and public.apih_ve_area(r.area) then
      ex := (select e from jsonb_array_elements(case when jsonb_typeof(public.apih_fila_json(r.datos) -> 'subfases') = 'array' then public.apih_fila_json(r.datos) -> 'subfases' else '[]'::jsonb end) e where e ->> 'id' = p_id limit 1);
      if ex is not null then perform public.apih_comparar_antes(ex, p_antes, p_datos); end if;
    end if;
  end if;
  return public.apih_guardar_subfase__i(p_ini, p_id, p_datos);
end $$;
revoke all on function public.apih_guardar_subfase(text, text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_subfase(text, text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_transicion__i(text, text, text, text, date, boolean, text, boolean);
alter function public.apih_transicion(text, text, text, text, date, boolean, text, boolean) rename to apih_transicion__i;
revoke all on function public.apih_transicion__i(text, text, text, text, date, boolean, text, boolean) from public, anon, authenticated;
create or replace function public.apih_transicion(p_id text, p_fase text default null, p_estado text default null, p_motivo text default '', p_rev date default null, p_forzar boolean default false, p_nota text default '', p_reprogramar boolean default false, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$

begin
  -- la fase o el estado ya no son los que la persona veía
  perform public.apih_sin_cambios_ajenos(array['APIH_Proyectos', 'APIH_Propuestas'], p_id, p_antes, p_antes);
  return public.apih_transicion__i(p_id, p_fase, p_estado, p_motivo, p_rev, p_forzar, p_nota, p_reprogramar);
end $$;
revoke all on function public.apih_transicion(text, text, text, text, date, boolean, text, boolean, jsonb) from public, anon;
grant execute on function public.apih_transicion(text, text, text, text, date, boolean, text, boolean, jsonb) to authenticated;

drop function if exists public.apih_nota_fase__i(text, text, text);
alter function public.apih_nota_fase(text, text, text) rename to apih_nota_fase__i;
revoke all on function public.apih_nota_fase__i(text, text, text) from public, anon, authenticated;
create or replace function public.apih_nota_fase(p_ini text, p_fase text, p_nota text, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare r public.registros;
begin
  if jsonb_typeof(p_antes) = 'object' then
    r := public.apih_bloqueada(array['APIH_Proyectos', 'APIH_Propuestas'], p_ini);
    if r.id is not null and public.apih_ve_area(r.area) then
      perform public.apih_comparar_antes(jsonb_build_object('nota', coalesce(public.apih_fila_json(r.datos) -> 'faseNota' -> p_fase, '""'::jsonb)), p_antes, jsonb_build_object('nota', btrim(coalesce(p_nota, ''))));
    end if;
  end if;
  return public.apih_nota_fase__i(p_ini, p_fase, p_nota);
end $$;
revoke all on function public.apih_nota_fase(text, text, text, jsonb) from public, anon;
grant execute on function public.apih_nota_fase(text, text, text, jsonb) to authenticated;

drop function if exists public.apih_comite_quitar__i(text, text, text);
alter function public.apih_comite_quitar(text, text, text) rename to apih_comite_quitar__i;
revoke all on function public.apih_comite_quitar__i(text, text, text) from public, anon, authenticated;
create or replace function public.apih_comite_quitar(p_id text, p_col text, p_ref text, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare r public.registros; t jsonb;
begin
  if jsonb_typeof(p_antes) = 'object' and p_col = 'temas' and p_ref ~ '^\d+$' then   -- el número de orden pudo pasar a otro tema
    r := public.apih_bloqueada(array['APIH_Comites'], p_id);
    t := public.apih_fila_json(r.datos) -> 'temas' -> p_ref::int;
    if t is not null then perform public.apih_comparar_antes(t, p_antes, p_antes); end if;
  end if;
  return public.apih_comite_quitar__i(p_id, p_col, p_ref);
end $$;
revoke all on function public.apih_comite_quitar(text, text, text, jsonb) from public, anon;
grant execute on function public.apih_comite_quitar(text, text, text, jsonb) to authenticated;

create or replace function public.apih_perfil_visto(p public.perfiles) returns jsonb language sql immutable as
$$ select jsonb_build_object('nombre', coalesce(p.nombre, ''), 'cargo', p.cargo, 'appRol', p.app_rol,
  'areas', (select coalesce(jsonb_agg(x order by x collate "C"), '[]'::jsonb) from unnest(p.areas) x), 'proyectos', (select coalesce(jsonb_agg(x order by x collate "C"), '[]'::jsonb) from unnest(p.proyectos) x),
  'veTodo', p.ve_todo, 'veMontos', p.ve_montos, 'gobierna', p.gobierna, 'activo', p.activo) $$;

drop function if exists public.apih_guardar_usuario__i(text, jsonb);
alter function public.apih_guardar_usuario(text, jsonb) rename to apih_guardar_usuario__i;
revoke all on function public.apih_guardar_usuario__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_usuario(p_email text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare a public.perfiles; d public.perfiles; res jsonb; ca jsonb; cd jsonb; v jsonb; k text;
begin
  select * into a from public.perfiles where email = lower(btrim(coalesce(p_email, ''))) for update;
  res := public.apih_guardar_usuario__i(p_email, p_datos);
  if jsonb_typeof(p_antes) = 'object' then
    select * into d from public.perfiles where email = a.email;
    ca := public.apih_perfil_visto(a); cd := public.apih_perfil_visto(d);
    for k in select jsonb_object_keys(ca) loop
      continue when not p_antes ? k;
      v := p_antes -> k;
      if k in ('areas', 'proyectos') then v := (select coalesce(jsonb_agg(x order by x collate "C"), '[]'::jsonb) from jsonb_array_elements_text(case when jsonb_typeof(v) = 'array' then v else '[]'::jsonb end) x); end if;
      perform public.apih_sin_cambios(ca -> k, v, cd -> k, k);
    end loop;
    -- una solicitud que otra persona ya resolvió (activó o rechazó) no se resuelve de nuevo encima
    if p_antes -> 'pendiente' = 'true'::jsonb and not a.pendiente and (a.activo <> d.activo or a.app_rol <> d.app_rol) then perform public.apih_conflicto('pendiente'); end if;
  end if;
  return res;
end $$;
revoke all on function public.apih_guardar_usuario(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_guardar_usuario(text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_hoja_ruta_guardar__i(text, jsonb);
alter function public.apih_hoja_ruta_guardar(text, jsonb) rename to apih_hoja_ruta_guardar__i;
revoke all on function public.apih_hoja_ruta_guardar__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_hoja_ruta_guardar(p_id text, p_datos jsonb, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare a jsonb; d jsonb; res jsonb; k text;
begin
  if jsonb_typeof(p_antes) = 'object' then a := public.apih_fila_json((public.apih_bloqueada(array['APIH_Proyectos', 'APIH_Propuestas'], p_id)).datos); end if;
  res := public.apih_hoja_ruta_guardar__i(p_id, p_datos);
  if a is null then return res; end if;
  d := public.apih_fila_json((public.apih_bloqueada(array['APIH_Proyectos', 'APIH_Propuestas'], p_id)).datos);
  if p_datos ? 'prioritaria' and p_antes ? 'prioritaria' then
    perform public.apih_sin_cambios(to_jsonb(coalesce((a ->> 'prioritaria')::boolean, false)), p_antes -> 'prioritaria', to_jsonb(coalesce((d ->> 'prioritaria')::boolean, false)), 'prioritaria'); end if;
  if p_datos ? 'atencion' and p_antes ? 'atencion' then perform public.apih_sin_cambios(a -> 'atencion', p_antes -> 'atencion', d -> 'atencion', 'atencion'); end if;
  -- texto generado: no reemplaza uno más nuevo que el que se veía
  if p_datos ? 'generado' and jsonb_typeof(p_antes -> 'gen') = 'object' then
    for k in select jsonb_object_keys(p_datos -> 'generado') loop
      if (p_antes -> 'gen') ? k then perform public.apih_sin_cambios(a -> 'ruta' -> 'gen' -> k, p_antes -> 'gen' -> k, d -> 'ruta' -> 'gen' -> k, k); end if;
    end loop;
  end if;
  if jsonb_typeof(p_antes -> 'final') = 'object' then
    for k in select jsonb_object_keys(case when jsonb_typeof(p_datos -> 'final') = 'object' then p_datos -> 'final' else '{}'::jsonb end)
             union select x from jsonb_array_elements_text(case when jsonb_typeof(p_datos -> 'usar') = 'array' then p_datos -> 'usar' else '[]'::jsonb end) x where (a -> 'ruta' -> 'gen') ? x loop
      if (p_antes -> 'final') ? k then perform public.apih_sin_cambios(a -> 'ruta' -> 'fin' -> k, p_antes -> 'final' -> k, d -> 'ruta' -> 'fin' -> k, k); end if;
    end loop;
  end if;
  return res;
end $$;
revoke all on function public.apih_hoja_ruta_guardar(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_hoja_ruta_guardar(text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_fases_fechas__i(text, jsonb);
alter function public.apih_fases_fechas(text, jsonb) rename to apih_fases_fechas__i;
revoke all on function public.apih_fases_fechas__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_fases_fechas(p_id text, p_ff jsonb default null, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare a jsonb; res jsonb;
begin
  if jsonb_typeof(p_antes) = 'object' and p_ff is not null then a := public.apih_fila_json((public.apih_bloqueada(array['APIH_Proyectos'], p_id)).datos); end if;
  res := public.apih_fases_fechas__i(p_id, p_ff);
  if a is not null then
    perform public.apih_sin_cambios(jsonb_build_object('f', a -> 'fasesFechas', 'i', a -> 'inicioPlan', 't', a -> 'finPlan'),
      jsonb_build_object('f', p_antes -> 'fasesFechas', 'i', p_antes -> 'inicioPlan', 't', p_antes -> 'finPlan'),
      jsonb_build_object('f', res -> 'fasesFechas', 'i', res -> 'inicioPlan', 't', res -> 'finPlan'), 'fasesFechas');
  end if;
  return res;
end $$;
revoke all on function public.apih_fases_fechas(text, jsonb, jsonb) from public, anon;
grant execute on function public.apih_fases_fechas(text, jsonb, jsonb) to authenticated;

drop function if exists public.apih_registrar_consumo__i(text, numeric, text);
alter function public.apih_registrar_consumo(text, numeric, text) rename to apih_registrar_consumo__i;
revoke all on function public.apih_registrar_consumo__i(text, numeric, text) from public, anon, authenticated;
create or replace function public.apih_registrar_consumo(p_id text, p_gastado numeric, p_nota text default null, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare a jsonb; res jsonb;
begin
  if jsonb_typeof(p_antes) = 'object' and p_antes ? 'gastado' then a := public.apih_fila_json((public.apih_bloqueada(array['APIH_Proyectos', 'APIH_Propuestas'], p_id)).datos); end if;
  res := public.apih_registrar_consumo__i(p_id, p_gastado, p_nota);
  if a is not null then
    perform public.apih_sin_cambios(to_jsonb(coalesce(nullif(a ->> 'gastado', '')::numeric, 0)::float8), to_jsonb(coalesce(nullif(p_antes ->> 'gastado', '')::numeric, 0)::float8), to_jsonb(p_gastado::float8), 'gastado');
  end if;
  return res;
end $$;
revoke all on function public.apih_registrar_consumo(text, numeric, text, jsonb) from public, anon;
grant execute on function public.apih_registrar_consumo(text, numeric, text, jsonb) to authenticated;

drop function if exists public.apih_confirmar_consumo__i(text);
alter function public.apih_confirmar_consumo(text) rename to apih_confirmar_consumo__i;
revoke all on function public.apih_confirmar_consumo__i(text) from public, anon, authenticated;
create or replace function public.apih_confirmar_consumo(p_id text, p_antes jsonb default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare res jsonb;
begin
  res := public.apih_confirmar_consumo__i(p_id);   -- primero permisos; no se confirma una cifra distinta de la que la persona veía
  if jsonb_typeof(p_antes) = 'object' then perform public.apih_comparar_antes(public.apih_fila_json((public.apih_bloqueada(array['APIH_Proyectos', 'APIH_Propuestas'], p_id)).datos), p_antes, p_antes); end if;
  return res;
end $$;
revoke all on function public.apih_confirmar_consumo(text, jsonb) from public, anon;
grant execute on function public.apih_confirmar_consumo(text, jsonb) to authenticated;

drop function if exists public.apih_guardar_ajuste__i(text, jsonb);
alter function public.apih_guardar_ajuste(text, jsonb) rename to apih_guardar_ajuste__i;
revoke all on function public.apih_guardar_ajuste__i(text, jsonb) from public, anon, authenticated;
create or replace function public.apih_guardar_ajuste(p_clave text, p_valor jsonb, p_version text default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare k text := btrim(coalesce(p_clave, '')); a public.registros; d public.registros; res jsonb;
begin
  a := public.apih_bloqueada(array['APIH_Config'], k);
  res := public.apih_guardar_ajuste__i(p_clave, p_valor);   -- valida clave, permiso y valor, y conserva los pendientes personales
  select * into d from public.registros where lista = 'APIH_Config' and id = k;
  -- reemplazar un ajuste que ya existe exige la versión leída; guardar lo mismo que hay no es conflicto.
  -- No aplica a los contadores (solo suben) ni a los comandos propios de pendientes (leen y escriben en la misma transacción).
  if a.id is not null and k <> 'seq' and coalesce(current_setting('apih.sem', true), 'off') <> 'on'
     and public.apih_valor(a.datos) is distinct from public.apih_valor(d.datos)
     and (coalesce(p_version, '') = '' or p_version::timestamptz is distinct from a.actualizado) then
    if p_version is not null then perform public.apih_conflicto(k); end if;
    raise exception 'APIH: «%» ya tiene un valor guardado: recarga antes de reemplazarlo', k using errcode = 'PT409', hint = k;
  end if;
  return res || case when d.id is null then '{}'::jsonb else jsonb_build_object('version', d.actualizado) end;
end $$;
revoke all on function public.apih_guardar_ajuste(text, jsonb, text) from public, anon;
grant execute on function public.apih_guardar_ajuste(text, jsonb, text) to authenticated;

-- carga desde archivo: cada fila respeta lo que la persona veía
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
        if jsonb_typeof(it -> 'antes') = 'object' then   -- la fila respeta lo que la persona veía
          perform public.apih_sin_cambios_ajenos(case k when 'ini' then array['APIH_Proyectos', 'APIH_Propuestas'] when 'hito' then array['APIH_Hitos'] else array['APIH_Riesgos'] end,
            id_, it -> 'antes', datos);
        end if;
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

-- casillas: si ya está como se pide (lo dejó otra persona) no se repite la escritura ni la bitácora
create or replace function public.apih_comite_marcar(p_id text, p_col text, p_ref text, p_valor boolean) returns jsonb language plpgsql security definer set search_path = public as
$$
declare x jsonb := public.apih_comite_leer(p_id); arr jsonb; it jsonb; n int;
begin
  if p_col not in ('participantes', 'acciones', 'compromisos') then raise exception 'APIH: colección inválida %', p_col using errcode = '22023'; end if;
  arr := case when jsonb_typeof(x -> p_col) = 'array' then x -> p_col else '[]'::jsonb end;
  if p_col = 'participantes' then
    if p_ref !~ '^\d+$' or p_ref::int >= jsonb_array_length(arr) then raise exception 'APIH: el participante % no existe', p_ref using errcode = 'P0002'; end if;
    if coalesce((arr -> p_ref::int ->> 'asistio')::boolean, false) = coalesce(p_valor, false) then return '{}'::jsonb; end if;
    arr := jsonb_set(arr, array[p_ref, 'asistio'], to_jsonb(coalesce(p_valor, false)));
  else
    select (ord - 1)::int, v into n, it from jsonb_array_elements(arr) with ordinality t(v, ord) where v ->> 'id' = p_ref;
    if it is null then raise exception 'APIH: % no existe', p_ref using errcode = 'P0002'; end if;
    if it ->> 'estado' = (case when p_valor then (case p_col when 'acciones' then 'Cerrada' else 'Cumplido' end) else (case p_col when 'acciones' then 'Abierta' else 'Abierto' end) end) then return '{}'::jsonb; end if;
    arr := jsonb_set(arr, array[n::text, 'estado'], to_jsonb(case when p_valor then (case p_col when 'acciones' then 'Cerrada' else 'Cumplido' end) else (case p_col when 'acciones' then 'Abierta' else 'Abierto' end) end));
    perform public.apih_bitacora_cmd(it ->> 'ini', 'Actualización', (case p_col when 'acciones' then 'Acción ' else 'Compromiso ' end) || (case when p_valor then 'cumplido/a: ' else 'reabierto/a: ' end) || coalesce(it ->> 'texto', ''));
  end if;
  perform public.apih_escribir('APIH_Comites', p_id, x || jsonb_build_object(p_col, arr));
  return '{}'::jsonb;
end $$;

create or replace function public.apih_valor(datos text) returns jsonb language sql immutable as
$$ select case when left(datos, 3) = 'p1.' then substr(datos, 4)::jsonb end $$;
revoke all on function public.apih_conflicto(text), public.apih_norma(jsonb), public.apih_canon(jsonb), public.apih_sin_cambios(jsonb, jsonb, jsonb, text), public.apih_conjunto(jsonb),
  public.apih_comparar_antes(jsonb, jsonb, jsonb, boolean), public.apih_bloqueada(text[], text), public.apih_fila_json(text), public.apih_valor(text),
  public.apih_sin_cambios_ajenos(text[], text, jsonb, jsonb), public.apih_perfil_visto(public.perfiles) from public, anon, authenticated;
notify pgrst, 'reload schema';
