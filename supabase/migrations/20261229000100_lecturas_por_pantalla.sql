-- =====================================================================================
-- APIH Prototipo · La pantalla pasa a usar las lecturas por página y por pantalla (20261228*).
-- 1) Se conceden a authenticated (cada función resuelve quién llama y qué puede ver). anon sigue sin ejecutarlas.
-- 2) apih_tenedores_cartera admite también p_cursor y p_limite, como la llama la pantalla (la API del Corporativo los acepta y no los usa).
-- 3) apih_arranque: avisa que existen («paginas») y deja fuera las listas que la pantalla pide después.
-- =====================================================================================

grant execute on function
  public.apih_lista_hitos(jsonb, text, int), public.apih_lista_riesgos(jsonb, text, int), public.apih_lista_decisiones(jsonb, text, int),
  public.apih_lista_cambios(jsonb, text, int), public.apih_lista_compromisos(jsonb, text, int), public.apih_lista_bitacora(jsonb, text, int),
  public.apih_lista_registros(jsonb, text, int), public.apih_lista_ficha(jsonb, text, int), public.apih_lista_iniciativas(jsonb, text, int),
  public.apih_lista_portafolio(jsonb, text, int), public.apih_lista_tablero(jsonb, text, int), public.apih_lista_cronograma(jsonb, text, int),
  public.apih_lista_roadmap(jsonb, text, int), public.apih_lista_calendario(jsonb, text, int), public.apih_responsables(), public.apih_iniciativas_de(jsonb),
  public.apih_tenedores_cartera(jsonb), public.apih_cielo(jsonb), public.apih_trabajo(jsonb), public.apih_contadores(jsonb), public.apih_inicio(jsonb),
  public.apih_pantalla_resumen(jsonb), public.apih_pantalla_hojaruta(jsonb), public.apih_pantalla_capacidad(jsonb), public.apih_pantalla_analisis(jsonb)
  to authenticated;

create or replace function public.apih_tenedores_cartera(p_filtros jsonb, p_cursor text, p_limite int) returns jsonb language sql stable security definer set search_path = public as
$$ select public.apih_tenedores_cartera(p_filtros) $$;
revoke all on function public.apih_tenedores_cartera(jsonb, text, int) from public, anon;
grant execute on function public.apih_tenedores_cartera(jsonb, text, int) to authenticated;

-- Una lista marcada con «~» (junto a su nombre) no viaja en el arranque. Una base sin esta migración ignora la marca y entrega todo.
create or replace function public.apih_arranque(p_listas text[]) returns jsonb language sql stable security invoker set search_path = public as
$$ select jsonb_build_object(
     'filas', coalesce((select jsonb_agg(jsonb_build_object('lista', lista, 'id', id, 'datos', datos, 'actualizado', actualizado, 'puede_editar', puede_editar) order by lista, id)
       from public.registros_v where lista = any(p_listas) and not (('~' || lista) = any(p_listas))), '[]'::jsonb),
     'paginas', true,
     'defaults', public.apih_defaults(), 'contexto', public.apih_contexto(), 'personas', public.apih_personas()) $$;
revoke all on function public.apih_arranque(text[]) from public, anon;
grant execute on function public.apih_arranque(text[]) to authenticated;
