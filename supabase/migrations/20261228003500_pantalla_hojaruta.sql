-- =====================================================================================
-- APIH Prototipo · apih_pantalla_hojaruta: códigos de las prioritarias vigentes por nivel de atención. Sin exponer.
-- Referencia: api/src/commands/hojaruta.ts (pantallaHojaRuta) del Corporativo.
-- =====================================================================================
create or replace function public.apih_pantalla_hojaruta(p_filtros jsonb default '{}'::jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  s_area text; s_persona text; suyas text[]; v jsonb; orden text[]; r jsonb;
begin
  if public.apih_rol() is null then return '{"ids":[],"total":0}'::jsonb; end if;
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_persona := apih_idx.texto(f, 'persona');
  if s_persona <> '' then suyas := coalesce(apih_idx.inis_de(f), apih_idx.suyas(s_persona)); end if;
  v := public.apih_cfg() -> 'atencion';
  if jsonb_typeof(v) is distinct from 'array' or v = '[]'::jsonb then orden := array['Urgencia actual', 'En seguimiento prioritario'];
  else select array_agg(coalesce(x ->> 'n', '') order by k) into orden from jsonb_array_elements(v) with ordinality z(x, k);
  end if;
  with l as (select b.id, coalesce(array_position(orden, b.atencion), 100) nivel from apih_idx.portafolio(s_area, suyas) b
              where b.prioritaria and b.en and coalesce(b.estado, '') not in ('Stand By', 'Cancelado', 'Rechazada', 'Aprobada'))
  select jsonb_build_object('ids', (select coalesce(jsonb_agg(id order by nivel, id collate "C"), '[]') from (select * from l order by nivel, id collate "C" limit 200) z),
                            'total', (select count(*) from l)) into r;
  return r;
end $$;
revoke all on function public.apih_pantalla_hojaruta(jsonb) from public, anon, authenticated;
