-- =====================================================================================
-- APIH Prototipo · Lectura por pantalla: apih_lista_ficha (panel y ficha de una iniciativa; con «inis», lo que cuelga de varias). Sin exponer.
-- Referencia: api/src/commands/listaRegistros.ts (listaFicha y hijasDe) del Corporativo.
-- Lo que cuelga de una iniciativa se encuentra en las tablas derivadas de cada lista (ya indexadas por iniciativa): no agrega otra.
-- =====================================================================================
create or replace function public.apih_lista_ficha(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  varias boolean := jsonb_typeof(f -> 'inis') is not distinct from 'array';
  v_inis text[]; v_desde text; v_id text; deps text[] := '{}'; p public.perfiles; ve boolean; todo boolean; restr boolean; ptoks text[];
  cab jsonb := '[]'; hijas jsonb; dep jsonb; refs jsonb;
  nada constant jsonb := '{"filas":[],"cursor":null}';
begin
  if varias then
    v_inis := apih_idx.textos(f -> 'inis'); v_desde := (apih_idx.textos(jsonb_build_array(f -> 'desde')))[1];
    if cardinality(v_inis) > 50 then raise exception 'APIH: se admiten hasta 50 iniciativas por llamada' using errcode = '22023'; end if;
  else
    v_id := (apih_idx.textos(jsonb_build_array(f -> 'ini')))[1];
    if v_id is null then raise exception 'APIH: falta la iniciativa' using errcode = '22023'; end if;
  end if;
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  if p.email is null then return nada; end if;
  restr := public.apih_restringido(p); todo := p.rol = 'admin' or (not restr and (p.app_rol = 'Responsable' or p.ve_todo));
  ve := p.rol = 'admin' or p.ve_montos; ptoks := public.apih_tok(p.proyectos);

  if varias then   -- las que no se ven no aportan nada
    v_inis := array(select i from unnest(v_inis) with ordinality u(i, o) where exists (
                      select 1 from public.registros r where r.lista in ('APIH_Proyectos', 'APIH_Propuestas') and r.id = u.i and public.apih_ve_area(r.area)) order by o);
  else
    select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'lista', r.lista, 'registro', z.j, 'puedeEditar', public.apih_escribe(r.lista, r.id, r.area)) order by l.o), '[]'),
           coalesce(array_agg(d.x order by l.o, d.o) filter (where d.x is not null), '{}')
      into cab, deps
      from unnest(array['APIH_Proyectos', 'APIH_Propuestas']) with ordinality l(n, o)
      join public.registros r on r.lista = l.n and r.id = v_id and public.apih_ve_area(r.area)
     cross join lateral (select apih_idx.registro_de(r.lista, r.datos, ve) j offset 0) z
      left join lateral (select x, o from unnest(apih_idx.textos(z.j -> 'deps')) with ordinality y(x, o) where x <> v_id) d on true
     where z.j is not null;
    -- la unión con las dependencias repite la cabecera: una sola por lista
    cab := coalesce((select jsonb_agg(e order by o) from (select distinct on (e ->> 'lista') e, o from jsonb_array_elements(cab) with ordinality a(e, o) order by e ->> 'lista', o) q), '[]');
    if cab = '[]'::jsonb then return nada; end if;
    v_inis := array[v_id];
    deps := deps[1:200];
  end if;

  -- las hijas, en el orden de la referencia: por iniciativa, lista e id
  refs := coalesce((
    select jsonb_agg(jsonb_build_array(c.lista, c.reg) order by u.o, c.l, c.n)
      from unnest(v_inis) with ordinality u(ini, o)
     cross join lateral (
       select 'APIH_Hitos' lista, x.id reg, 1 l, row_number() over (order by x.id) n from apih_idx.hitos x where x.ini = u.ini
       union all select 'APIH_Riesgos', x.id, 2, row_number() over (order by x.id) from apih_idx.riesgos x where x.ini = u.ini
       union all select x.origen, x.reg, case x.origen when 'APIH_Decisiones' then 3 when 'APIH_Cambios' then 4 else 5 end, row_number() over (partition by x.origen order by x.reg)
         from apih_idx.tramites x where x.ini = u.ini and x.origen in ('APIH_Decisiones', 'APIH_Cambios', 'APIH_Compromisos')
       union all select 'APIH_Bitacora', x.id, 6, row_number() over (order by x.id) from apih_idx.bitacora x
         where varias and v_desde is not null and x.ini = u.ini and x.ts_f >= v_desde
       union all select 'APIH_Bitacora', q.id, 6, row_number() over (order by q.ts_f desc, q.id desc)
         from (select x.id, x.ts_f from apih_idx.bitacora x   -- ficha: las 25 más recientes entre las visibles
                where not varias and x.ini = u.ini and (todo or (restr and (x.toks && ptoks or not x.con_ficha)) or (not restr and (x.comun or x.toks && p.areas)))
                order by x.ts_f desc, x.id desc limit 25) q
     ) c), '[]');
  -- el contenido por clave primaria; los permisos se evalúan una vez por lista y área, no por fila
  with x as materialized (select r.lista, r.id, r.area, r.datos, coalesce(r.area, E'\x01') k, e.o
                            from jsonb_array_elements(refs) with ordinality e(v, o) join public.registros r on r.lista = e.v ->> 0 and r.id = e.v ->> 1),
  per as materialized (select d.lista, d.k, public.apih_escribe(d.lista, '', d.area) escribe from (select distinct lista, k, area from x) d where public.apih_ve_area(d.area))
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'lista', x.lista, 'registro', z.j, 'puedeEditar', per.escribe) order by x.o), '[]')
    into hijas
    from x join per on per.lista = x.lista and per.k = x.k
   cross join lateral (select apih_idx.registro_de(x.lista, x.datos, ve) j offset 0) z
   where z.j is not null and jsonb_typeof(z.j -> 'ini') = 'string';

  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'lista', r.lista, 'registro', z.j, 'puedeEditar', public.apih_escribe(r.lista, r.id, r.area)) order by l.o, d.o), '[]')
    into dep
    from unnest(array['APIH_Proyectos', 'APIH_Propuestas']) with ordinality l(n, o)
   cross join unnest(deps) with ordinality d(id, o)
    join public.registros r on r.lista = l.n and r.id = d.id and public.apih_ve_area(r.area)
   cross join lateral (select apih_idx.registro_de(r.lista, r.datos, ve) j offset 0) z
   where z.j is not null;
  return jsonb_build_object('filas', cab || hijas || dep, 'cursor', null);
end $$;
revoke all on function public.apih_lista_ficha(jsonb, text, int) from public, anon, authenticated;
