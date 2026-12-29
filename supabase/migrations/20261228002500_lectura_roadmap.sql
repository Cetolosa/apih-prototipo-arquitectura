-- =====================================================================================
-- APIH Prototipo · Lectura para un millón (B5): apih_lista_roadmap (entregas por trimestre). Sin exponer.
-- Referencia: api/src/commands/listaPortafolio.ts (listaRoadmap) del Corporativo.
-- =====================================================================================
create or replace function public.apih_lista_roadmap(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  lim int := least(200, greatest(1, coalesce(nullif(p_limite, 0), 100)));
  p public.perfiles; hoy text; s_area text; s_tipo text; s_carril text; s_desde text; inis text[]; tsq tsquery; w text[]; base text; carril text; cortes text[]; cur jsonb; despues text := '';
  ve_pres boolean; filas jsonb; n int; ultima text; resto jsonb;
begin
  select * into p from public.perfiles z where z.email = public.apih_email() and z.activo;
  s_desde := apih_idx.texto(f, 'desde');
  if p.email is null or s_desde !~ '^[0-9]{4}-(01|04|07|10)-01$' then
    return '{"filas":[],"cursor":null,"total":0,"carriles":[],"entregas":[0,0,0,0],"antes":0,"despues":0}'::jsonb;
  end if;
  -- inicio de cada trimestre de la ventana y del siguiente
  cortes := array(select format('%s-%s-01', left(s_desde, 4)::int + (substr(s_desde, 6, 2)::int - 1 + 3 * k) / 12, lpad(((substr(s_desde, 6, 2)::int - 1 + 3 * k) % 12 + 1)::text, 2, '0'))
                    from generate_series(0, 4) k order by k);
  hoy := public.apih_hoy()::text; ve_pres := apih_idx.ve_monto(p, 'presupuesto');
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_tipo := apih_idx.texto(f, 'tipo'); tsq := apih_idx.consulta(apih_idx.texto(f, 'q')); inis := apih_idx.inis_de(f);
  s_carril := apih_idx.texto(f, 'lane');
  carril := case s_carril when 'area' then 'left(r.area, 400)' when 'lider' then 'left(r.lider, 200)' when 'fase' then 'left(r.fase, 100)' else '''''::text' end;
  w := array[apih_idx.alcance_ini(p), 'r.estado not in (''Stand By'', ''Cancelado'')'];
  if s_area <> '' then w := w || '$3 = any(i.areas_f)'::text; end if;
  if inis is not null then w := w || 'r.id = any($4)'::text; end if;
  if s_tipo in ('prj', 'prop') then w := w || format('r.es_prop = %L::boolean', s_tipo = 'prop'); end if;
  if f -> 'hideDone' = 'true'::jsonb then w := w || 'not r.hecho'::text; end if;
  if tsq is not null then w := w || format('r.busca @@ %L::tsquery', tsq); end if;
  base := 'select r.id, r.lista, (' || carril || ') collate "C" carril, (left(coalesce(apih_idx.fin_hoy(r.fc, r.sube, $5), r.fin_alt), 10)) collate "C" fin, r.presupuesto, r.moneda from '
       || apih_idx.resumen_desde(p.rol = 'admin') || ' r join apih_idx.iniciativas i on i.id = r.id where ' || array_to_string(w, ' and ');

  cur := apih_idx.cursor_de(p_cursor);
  if cur is not null and jsonb_array_length(cur) <> 3 then cur := null; end if;
  if cur is not null then despues := ' and (e.carril > $7 or (e.carril = $7 and (e.fin > $8 or (e.fin = $8 and e.id > $9))))'; end if;

  execute 'select count(*), coalesce(jsonb_agg(jsonb_build_object(''id'', q.id, ''lista'', q.lista, ''carril'', q.carril, ''fin'', q.fin) order by q.carril, q.fin, q.id), ''[]'')
             from (select e.id, e.lista, e.carril, e.fin from (' || base || ') e where e.fin >= ($6::text[])[1] and e.fin < ($6::text[])[5]' || despues
          || ' order by e.carril, e.fin, e.id limit ' || (lim + 1) || ') q'
    into n, filas using public.apih_tok(p.proyectos), p.areas, s_area, inis, hoy, cortes, cur ->> 0, cur ->> 1, cur ->> 2;
  if n > lim then
    filas := filas - lim;
    ultima := apih_idx.cursor_a(filas -> (lim - 1) -> 'carril', filas -> (lim - 1) -> 'fin', filas -> (lim - 1) -> 'id');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', e ->> 'id', 'registro', apih_idx.sin_montos(x.datos, x.lista, p)) order by o), '[]') into filas
    from jsonb_array_elements(filas) with ordinality z(e, o) join public.registros x on x.lista = z.e ->> 'lista' and x.id = z.e ->> 'id';

  -- carriles y trimestres: sobre todo lo filtrado
  execute 'with e as materialized (' || base || '),
      m as (select carril, moneda, sum(presupuesto order by id) p from e where presupuesto <> 0 and $7 group by carril, moneda),
      c as (select carril, count(*) n from e group by carril),
      t as (select count(*) filter (where fin <> '''' and fin < ($6::text[])[1]) antes, count(*) filter (where fin >= ($6::text[])[5]) despues,
                   count(*) filter (where fin >= ($6::text[])[1] and fin < ($6::text[])[2]) q0, count(*) filter (where fin >= ($6::text[])[2] and fin < ($6::text[])[3]) q1,
                   count(*) filter (where fin >= ($6::text[])[3] and fin < ($6::text[])[4]) q2, count(*) filter (where fin >= ($6::text[])[4] and fin < ($6::text[])[5]) q3 from e)
    select jsonb_build_object(''total'', q0 + q1 + q2 + q3, ''entregas'', jsonb_build_array(q0, q1, q2, q3), ''antes'', antes, ''despues'', despues,
      ''carriles'', coalesce((select jsonb_agg(jsonb_build_object(''carril'', c.carril, ''n'', c.n, ''presupuesto'',
                       coalesce((select jsonb_object_agg(m.moneda, m.p) from m where m.carril = c.carril), ''{}'')) order by c.carril) from c), ''[]''))
      from t'
    into resto using public.apih_tok(p.proyectos), p.areas, s_area, inis, hoy, cortes, ve_pres;
  return jsonb_build_object('filas', filas, 'cursor', ultima) || resto;
end $$;
revoke all on function public.apih_lista_roadmap(jsonb, text, int) from public, anon, authenticated;
