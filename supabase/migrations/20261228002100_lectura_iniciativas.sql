-- =====================================================================================
-- APIH Prototipo · Lectura para un millón (B1): apih_lista_iniciativas (buscador de los filtros). Sin exponer.
-- Referencia: api/src/commands/listas.ts (listaIniciativas) del Corporativo.
-- =====================================================================================

-- quién llama y la condición que limita las iniciativas (alias i): $1 = fichas de sus proyectos, $2 = sus áreas
create or replace function apih_idx.alcance_ini(p public.perfiles) returns text language sql stable security definer set search_path = public as
$$ select case when p.rol = 'admin' then 'true'
               when public.apih_restringido(p) then '(i.toks && $1 or not i.con_ficha)'
               when p.app_rol = 'Responsable' or p.ve_todo then 'true'
               else '(i.comun or i.toks && $2)' end $$;
-- las palabras escritas (hasta 6), como consulta de prefijos; null si no hay
create or replace function apih_idx.consulta(p_q text) returns tsquery language sql immutable as
$$ select string_agg('''' || w || ''':*', ' & ')::tsquery from (
     select w from unnest(apih_idx.en_orden(p_q)) with ordinality z(w, o) group by w order by min(o) limit 6) y $$;
create or replace function apih_idx.texto(f jsonb, k text) returns text language sql immutable as
$$ select case when jsonb_typeof(f -> k) = 'string' then f ->> k else '' end $$;
revoke all on all functions in schema apih_idx from public, anon, authenticated;

create or replace function public.apih_lista_iniciativas(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  lim int := least(200, greatest(1, coalesce(nullif(p_limite, 0), 20)));
  p public.perfiles; s_area text; s_tipo text; s_persona text; tsq tsquery; w text[]; desde text := 'from apih_idx.iniciativas i where ';
  filas jsonb; n int; ultima text; total bigint;
begin
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  if p.email is null then return '{"filas":[],"cursor":null,"total":0}'::jsonb; end if;
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_tipo := apih_idx.texto(f, 'tipo'); s_persona := apih_idx.texto(f, 'persona'); tsq := apih_idx.consulta(apih_idx.texto(f, 'q'));
  w := array[apih_idx.alcance_ini(p)];
  if f -> 'sb' is distinct from 'true'::jsonb then w := w || 'i.estado is distinct from ''Stand By'''::text; end if;
  if s_area <> '' then w := w || '$3 = any(i.areas_f)'::text; end if;
  if s_tipo in ('prj', 'prop') then w := w || format('i.es_prop = %L::boolean', s_tipo = 'prop'); end if;
  if s_persona <> '' then w := w || 'i.lider_k = left($4, 300) and i.lider = $4'::text; end if;
  if tsq is not null then
    desde := 'from apih_idx.iniciativas i join apih_idx.resumen r on r.id = i.id where ';
    w := w || format('r.busca_it @@ %L::tsquery', tsq);
  end if;
  execute 'select count(*), coalesce(jsonb_agg(jsonb_build_object(''id'', q.id, ''titulo'', q.titulo, ''prop'', q.es_prop) order by q.id), ''[]'')
             from (select i.id, i.titulo, i.es_prop ' || desde || array_to_string(w || case when coalesce(p_cursor, '') <> '' then array['i.id > $5'] else '{}'::text[] end, ' and ')
          || ' order by i.id limit ' || (lim + 1) || ') q'
    into n, filas using public.apih_tok(p.proyectos), p.areas, s_area, s_persona, p_cursor;
  if n > lim then filas := filas - lim; ultima := filas -> (lim - 1) ->> 'id'; end if;
  execute 'select count(*) from (select 1 ' || desde || array_to_string(w, ' and ') || case when tsq is not null then ' limit 10001' else '' end || ') q'
    into total using public.apih_tok(p.proyectos), p.areas, s_area, s_persona, p_cursor;
  return jsonb_build_object('filas', filas, 'cursor', ultima)
       || case when tsq is not null and total > 10000 then '{"total":10000,"totalMinimo":true}'::jsonb else jsonb_build_object('total', total) end;
end $$;
revoke all on function public.apih_lista_iniciativas(jsonb, text, int) from public, anon, authenticated;
