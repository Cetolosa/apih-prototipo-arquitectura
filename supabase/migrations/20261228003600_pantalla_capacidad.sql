-- =====================================================================================
-- APIH Prototipo · apih_pantalla_capacidad: carga por líder en 12 meses y propuestas candidatas. Sin exponer.
-- Referencia: api/src/commands/capacidad.ts y calculos.ts (capacidad, filaCapacidad, puntaje) del Corporativo.
-- =====================================================================================

-- nombre sin mayúsculas ni tildes, como se cruzan las personas con su capacidad propia
create or replace function apih_idx.norma(t text) returns text language sql immutable as
$$ select translate(lower(btrim(coalesce(t, ''), E' \t\n\r')), 'áàâéèêíìîóòôúùûüñ', 'aaaeeeiiiooouuuun') $$;

create or replace function public.apih_pantalla_capacidad(p_filtros jsonb default '{}'::jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  p public.perfiles; s_area text; s_persona text; abierta text; suyas text[]; hoy text := public.apih_hoy()::text; mes1 date := date_trunc('month', public.apih_hoy())::date;
  capmax int; capp jsonb; ms text[]; me text[]; meses jsonb; gente jsonb; cand jsonb; ve_p boolean; ve_b boolean;
begin
  if public.apih_rol() is null then return '{"meses":[],"gente":[],"candidatas":[]}'::jsonb; end if;
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  ve_p := apih_idx.ve_monto(p, 'presupuesto'); ve_b := apih_idx.ve_monto(p, 'beneficio');
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_persona := apih_idx.texto(f, 'persona'); abierta := apih_idx.texto(f, 'abierta');
  if s_persona <> '' then suyas := coalesce(apih_idx.inis_de(f), apih_idx.suyas(s_persona)); end if;
  capmax := greatest(1, floor(public.apih_cfg_num('capacidadMax') + 0.5))::int;
  capp := public.apih_cfg() -> 'capPers'; if jsonb_typeof(capp) is distinct from 'object' then capp := '{}'; end if;
  select array_agg((mes1 + make_interval(months => k))::date::text order by k), array_agg(((mes1 + make_interval(months => k + 1))::date - 1)::text order by k),
         jsonb_agg(jsonb_build_object('s', (mes1 + make_interval(months => k))::date::text, 'e', ((mes1 + make_interval(months => k + 1))::date - 1)::text) order by k)
    into ms, me, meses from generate_series(0, 11) k;

  with b as materialized (select * from apih_idx.portafolio(s_area, suyas)),
  pr as materialized (
    select b.id, b.lider, coalesce(b.cap_ini, hoy) s, greatest(b.fin_plan collate "C", b.fc collate "C") e, b.en
      from b join apih_idx.iniciativas i on i.id = b.id
     where b.lista = 'APIH_Proyectos' and not b.es_prop and b.lider <> '' and i.estado not in ('Finalizado', 'Cancelado', 'Stand By')),
  lid as (select lider, count(*) np from pr where s_persona = '' or lider = s_persona group by lider having bool_or(en)),
  carga as (
    select l.lider, l.np, array_agg(c.n order by c.k) ns from lid l cross join lateral (
      select k, count(pr.id)::int n from generate_series(1, 12) k
        left join pr on pr.lider = l.lider and pr.s collate "C" <= me[k] and (pr.e is null or pr.e collate "C" >= ms[k]) group by k) c group by l.lider, l.np),
  fila as (
    select c.*, coalesce((select case when x.num <> 0 then floor(x.num + 0.5)::int end from (
             select case when jsonb_typeof(z.value) = 'number' or btrim(z.value #>> '{}') ~ '^-?(\d{1,6}(\.\d{0,9})?|\.\d{1,9})$' then (z.value #>> '{}')::numeric end num
               from jsonb_each(capp) z where apih_idx.norma(z.key) = apih_idx.norma(c.lider) limit 1) x), capmax) cap
      from carga c)
  select coalesce(jsonb_agg(jsonb_build_object('n', q.lider, 'cap', q.cap, 'ns', to_jsonb(q.ns),
           'cls', (select jsonb_agg(case when x = 0 then 'n' when x > q.cap then 'r' when x >= q.cap * 0.8 then 'y' else 'g' end order by k) from unnest(q.ns) with ordinality u(x, k)),
           'prom3', (q.ns[1] + q.ns[2] + q.ns[3])::float8 / 3,
           'hold', greatest(0::float8, q.cap - (q.ns[1] + q.ns[2] + q.ns[3])::float8 / 3),
           'over', jsonb_build_object('3', q.cap < any (q.ns[1:3]), '6', q.cap < any (q.ns[1:6]), '12', q.cap < any (q.ns)),
           'np', q.np,
           'ps', case when q.lider <> abierta then '[]'::jsonb else (
                   select coalesce(jsonb_agg(jsonb_build_object('id', z.id, 's', z.s, 'e', z.e, 'titulo', coalesce(i.titulo, ''), 'fase', coalesce(b.fase, ''), 'rag', coalesce(b.rag, ''))
                                             order by z.id collate "C"), '[]')
                     from (select * from pr where pr.lider = q.lider order by id collate "C" limit 200) z join b on b.id = z.id join apih_idx.iniciativas i on i.id = z.id) end)
         order by q.lider collate "C"), '[]') into gente
    from fila q;

  -- propuestas listas para decidir: en Aprobación, o en Evaluación con 70 puntos o más
  with b as materialized (select * from apih_idx.portafolio(s_area, suyas)),
  cargas as (select b.lider, count(*) n from b join apih_idx.iniciativas i on i.id = b.id
              where not b.es_prop and b.lider <> '' and i.estado not in ('Finalizado', 'Cancelado', 'Stand By') group by b.lider),
  pu as (
    select b.id, b.titulo, b.fase, b.lider, case when not r.con_score or r.pun_f is null then 0 else apih_idx.redondear((r.pun_f[1] * 30 + r.pun_f[2] * 25
             + (case when ve_p and r.presupuesto > 0 then greatest(0, least(1, ((case when ve_b then r.beneficio else 0 end - r.presupuesto) / r.presupuesto) * 100 / 200)) * 5 else 0 end) * 15
             + (6 - r.pun_f[3]) * 15 + (case when b.lider = '' then 0 else greatest(0, least(1, 1 - coalesce(c.n, 0)::float8 / capmax)) * 5 end) * 10 + (6 - r.pun_f[4]) * 5) / 5) end puntaje
      from b join apih_idx.resumen r on r.id = b.id left join cargas c on c.lider = b.lider
     where b.es_prop and b.viva and b.en and b.estado = 'Vigente' and b.fase in ('Aprobación', 'Evaluación'))
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'titulo', coalesce(titulo, ''), 'fase', fase, 'lider', coalesce(lider, ''), 'puntaje', puntaje) order by puntaje desc, id collate "C"), '[]') into cand
    from (select * from pu where fase = 'Aprobación' or puntaje >= 70 order by puntaje desc, id collate "C" limit 4) z;

  return jsonb_build_object('meses', meses, 'gente', gente, 'candidatas', cand);
end $$;
revoke all on function public.apih_pantalla_capacidad(jsonb) from public, anon, authenticated;
