-- Resumen ejecutivo: los 4 focos sin unir por igualdad contra «live». Mismo resultado. Con 10.000 iniciativas y 100.000 hitos (local): 4,7 s -> 0,45 s.
-- Sin revoke: conserva el permiso que da 20261229000100 (create or replace no lo cambia).
create or replace function public.apih_pantalla_resumen(p_filtros jsonb default '{}'::jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  y record; s_area text; s_persona text; suyas text[]; hoy text := public.apih_hoy()::text; dhoy date := public.apih_hoy(); org numeric; propios jsonb; tope text;
  base jsonb; r jsonb; foco jsonb := '[]'; rsk jsonb; n_dec bigint; decs jsonb; q record; j jsonb; why jsonb; umb numeric; dsu int; esp numeric; rc int; hv_n int; d_ini date; d_fin date;
begin
  if public.apih_rol() is null then return '{}'::jsonb; end if;
  y := apih_idx.yo();
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_persona := apih_idx.texto(f, 'persona');
  if s_persona <> '' then suyas := coalesce(apih_idx.inis_de(f), apih_idx.suyas(s_persona)); end if;
  base := public.apih_inicio(f);
  org := public.apih_cfg_num('umbralCritico'); propios := apih_idx.umbrales('umbralCritico');
  select trim_scale(200000 - floor(least(org, coalesce(min((value #>> '{}')::numeric), org))))::text || '}' into tope from jsonb_each(propios);

  with b as materialized (select * from apih_idx.portafolio(s_area, suyas)),
  l as materialized (select * from b where not sb and en and not es_prop),
  cer as (select id, titulo from l where estado = 'Finalizado' and fin_real is not null and dhoy - apih_idx.dia(fin_real) <= 45),
  rec as materialized (
    select h.id, coalesce(h.nombre #>> '{}', '') nombre from apih_idx.hitos h join l on l.id = h.ini join apih_idx.iniciativas i on i.id = h.ini
     where h.completado and h.fecha_real #>> '{}' ~ '^\d{4}-\d{2}-\d{2}' and dhoy - apih_idx.dia(h.fecha_real #>> '{}') <= 30
       and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area))),
  prox as (
    select left(h.fecha_t, 10) fecha, h.id, coalesce(h.nombre #>> '{}', '') nombre, l.titulo from apih_idx.hitos h join l on l.id = h.ini join apih_idx.iniciativas i on i.id = h.ini
     where not h.completado and h.clave >= '0|' || hoy and h.clave < '0|' || (dhoy + 31)::text and h.fecha_t ~ '^\d{4}-\d{2}-\d{2}' and left(h.fecha_t, 10) >= hoy and left(h.fecha_t, 10) <= (dhoy + 30)::text
       and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area))
     order by 1, h.id limit 6)
  select jsonb_build_object(
    'cerrados', jsonb_build_object('n', (select count(*) from cer), 'titulos', (select coalesce(jsonb_agg(titulo order by id collate "C"), '[]') from (select * from cer order by id collate "C" limit 10) z)),
    'hitos', jsonb_build_object('n', (select count(*) from rec), 'nombres', (select coalesce(jsonb_agg(nombre order by id collate "C"), '[]') from (select * from rec order by id collate "C" limit 4) z)),
    'proximos', (select coalesce(jsonb_agg(jsonb_build_object('fecha', fecha, 'nombre', nombre, 'proyecto', titulo) order by fecha, id collate "C"), '[]') from prox))
    into r;

  -- focos: los 4 proyectos activos con más puntaje de atención (el mismo orden que Inicio) y por qué
  for q in
    with live as materialized (select * from apih_idx.portafolio(s_area, suyas) where not sb and en and not es_prop and viva and fase in ('Planificación', 'Ejecución', 'Transición')),
    -- hv y ex van como un mapa de una sola fila: cruzarlas por igualdad con «live» (que el motor estima en 1 fila) repetía la agregación por proyecto
    hv as materialized (select coalesce(jsonb_object_agg(a.ini, a.n), '{}') m from (select h.ini, count(*) n from apih_idx.hitos h join live v on v.id = h.ini join apih_idx.iniciativas i on i.id = h.ini
            where not h.completado and h.fecha_t < hoy and h.fecha_t ~ '^\d{4}-\d{2}-\d{2}' and left(h.fecha_t, 10) < hoy and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area)) group by h.ini) a),
    ex as materialized (select coalesce(jsonb_object_agg(b.ini, b.v), '{}') m from (select ini, sum(v) v from (
      select t.ini, t.v from apih_idx.riesgos_ini t join live v on v.id = t.ini
      union all select h.ini, h.prob * h.imp from apih_idx.riesgos h join live v on v.id = h.ini
       where h.raro and h.estado <> 'Cerrado' and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)) z group by ini) b)
    select v.*, coalesce((hv.m ->> v.id)::bigint, 0) n_hv from live v cross join ex cross join hv
     order by (case v.rag when 'Rojo' then 40 when 'Ámbar' then 20 else 0 end) + least(30, v.desv / 2.0) + coalesce((ex.m ->> v.id)::numeric, 0) / 2.0
              + (case v.prioridad when 'Alta' then 12 when 'Media' then 6 else 0 end) + coalesce((hv.m ->> v.id)::bigint, 0) * 4 desc, v.id collate "C" limit 4
  loop
    select apih_idx.json_de(g.datos) into j from public.registros g where g.lista = q.lista and g.id = q.id;
    umb := coalesce((propios ->> lower(btrim(q.lider)))::numeric, org);
    select count(*) into rc from apih_idx.riesgos h where h.ini = q.id and h.estado <> 'Cerrado' and h.prob * h.imp >= umb
       and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas);
    d_ini := apih_idx.dia(j ->> 'inicioPlan'); d_fin := apih_idx.dia(j ->> 'finPlan');
    esp := case when d_ini is null or d_fin is null then 0 else greatest(0, least(100, (dhoy - d_ini)::numeric / greatest(1, d_fin - d_ini) * 100)) end;
    dsu := case when public.apih_vacio(j, 'actualizada') then 999 else coalesce(dhoy - apih_idx.dia(j ->> 'actualizada'), 0) end;
    why := '[]';
    if q.desv > 30 or q.desv > coalesce((apih_idx.umbrales('tolDesv') ->> lower(btrim(q.lider)))::numeric, public.apih_cfg_num('tolDesv')) then why := why || to_jsonb('desviación de ' || q.desv || ' d'); end if;
    hv_n := q.n_hv;
    if hv_n >= 2 then why := why || to_jsonb(hv_n || ' hitos vencidos'); elsif hv_n = 1 then why := why || to_jsonb('1 hito vencido'::text); end if;
    if rc > 0 then why := why || to_jsonb(rc || ' riesgo(s) crítico(s)'); end if;
    if esp - q.avance_reg::numeric > 25 then why := why || to_jsonb('avance bajo lo esperado'::text); end if;
    if dsu > coalesce((apih_idx.umbrales('diasSinUpdate') ->> lower(btrim(q.lider)))::numeric, public.apih_cfg_num('diasSinUpdate')) * 2 then why := why || to_jsonb('sin actualización'::text); end if;
    foco := foco || jsonb_build_object('titulo', q.titulo, 'rag', q.rag, 'avance', q.avance_reg, 'desv', q.desv, 'why', why);
  end loop;

  -- riesgos críticos (los 4 primeros por código)
  select coalesce(jsonb_agg(jsonb_build_object('desc', z.d_desc, 'proyecto', coalesce(z.titulo, '—'), 'expo', z.expo) order by z.id), '[]') into rsk from (
    select h.id, h.d_desc, i.titulo, h.prob * h.imp expo from apih_idx.riesgos h
      left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     where h.estado <> 'Cerrado' and h.clave < tope and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
       and h.prob * h.imp >= coalesce((propios ->> lower(btrim(i.lider)))::numeric, org)
       and (i.id is null or (coalesce(i.estado, '') <> 'Stand By' and coalesce(i.estado, '') <> all (case when i.es_prop then array['Aprobada', 'Rechazada', 'Retirada'] else array['Finalizado', 'Cancelado'] end)
            and (s_area = '' or s_area = any (i.areas_f)) and (suyas is null or i.id = any (suyas))))
     order by h.id limit 4) z;

  n_dec := (base #>> '{decisiones,pendientes}')::bigint;
  select coalesce(jsonb_agg(jsonb_build_object('tipo', coalesce(z.j ->> 'tipo', ''), 'titulo', coalesce(z.j ->> 'titulo', ''), 'limite', z.j ->> 'limite') order by z.clave), '[]') into decs from (
    select h.clave, apih_idx.json_de(g.datos) j from apih_idx.tramites h
      left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
      join public.registros g on g.lista = h.origen and g.id = h.reg
     where h.clase = 'dec' and h.clave < '1|' and h.abierto and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas) and coalesce(i.estado, '') <> 'Stand By'
     order by h.clave limit 6) z;

  return r || jsonb_build_object(
    'kpis', jsonb_build_object('activos', base #> '{kpis,activos}', 'ontrack', base #> '{kpis,ontrack}', 'atrasados', base #> '{kpis,atrasados}', 'riesgosCrit', base #> '{kpis,riesgosCrit}',
                               'pipe', base #> '{kpis,pipe}', 'propAprob', base #> '{kpis,propAprob}'),
    'montos', jsonb_build_object('pres', base #> '{montos,pres}', 'gas', base #> '{montos,gas}', 'presPipe', base #> '{montos,presPipe}', 'beneficio', base #> '{montos,beneficio}'),
    'foco', foco, 'riesgos', rsk, 'decisiones', jsonb_build_object('n', n_dec, 'primeras', decs));
end $$;
