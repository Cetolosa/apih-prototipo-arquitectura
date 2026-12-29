-- =====================================================================================
-- APIH Prototipo · Lectura por pantalla: apih_iniciativas_de (filtro por persona). Sin exponer.
-- Referencia: api/src/commands/contadores.ts (iniciativasDe) del Corporativo: iniciativas en que la persona responde un hito,
-- es dueña de un riesgo o solicita una decisión. Usa los conteos de apih_responsables, con sus mismas reglas de visibilidad.
-- =====================================================================================
create or replace function public.apih_iniciativas_de(p_filtros jsonb default '{}'::jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare p public.perfiles; r jsonb; s text := case when jsonb_typeof(p_filtros -> 'persona') = 'string' then p_filtros ->> 'persona' else '' end;
begin
  if s = '' or length(s) > 200 then raise exception 'APIH: falta la persona' using errcode = '22023'; end if;
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  if p.email is null then return '[]'::jsonb; end if;
  execute 'select coalesce(jsonb_agg(q.ini order by q.ini), ''[]'') from (select distinct h.ini from apih_idx.personas h where h.persona = $3 and ' || apih_idx.ve_personas(p) || ') q'
    into r using public.apih_tok(p.proyectos), p.areas, s;
  return r;
end $$;
revoke all on function public.apih_iniciativas_de(jsonb) from public, anon, authenticated;
