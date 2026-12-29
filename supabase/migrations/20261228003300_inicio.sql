-- =====================================================================================
-- APIH Prototipo · apih_inicio (pantalla Inicio) y la base común de las pantallas. Sin exponer.
-- Referencia: api/src/commands/inicio.ts y contadores.ts (filtroGlobal) del Corporativo. Se lee del resumen por iniciativa.
-- =====================================================================================

-- Todas las iniciativas que ve quien llama, con su resumen puesto al día de hoy. `en`: pasa los filtros de área y persona.
create or replace function apih_idx.portafolio(p_area text, p_suyas text[])
returns table (id text, es_prop boolean, estado text, fase text, rag text, prioridad text, lider text, titulo text, moneda text, presupuesto float8, gastado float8, beneficio float8,
               avance_reg float8, desv int, fc text, atrasado boolean, viva boolean, sb boolean, en boolean, fin_plan text, fin_real text, cap_ini text, prioritaria boolean, atencion text, lista text)
language plpgsql stable security definer set search_path = public as
$$
#variable_conflict use_column
declare y record; hoy text := public.apih_hoy()::text; tol jsonb := apih_idx.umbrales('tolDesv'); org numeric := public.apih_cfg_num('tolDesv');
begin
  y := apih_idx.yo();
  return query execute 'select q.id, q.es_prop, q.estado, q.fase, q.rag, q.prioridad, q.lider, q.titulo, q.moneda, q.presupuesto, q.gastado, q.beneficio, q.avance_reg, q.desv,
      apih_idx.fin_hoy(q.fc, q.sube, $1), q.cuenta_atraso and q.desv > coalesce(($2 ->> lower(btrim(q.lider)))::numeric, $3), not q.sb and not q.hecho, q.sb,
      ($4 = '''' or $4 = any(q.areas_f)) and ($5 is null or q.id = any($5)), q.fin_plan::text, q.fin_real::text, q.cap_ini::text, q.prioritaria, q.atencion, q.lista
    from (select r.id::text, r.es_prop, r.estado::text, r.fase::text, r.rag::text, r.prioridad::text, r.lider::text, coalesce(i.titulo, '''') titulo, r.moneda, r.presupuesto, r.gastado, r.beneficio,
            r.avance_reg, apih_idx.desv(r.fc, r.sube, r.fin_plan, $1) desv, r.fc, r.sube, r.cuenta_atraso, r.estado = ''Stand By'' sb, r.hecho, i.areas_f, r.fin_plan, r.fin_real, r.cap_ini,
            r.prioritaria, r.atencion, r.lista
          from ' || apih_idx.resumen_desde(y.admin) || ' r join apih_idx.iniciativas i on i.id = r.id
         where apih_idx.ve(i.toks, i.comun, i.con_ficha, $6, $7, $8, $9)) q'
    using hoy, tol, org, p_area, p_suyas, y.todo, y.restr, y.ptoks, y.areas;
end $$;

-- las cifras comunes de Inicio y del resumen ejecutivo sobre la cartera ya filtrada
create or replace function public.apih_inicio(p_filtros jsonb default '{}'::jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  y record; p public.perfiles; s_area text; s_persona text; suyas text[]; hoy text := public.apih_hoy()::text; org numeric; propios jsonb; tope text;
  ve_p boolean; ve_g boolean; ve_b boolean; r jsonb; n_abiertos bigint; n_crit bigint; top jsonb; n_dec bigint; decs jsonb;
begin
  if public.apih_rol() is null then return '{}'::jsonb; end if;
  y := apih_idx.yo();
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_persona := apih_idx.texto(f, 'persona');
  if s_persona <> '' then suyas := coalesce(apih_idx.inis_de(f), apih_idx.suyas(s_persona)); end if;
  ve_p := apih_idx.ve_monto(p, 'presupuesto'); ve_g := apih_idx.ve_monto(p, 'gastado'); ve_b := apih_idx.ve_monto(p, 'beneficio');
  org := public.apih_cfg_num('umbralCritico'); propios := apih_idx.umbrales('umbralCritico');
  select trim_scale(200000 - floor(least(org, coalesce(min((value #>> '{}')::numeric), org))))::text || '}' into tope from jsonb_each(propios);

  with b as materialized (select * from apih_idx.portafolio(s_area, suyas)),
  l as materialized (select * from b where not sb and en and not es_prop),
  pr as materialized (select * from b where not sb and en and es_prop),
  live as materialized (select * from l where viva),
  pl as materialized (select * from pr where viva),
  act as materialized (select * from l where fase in ('Planificación', 'Ejecución', 'Transición') and estado = 'En curso'),
  -- hitos pendientes con fecha anterior a hoy (o sin fecha) de los proyectos vivos
  hv as materialized (
    select h.ini, count(*) venc, count(*) filter (where h.fecha_t ~ '^\d{4}-\d{2}-\d{2}' and left(h.fecha_t, 10) < hoy) validos
      from apih_idx.hitos h join live v on v.id = h.ini join apih_idx.iniciativas i on i.id = h.ini
     where not h.completado and h.fecha_t < hoy and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area)) group by h.ini),
  -- exposición abierta por proyecto
  ex as materialized (
    select ini, sum(v) v from (
      select t.ini, t.v from apih_idx.riesgos_ini t join live v on v.id = t.ini
      union all
      select h.ini, h.prob * h.imp from apih_idx.riesgos h join live v on v.id = h.ini
       where h.raro and h.estado <> 'Cerrado' and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)) q group by ini),
  crit as materialized (
    select v.*, (case v.rag when 'Rojo' then 40 when 'Ámbar' then 20 else 0 end) + least(30, v.desv / 2.0) + coalesce(ex.v, 0) / 2.0
                + (case v.prioridad when 'Alta' then 12 when 'Media' then 6 else 0 end) + coalesce(hv.validos, 0) * 4 c
      from live v left join ex on ex.ini = v.id left join hv on hv.ini = v.id),
  tri as (select substr(fc, 6, 2) m, id, c from crit where left(fc, 4) = left(hoy, 4) and substr(fc, 6, 2) ~ '^\d\d$')
  select jsonb_build_object(
    'kpis', jsonb_build_object('total', (select count(*) from l), 'activos', (select count(*) from act), 'atrasados', (select count(*) from live where atrasado),
      'ontrack', (select count(*) from act where rag = 'Verde' and not atrasado), 'live', (select count(*) from live), 'pipe', (select count(*) from pl),
      'propAprob', (select count(*) from pl where fase = 'Aprobación' and estado = 'Vigente'), 'cerradas', (select count(*) from l where estado = 'Finalizado')),
    'montos', jsonb_build_object(
      'pres', (select coalesce(jsonb_object_agg(moneda, s), '{}') from (select moneda, sum(presupuesto order by id) s from l where ve_p and estado <> 'Cancelado' and presupuesto <> 0 group by moneda) q),
      'gas', (select coalesce(jsonb_object_agg(moneda, s), '{}') from (select moneda, sum(gastado order by id) s from l where ve_g and estado <> 'Cancelado' and gastado <> 0 group by moneda) q),
      'presPipe', (select coalesce(jsonb_object_agg(moneda, s), '{}') from (select moneda, sum(presupuesto order by id) s from pl where ve_p and presupuesto <> 0 group by moneda) q),
      'valorPipe', (select coalesce(jsonb_object_agg(moneda, s), '{}') from (select moneda, sum(beneficio order by id) s from pl where ve_b and beneficio <> 0 group by moneda) q),
      'beneficio', (select coalesce(jsonb_object_agg(moneda, s), '{}') from (select moneda, sum(beneficio order by id) s from live where ve_b and beneficio <> 0 group by moneda) q)),
    'fases', jsonb_build_object('proyectos', (select coalesce(jsonb_object_agg(fase, n), '{}') from (select fase, count(*) n from live group by fase) q),
      'propuestas', (select coalesce(jsonb_object_agg(fase, n), '{}') from (select fase, count(*) n from pl group by fase) q),
      'activos', (select coalesce(jsonb_object_agg(fase, n), '{}') from (select fase, count(*) n from act group by fase) q)),
    'estados', jsonb_build_object('proyectos', (select coalesce(jsonb_object_agg(estado, n), '{}') from (select estado, count(*) n from l group by estado) q),
      'propuestas', (select coalesce(jsonb_object_agg(estado, n), '{}') from (select estado, count(*) n from pr group by estado) q)),
    'rag', (select jsonb_build_object('Verde', count(*) filter (where rag = 'Verde'), 'Ámbar', count(*) filter (where rag = 'Ámbar'), 'Rojo', count(*) filter (where rag = 'Rojo')) from live),
    'criticos', (select coalesce(jsonb_agg(id order by c desc, id collate "C"), '[]') from (select id, c from crit where fase in ('Planificación', 'Ejecución', 'Transición', 'Cierre') order by c desc, id collate "C" limit 6) q),
    'hitos', jsonb_build_object('vencidos', (select coalesce(sum(venc), 0) from hv),
      'proximos', (select coalesce(jsonb_agg(id order by clave), '[]') from (select h.id, h.clave from apih_idx.hitos h join live v on v.id = h.ini join apih_idx.iniciativas i on i.id = h.ini
                    where not h.completado and h.clave >= '0|' || hoy and h.clave < '9|' and h.fecha_t >= hoy and h.fecha is not null
                      and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area)) order by h.clave limit 6) q)),
    'trimestres', (select jsonb_agg(jsonb_build_object('q', g, 'n', (select count(*) from tri where ceil(m::int / 3.0) = g),
                     'primeros', (select coalesce(jsonb_agg(id order by c desc, id collate "C"), '[]') from (select id, c from tri where ceil(m::int / 3.0) = g order by c desc, id collate "C" limit 2) z)) order by g)
                     from generate_series(1, 4) g),
    'salud', jsonb_build_object('total', (select count(*) from live),
      'ids', (select coalesce(jsonb_agg(id order by o, desv desc, id collate "C"), '[]') from (
                select id, desv, case rag when 'Rojo' then 0 when 'Ámbar' then 1 when 'Verde' then 2 else 3 end o from live order by 3, 2 desc, id collate "C" limit 200) q)))
    into r;

  -- riesgos: abiertos (sin los de iniciativas en Stand By que la persona ve), críticos y los 6 de mayor exposición
  if y.restr then
    select count(*) into n_abiertos from apih_idx.riesgos h
      left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     where h.estado <> 'Cerrado' and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas) and coalesce(i.estado, '') <> 'Stand By';
  else
    select coalesce(sum(n), 0) into n_abiertos from (
      select t.n from apih_idx.riesgos_n t where t.estado <> 'Cerrado' and (y.todo or t.comun or t.vis && y.areas)
      union all   -- los de alcance propio y los de una iniciativa en Stand By que la persona no ve
      select 1 from apih_idx.riesgos h
        left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
       where (h.raro or h.sb) and h.estado <> 'Cerrado' and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
         and coalesce(i.estado, '') <> 'Stand By' and (h.raro or i.id is null)) q;
  end if;
  with b as not materialized (select id, areas_f, estado, es_prop, lider from apih_idx.iniciativas i where apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas))
  select count(*) into n_crit from apih_idx.riesgos h left join b i on i.id = h.ini
   where h.estado <> 'Cerrado' and h.clave < tope and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     and h.prob * h.imp >= coalesce((propios ->> lower(btrim(i.lider)))::numeric, org)
     and (i.id is null or (coalesce(i.estado, '') <> 'Stand By' and coalesce(i.estado, '') <> all (case when i.es_prop then array['Aprobada', 'Rechazada', 'Retirada'] else array['Finalizado', 'Cancelado'] end)
          and (s_area = '' or s_area = any (i.areas_f)) and (suyas is null or i.id = any (suyas))));
  select coalesce(jsonb_agg(q.id order by q.clave), '[]') into top from (
    select h.id, h.clave from apih_idx.riesgos h
      left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     where h.estado <> 'Cerrado' and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas) and coalesce(i.estado, '') <> 'Stand By'
       and (n_crit = 0 or i.id is null or ((s_area = '' or s_area = any (i.areas_f)) and (suyas is null or i.id = any (suyas))))
     order by h.clave limit 6) q;

  select count(*) into n_dec from apih_idx.tramites h
    left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
   where h.clase = 'dec' and h.clave < '1|' and h.abierto and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas) and coalesce(i.estado, '') <> 'Stand By';
  select coalesce(jsonb_agg(q.reg order by q.clave), '[]') into decs from (
    select h.reg, h.clave from apih_idx.tramites h
      left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     where h.clase = 'dec' and h.clave < '1|' and h.abierto and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas) and coalesce(i.estado, '') <> 'Stand By'
     order by h.clave limit 5) q;

  return jsonb_set(r, '{kpis,riesgosCrit}', to_jsonb(n_crit))
    || jsonb_build_object('riesgos', jsonb_build_object('abiertos', n_abiertos, 'top', top), 'decisiones', jsonb_build_object('pendientes', n_dec, 'primeras', decs));
end $$;

revoke all on all functions in schema apih_idx from public, anon, authenticated;
revoke all on function public.apih_inicio(jsonb) from public, anon, authenticated;
