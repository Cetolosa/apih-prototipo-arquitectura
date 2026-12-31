-- R4 (H07, I04): «Completar con archivo» no aplica encima de lo escrito después de la vista previa.
-- La vista previa entrega la versión de la ficha, hitos y riesgos; al aplicar con esa versión, si algo cambió, hay conflicto (409).
create or replace function public.apih_huella_proyecto(p_ini text) returns text language plpgsql security definer set search_path = public as
$$ begin
  return md5(coalesce((select datos from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = p_ini limit 1), '')
    || coalesce((select string_agg(E'\n' || datos, '' order by lista, datos collate "C") from public.registros
                 where lista in ('APIH_Hitos', 'APIH_Riesgos') and public.apih_fila_json(datos) ->> 'ini' = p_ini), ''));
end $$;
revoke all on function public.apih_huella_proyecto(text) from public, anon, authenticated;

drop function if exists public.apih_importar_proyecto__i(text, jsonb, boolean);
alter function public.apih_importar_proyecto(text, jsonb, boolean) rename to apih_importar_proyecto__i;
revoke all on function public.apih_importar_proyecto__i(text, jsonb, boolean) from public, anon, authenticated;
create or replace function public.apih_importar_proyecto(p_ini text, p_archivo jsonb, p_simular boolean default false, p_version text default null) returns jsonb language plpgsql security definer set search_path = public as
$$
declare actual text; res jsonb;
begin
  perform public.apih_bloqueada(array['APIH_Proyectos', 'APIH_Propuestas'], p_ini);
  actual := public.apih_huella_proyecto(p_ini);
  res := public.apih_importar_proyecto__i(p_ini, p_archivo, p_simular);   -- primero permisos y formato; un conflicto deshace todo
  if coalesce(p_simular, false) then return res || jsonb_build_object('version', actual); end if;
  if p_version is not null and p_version <> actual then perform public.apih_conflicto('el proyecto'); end if;
  return res;
end $$;
revoke all on function public.apih_importar_proyecto(text, jsonb, boolean, text) from public, anon;
grant execute on function public.apih_importar_proyecto(text, jsonb, boolean, text) to authenticated;
notify pgrst, 'reload schema';
