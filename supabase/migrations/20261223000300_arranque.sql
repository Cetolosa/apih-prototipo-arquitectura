-- Arranque en una sola consulta: listas visibles (mismos permisos que leer registros_v), valores por defecto, contexto y directorio.
create or replace function public.apih_arranque(p_listas text[]) returns jsonb language sql stable security invoker set search_path = public as
$$ select jsonb_build_object(
     'filas', coalesce((select jsonb_agg(jsonb_build_object('lista', lista, 'id', id, 'datos', datos, 'actualizado', actualizado, 'puede_editar', puede_editar) order by lista, id) from public.registros_v where lista = any(p_listas)), '[]'::jsonb),
     'defaults', public.apih_defaults(), 'contexto', public.apih_contexto(), 'personas', public.apih_personas()) $$;
revoke all on function public.apih_arranque(text[]) from public, anon;
grant execute on function public.apih_arranque(text[]) to authenticated;
