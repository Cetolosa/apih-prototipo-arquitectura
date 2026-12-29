-- =====================================================================================
-- APIH Prototipo · Lectura por pantalla: apih_lista_registros (registros por código). Sin exponer.
-- Referencia: api/src/commands/listaRegistros.ts (listaRegistros) del Corporativo. Entra por la clave primaria: no usa tablas derivadas.
-- =====================================================================================

-- textos no vacíos y de hasta 100 caracteres de un arreglo, sin repetidos y en su orden
create or replace function apih_idx.textos(v jsonb) returns text[] language sql immutable as
$$ select coalesce(array(select x from (select e #>> '{}' x, o from jsonb_array_elements(case when jsonb_typeof(v) = 'array' then v else '[]'::jsonb end) with ordinality a(e, o)
                                         where jsonb_typeof(e) = 'string') z where x <> '' and length(x) <= 100 group by x order by min(o)), '{}') $$;

create or replace function public.apih_lista_registros(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  v_listas text[] := apih_idx.textos(f -> 'listas'); v_ids text[] := apih_idx.textos(f -> 'ids'); ve boolean; filas jsonb;
begin
  if cardinality(v_listas) = 0 or not v_listas <@ array['APIH_Proyectos', 'APIH_Propuestas', 'APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones', 'APIH_Cambios', 'APIH_Compromisos', 'APIH_Bitacora'] then
    raise exception 'APIH: lista no admitida' using errcode = '22023';
  end if;
  if cardinality(v_ids) > 200 then raise exception 'APIH: se admiten hasta 200 códigos por llamada' using errcode = '22023'; end if;
  if public.apih_rol() is null then return '{"filas":[],"cursor":null}'::jsonb; end if;
  ve := public.apih_ve_montos();
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'lista', r.lista, 'registro', z.j, 'puedeEditar', public.apih_escribe(r.lista, r.id, r.area), 'actualizado', r.actualizado)
                            order by r.id collate "C", array_position(v_listas, r.lista)), '[]')
    into filas
    from public.registros r cross join lateral (select apih_idx.registro_de(r.lista, r.datos, ve) j offset 0) z
   where r.lista = any(v_listas) and r.id = any(v_ids) and public.apih_ve_area(r.area) and z.j is not null;
  return jsonb_build_object('filas', filas, 'cursor', null);
end $$;
revoke all on all functions in schema apih_idx from public, anon, authenticated;
revoke all on function public.apih_lista_registros(jsonb, text, int) from public, anon, authenticated;
