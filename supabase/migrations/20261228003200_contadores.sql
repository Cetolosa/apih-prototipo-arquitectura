-- =====================================================================================
-- APIH Prototipo · apih_contadores (contadores del menú) y lo común a las pantallas. Sin exponer.
-- Referencia: api/src/commands/contadores.ts del Corporativo (filtroGlobal y contadores).
-- =====================================================================================

-- quien llama y su alcance (la misma regla que las lecturas por lista)
create or replace function apih_idx.yo(out existe boolean, out todo boolean, out restr boolean, out ptoks text[], out areas text[], out nombre text, out admin boolean)
language plpgsql stable security definer set search_path = public as
$$ declare p public.perfiles;
begin
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  existe := p.email is not null;
  restr := coalesce(public.apih_restringido(p), false);
  admin := coalesce(p.rol = 'admin', false);
  todo := coalesce(p.rol = 'admin' or (not restr and (p.app_rol = 'Responsable' or p.ve_todo)), false);
  ptoks := case when existe then public.apih_tok(p.proyectos) else '{}'::text[] end;
  areas := coalesce(p.areas, '{}');
  nombre := coalesce(p.nombre, '');
end $$;

create or replace function apih_idx.ve(toks text[], comun boolean, con_ficha boolean, todo boolean, restr boolean, ptoks text[], areas text[]) returns boolean language sql immutable as
$$ select todo or case when restr then toks && ptoks or not con_ficha else comun or toks && areas end $$;

-- p_filtros.inis: las iniciativas de la persona que envía la pantalla (null si no vienen)
create or replace function apih_idx.inis_de(f jsonb) returns text[] language plpgsql immutable as
$$ declare v jsonb := f -> 'inis';
begin
  if v is null or jsonb_typeof(v) <> 'array' then return null; end if;
  if jsonb_array_length(v) > 5000 or exists (select 1 from jsonb_array_elements(v) e where jsonb_typeof(e) <> 'string' or length(e #>> '{}') > 100) then
    raise exception 'filtro de iniciativas no válido' using errcode = '22023';
  end if;
  return array(select jsonb_array_elements_text(v));
end $$;

-- iniciativas en que participa la persona, sobre lo que ve quien llama (cuando la pantalla no las envía)
create or replace function apih_idx.suyas(p_persona text) returns text[] language plpgsql stable security definer set search_path = public as
$$ declare y record;
begin
  y := apih_idx.yo();
  return (
    with vis as not materialized (select i.id, i.estado from apih_idx.iniciativas i where apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)),
    q as (
      select v.id from vis v join public.registros r on r.lista in ('APIH_Proyectos', 'APIH_Propuestas') and r.id = v.id
        cross join lateral (select apih_idx.json_de(r.datos) j offset 0) d
        cross join unnest(array['lider', 'sponsor', 'negocio', 'propuestoPor', 'solicita']) k
        cross join lateral regexp_split_to_table(coalesce(d.j ->> k, ''), '\s+-\s+|,') x
       where btrim(x, E' \t\n\r\u00a0') = p_persona
      union all
      select h.ini from apih_idx.hitos h left join apih_idx.iniciativas i on i.id = h.ini
       where h.resp_k = left(p_persona, 300) and h.resp_t = p_persona
         and (y.admin or case when i.id is not null and h.area is not distinct from i.area then apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas) else public.apih_ve_area(h.area) end)
      union all
      select h.ini from apih_idx.riesgos h where h.dueno = p_persona and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
      union all
      select h.ini from apih_idx.tramites h left join vis i on i.id = h.ini
       where h.clase in ('dec', 'acu') and left(h.persona, 300) = left(p_persona, 300) and h.persona = p_persona
         and (h.origen = 'APIH_Comites' or (h.origen = 'APIH_Decisiones' and i.estado is distinct from 'Stand By'))
         and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas))
    select coalesce(array_agg(distinct id), '{}') from q where id <> '');
end $$;

-- umbral crítico propio por líder (nombre en minúsculas), como en apih_lista_riesgos
create or replace function apih_idx.umbrales_propios() returns jsonb language plpgsql stable security definer set search_path = public as
$$ declare cfg jsonb := public.apih_cfg(); org numeric := public.apih_cfg_num('umbralCritico'); r jsonb;
begin
  if coalesce(cfg #>> '{fijos,umbralCritico}', '') not in ('', '0', 'false') then return '{}'; end if;
  select coalesce(jsonb_object_agg(z.lider, z.v), '{}') into r from (
    select distinct on (lower(btrim(pe.nombre))) lower(btrim(pe.nombre)) lider, apih_idx.json_de(g.datos) #> '{v,cfg,umbralCritico}' v
      from public.perfiles pe left join public.registros g on g.lista = 'APIH_Config' and g.id = 'cfgU:' || pe.email
     where btrim(coalesce(pe.nombre, '')) <> '' order by lower(btrim(pe.nombre)), pe.email) z
   where jsonb_typeof(z.v) = 'number' and (z.v #>> '{}')::numeric <> org;
  return r;
end $$;

create or replace function public.apih_contadores(p_filtros jsonb default '{}'::jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  y record; s_area text; s_persona text; suyas text[]; hoy text := public.apih_hoy()::text; org numeric; propios jsonb; tope text;
  n_prop bigint; n_rsk bigint; n_hit bigint; n_cmp bigint; n_cam bigint; n_dec bigint;
begin
  if public.apih_rol() is null then return '{"propuestas":0,"riesgos":0,"hitos":0,"compromisos":0,"cambios":0,"decisiones":0}'::jsonb; end if;
  y := apih_idx.yo();
  s_area := case when jsonb_typeof(f -> 'area') = 'string' and f ->> 'area' <> 'Todas' then f ->> 'area' else '' end;
  s_persona := case when jsonb_typeof(f -> 'persona') = 'string' then f ->> 'persona' else '' end;
  if s_persona <> '' then suyas := coalesce(apih_idx.inis_de(f), apih_idx.suyas(s_persona)); end if;
  org := public.apih_cfg_num('umbralCritico'); propios := apih_idx.umbrales_propios();
  -- la clave de los riesgos empieza por 200000 − exposición: los críticos son un tramo del índice
  select trim_scale(200000 - floor(least(org, coalesce(min((value #>> '{}')::numeric), org))))::text || '}' into tope from jsonb_each(propios);

  select count(*) into n_prop from apih_idx.iniciativas i
   where i.es_prop and coalesce(i.estado, '') not in ('Stand By', 'Aprobada', 'Rechazada', 'Retirada')
     and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas) and (s_area = '' or s_area = any (i.areas_f)) and (suyas is null or i.id = any (suyas));

  select count(*) into n_rsk from apih_idx.riesgos h
    left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
   where h.estado <> 'Cerrado' and h.clave < tope and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     and h.prob * h.imp >= coalesce((propios ->> lower(btrim(i.lider)))::numeric, org)
     and (i.id is null or (coalesce(i.estado, '') <> 'Stand By'
          and coalesce(i.estado, '') <> all (case when i.es_prop then array['Aprobada', 'Rechazada', 'Retirada'] else array['Finalizado', 'Cancelado'] end)
          and (s_area = '' or s_area = any (i.areas_f)) and (suyas is null or i.id = any (suyas))));

  if suyas is null and not y.restr then   -- desde los conteos mantenidos, que no traen las canceladas
    select coalesce(sum(h.n), 0) into n_hit from apih_idx.hitos_resumen h
     where not h.es_prop and not h.completado and h.fecha_t < hoy and (y.todo or h.comun or h.toks && y.areas)
       and (y.admin or h.dif = '' or public.apih_ve_area(nullif(h.dif, '-'))) and (s_area = '' or s_area = any (h.areas_f));
  else n_hit := 0; end if;
  select n_hit + count(*) into n_hit from apih_idx.iniciativas i join apih_idx.hitos h on h.ini = i.id
   where not i.es_prop and coalesce(i.estado, '') <> 'Stand By' and (suyas is not null or y.restr or i.estado = 'Cancelado')
     and (suyas is null or i.id = any (suyas)) and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     and not h.completado and h.fecha_t < hoy and (y.admin or h.area is not distinct from i.area or public.apih_ve_area(h.area))
     and (s_area = '' or s_area = any (i.areas_f));

  select count(*) into n_cmp from apih_idx.tramites h
    left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
   where h.clase = 'acu' and left(h.persona, 300) = left(y.nombre, 300) and h.persona = y.nombre and y.nombre <> '' and h.abierto and h.fecha <> '' and h.fecha < hoy
     and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     and (i.id is null or (coalesce(i.estado, '') <> 'Stand By' and (s_area = '' or s_area = any (i.areas_f)) and (suyas is null or i.id = any (suyas))));

  -- cambios solicitados y decisiones pendientes: sin filtros de pantalla, fuera lo de iniciativas en Stand By que la persona ve
  if y.restr then
    select count(*) filter (where h.clase = 'cam'), count(*) filter (where h.clase = 'dec') into n_cam, n_dec from apih_idx.tramites h
      left join apih_idx.iniciativas i on i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
     where h.clase in ('cam', 'dec') and h.clave < '1|' and h.abierto and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas) and coalesce(i.estado, '') <> 'Stand By';
  else
    select coalesce(sum(n) filter (where clase = 'cam'), 0), coalesce(sum(n) filter (where clase = 'dec'), 0) into n_cam, n_dec from (
      select t.clase, t.n from apih_idx.tramites_n t where t.clase in ('cam', 'dec') and t.abierto and (y.todo or t.comun or t.vis && y.areas)
      union all   -- en Stand By, pero la persona no ve esa iniciativa
      select h.clase, 1 from apih_idx.tramites h
       where h.raro and h.clase in ('cam', 'dec') and h.sb and h.abierto and apih_idx.ve(h.toks, h.comun, h.con_ficha, y.todo, y.restr, y.ptoks, y.areas)
         and not exists (select 1 from apih_idx.iniciativas i where i.id = h.ini and apih_idx.ve(i.toks, i.comun, i.con_ficha, y.todo, y.restr, y.ptoks, y.areas))) q;
  end if;
  return jsonb_build_object('propuestas', n_prop, 'riesgos', n_rsk, 'hitos', n_hit, 'compromisos', n_cmp, 'cambios', n_cam, 'decisiones', n_dec);
end $$;

revoke all on all functions in schema apih_idx from public, anon, authenticated;
revoke all on function public.apih_contadores(jsonb) from public, anon, authenticated;
