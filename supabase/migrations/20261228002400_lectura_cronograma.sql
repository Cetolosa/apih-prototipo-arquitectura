-- =====================================================================================
-- APIH Prototipo · Lectura para un millón (B4): apih_lista_cronograma (Gantt y Fases). Sin exponer.
-- Referencia: api/src/commands/listaPortafolio.ts (listaCronograma) del Corporativo.
-- =====================================================================================
-- las áreas se ordenan como en la pantalla (localeCompare 'es' sin distinguir mayúsculas)
create collation if not exists apih_idx.es_sin_mayusculas (provider = icu, locale = 'es-u-ks-level2', deterministic = false);

create or replace function public.apih_lista_cronograma(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  lim int := least(200, greatest(1, coalesce(nullif(p_limite, 0), 100)));
  p public.perfiles; s_area text; s_tipo text; s_fases text; s_grupo text; inis text[]; tsq tsquery; w text[]; desde text; g text; cur jsonb; despues text; tras text;
  filas jsonb; n int; ultima text; total bigint;
begin
  select * into p from public.perfiles z where z.email = public.apih_email() and z.activo;
  if p.email is null then return '{"filas":[],"cursor":null,"total":0}'::jsonb; end if;
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_tipo := apih_idx.texto(f, 'tipo'); s_fases := apih_idx.texto(f, 'fases'); s_grupo := apih_idx.texto(f, 'group');
  tsq := apih_idx.consulta(apih_idx.texto(f, 'q')); inis := apih_idx.inis_de(f);
  w := array[apih_idx.alcance_ini(p), 'r.estado not in (''Stand By'', ''Cancelado'')', 'r.inicio <> ''''', 'r.fin <> '''''];
  if s_area <> '' then w := w || '$3 = any(i.areas_f)'::text; end if;
  if inis is not null then w := w || 'r.id = any($4)'::text; end if;
  if s_tipo in ('prj', 'prop') then w := w || format('r.es_prop = %L::boolean', s_tipo = 'prop'); end if;
  if s_fases = 'act' then w := w || 'r.fase_n between 4 and 6 and not r.hecho'::text;   -- 0 a 3: fases de propuesta
  elsif s_fases = 'pipe' then w := w || 'r.fase_n between 0 and 3'::text;
  elsif s_fases = 'live' then w := w || 'not r.hecho'::text; end if;
  if tsq is not null then w := w || format('r.busca @@ %L::tsquery', tsq); end if;
  desde := 'from apih_idx.resumen r join apih_idx.iniciativas i on i.id = r.id where ' || array_to_string(w, ' and ');
  g := case s_grupo when 'area' then 'left(r.area, 400) collate apih_idx.es_sin_mayusculas' when 'fase' then 'r.fase_n' end;

  cur := apih_idx.cursor_de(p_cursor);
  if cur is not null and (jsonb_array_length(cur) <> 3 or s_grupo = 'fase' and jsonb_typeof(cur -> 0) <> 'number') then cur := null; end if;
  if cur is not null then
    tras := '(left(r.inicio, 40) > $6 or (left(r.inicio, 40) = $6 and r.id > $7))';
    despues := case when g is null then tras
                    when s_grupo = 'fase' then format('(%s > $5::int or (%s = $5::int and %s))', g, g, tras)
                    else format('(%s > $5 or (%s = $5 and %s))', g, g, tras) end;
  end if;

  execute 'select count(*), coalesce(jsonb_agg(jsonb_build_object(''id'', q.id, ''lista'', q.lista, ''g'', q.g, ''inicio'', q.inicio) order by q.o), ''[]'')
           from (select s.*, row_number() over () o from (select r.id, r.lista, ' || coalesce(g, '''''::text') || ' g, left(r.inicio, 40) inicio ' || desde || coalesce(' and ' || despues, '')
          || ' order by ' || coalesce(g || ', ', '') || 'left(r.inicio, 40), r.id limit ' || (lim + 1) || ') s) q'
    into n, filas using public.apih_tok(p.proyectos), p.areas, s_area, inis, cur ->> 0, cur ->> 1, cur ->> 2;
  if n > lim then
    filas := filas - lim;
    ultima := apih_idx.cursor_a(filas -> (lim - 1) -> 'g', filas -> (lim - 1) -> 'inicio', filas -> (lim - 1) -> 'id');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', e ->> 'id', 'registro', apih_idx.sin_montos(x.datos, x.lista, p)) order by o), '[]') into filas
    from jsonb_array_elements(filas) with ordinality z(e, o) join public.registros x on x.lista = z.e ->> 'lista' and x.id = z.e ->> 'id';
  execute 'select count(*) ' || desde into total using public.apih_tok(p.proyectos), p.areas, s_area, inis;
  return jsonb_build_object('filas', filas, 'cursor', ultima, 'total', total);
end $$;
revoke all on function public.apih_lista_cronograma(jsonb, text, int) from public, anon, authenticated;
