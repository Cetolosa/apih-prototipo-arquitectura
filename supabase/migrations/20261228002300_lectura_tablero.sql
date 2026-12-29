-- =====================================================================================
-- APIH Prototipo · Lectura para un millón (B3): apih_lista_tablero (tarjetas por fase). Sin exponer.
-- Referencia: api/src/commands/listaPortafolio.ts (listaTablero) del Corporativo.
-- =====================================================================================
create or replace function public.apih_lista_tablero(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  fases text[] := array['Recepción', 'Evaluación', 'Caso de Negocio', 'Aprobación', 'Planificación', 'Ejecución', 'Transición', 'Cierre'];
  p public.perfiles; s_area text; s_tipo text; inis text[]; tsq tsquery; w text[]; desde text; limites int[] := '{}'; x text; v text;
  columnas jsonb; total bigint; propuestas bigint; filas jsonb;
begin
  select * into p from public.perfiles z where z.email = public.apih_email() and z.activo;
  if p.email is null then return '{"filas":[],"cursor":null,"total":0,"propuestas":0,"columnas":{}}'::jsonb; end if;
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_tipo := apih_idx.texto(f, 'tipo'); tsq := apih_idx.consulta(apih_idx.texto(f, 'q')); inis := apih_idx.inis_de(f);
  foreach x in array fases loop
    v := case when jsonb_typeof(f -> 'limites' -> x) in ('number', 'string') then f -> 'limites' ->> x end;
    limites := limites || least(500, greatest(1, coalesce(nullif(case when v ~ '^\s*-?\d{1,9}(\.\d+)?\s*$' then trunc(v::numeric)::int end, 0), 50)));
  end loop;

  w := array[apih_idx.alcance_ini(p), 'r.estado <> ''Stand By'''];
  if s_area <> '' then w := w || '$3 = any(i.areas_f)'::text; end if;
  if inis is not null then w := w || 'r.id = any($4)'::text; end if;
  if s_tipo in ('prj', 'prop') then w := w || format('r.es_prop = %L::boolean', s_tipo = 'prop'); end if;
  if apih_idx.texto(f, 'resp') <> '' then w := w || format('r.lider = %L', apih_idx.texto(f, 'resp')); end if;
  if f -> 'hideDone' = 'true'::jsonb then w := w || 'not r.hecho'::text; end if;
  if tsq is not null then w := w || format('r.busca @@ %L::tsquery', tsq); end if;
  desde := 'from apih_idx.resumen r join apih_idx.iniciativas i on i.id = r.id where ' || array_to_string(w, ' and ');

  execute 'select coalesce(jsonb_object_agg(($5::text[])[fase_n + 1], jsonb_build_object(''total'', n, ''propuestas'', props, ''afase'', apih_idx.redondear(af / n))) filter (where fase_n >= 0), ''{}''),
                  coalesce(sum(n), 0)::bigint, coalesce(sum(props), 0)::bigint
             from (select r.fase_n, count(*) n, count(*) filter (where r.es_prop) props, sum(r.afase order by r.id) af ' || desde || ' group by r.fase_n) g'
    into columnas, total, propuestas using public.apih_tok(p.proyectos), p.areas, s_area, inis, fases;
  -- cada columna lee solo sus primeras tarjetas
  execute 'select coalesce(jsonb_agg(jsonb_build_object(''id'', e.id, ''registro'', apih_idx.sin_montos(x.datos, x.lista, $7)) order by n.k, e.id), ''[]'')
             from unnest($6::int[]) with ordinality n(lim, k)
            cross join lateral (select r.id, r.lista ' || desde || ' and r.fase_n = n.k - 1 order by r.id limit n.lim) e
             join public.registros x on x.lista = e.lista and x.id = e.id'
    into filas using public.apih_tok(p.proyectos), p.areas, s_area, inis, fases, limites, p;
  return jsonb_build_object('filas', filas, 'cursor', null, 'total', total, 'propuestas', propuestas, 'columnas', columnas);
end $$;
revoke all on function public.apih_lista_tablero(jsonb, text, int) from public, anon, authenticated;
