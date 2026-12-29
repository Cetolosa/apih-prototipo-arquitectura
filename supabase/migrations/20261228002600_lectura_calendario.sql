-- =====================================================================================
-- APIH Prototipo · Lectura para un millón (B6): apih_lista_calendario (hitos, entregas y vencimientos entre dos fechas). Sin exponer.
-- Referencia: api/src/commands/listaCalendario.ts del Corporativo. El cursor se compara por (fecha, origen, código, comité).
-- =====================================================================================
-- fecha de revisión de los riesgos (tabla propia, mantenida por su disparador) e índice de hitos por fecha
drop table if exists apih_idx.riesgo_rev;
create table apih_idx.riesgo_rev (id text collate "C" primary key, fecha text collate "C" not null);
create index riesgo_rev_fecha_idx on apih_idx.riesgo_rev (fecha, id);
alter table apih_idx.riesgo_rev enable row level security;
create index if not exists hitos_fecha_idx on apih_idx.hitos (fecha_t);

create or replace function apih_idx.fecha_valida(t text) returns boolean language sql immutable as
$$ select coalesce(t ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' and apih_idx.dia(t)::text = t, false) $$;

create or replace function apih_idx.al_escribir_revision() returns trigger language plpgsql security definer set search_path = public as
$$ begin
  if tg_op <> 'INSERT' and old.lista = 'APIH_Riesgos' then delete from apih_idx.riesgo_rev where id = old.id; end if;
  if tg_op <> 'DELETE' and new.lista = 'APIH_Riesgos' then
    insert into apih_idx.riesgo_rev select new.id, f from (select left(apih_idx.json_de(new.datos) ->> 'fRev', 10) f) x where apih_idx.fecha_valida(f)
    on conflict (id) do update set fecha = excluded.fecha;
  end if;
  return null;
end $$;
create or replace function apih_idx.vaciar_revision() returns trigger language plpgsql security definer set search_path = public as
$$ begin truncate apih_idx.riesgo_rev; return null; end $$;
create or replace function apih_idx.reconstruir_revision() returns void language plpgsql security definer set search_path = public as
$$ begin
  lock table public.registros in share row exclusive mode;
  truncate apih_idx.riesgo_rev;
  insert into apih_idx.riesgo_rev select id, f from (select id, left(apih_idx.json_de(datos) ->> 'fRev', 10) f from public.registros where lista = 'APIH_Riesgos' offset 0) x where apih_idx.fecha_valida(f);
  analyze apih_idx.riesgo_rev;
end $$;
drop trigger if exists apih_idx_revision on public.registros;
create trigger apih_idx_revision after insert or update or delete on public.registros for each row execute function apih_idx.al_escribir_revision();
drop trigger if exists apih_idx_revision_vaciar on public.registros;
create trigger apih_idx_revision_vaciar after truncate on public.registros for each statement execute function apih_idx.vaciar_revision();

-- el evento como lo dibuja la pantalla, armado con su registro
create or replace function apih_idx.evento(e jsonb, j jsonb) returns jsonb language sql immutable as
$$ select jsonb_build_object('f', e -> 'f', 'id', e -> 'id', 'ini', e -> 'ini') || case (e ->> 'o')::int
     when 0 then jsonb_build_object('k', 'hito', 'l', coalesce(j ->> 'nombre', ''), 's', coalesce(e ->> 'titulo', ''), 'resp', coalesce(j ->> 'resp', ''), 'done', coalesce(j ->> 'completado' = 'true', false))
     when 1 then jsonb_build_object('k', 'ent', 'l', coalesce(j ->> 'titulo', ''), 's', coalesce(j ->> 'fase', ''), 'resp', coalesce(j ->> 'lider', ''), 'rag', coalesce(j ->> 'rag', ''))
     when 2 then jsonb_build_object('k', 'dec', 'l', coalesce(j ->> 'titulo', ''), 's', coalesce(j ->> 'tipo', ''), 'resp', coalesce(j ->> 'solicita', ''))
     when 3 then jsonb_build_object('k', 'rsk', 'l', coalesce(j ->> 'desc', ''), 's', coalesce(e ->> 'titulo', ''), 'resp', coalesce(j ->> 'dueno', ''))
     else (select jsonb_build_object('k', 'acu', 'l', coalesce(a ->> 'texto', ''), 's', coalesce(a ->> 'resp', ''), 'resp', '', 'comp', e ->> 'col' = 'compromisos', 'comite', e -> 'reg')
             from (select j -> (e ->> 'col') -> (e ->> 'pos')::int a) x) end $$;
revoke all on all tables in schema apih_idx from public, anon, authenticated;
revoke all on all functions in schema apih_idx from public, anon, authenticated;
select apih_idx.reconstruir_revision();

create or replace function public.apih_lista_calendario(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  lim int := least(500, greatest(1, coalesce(nullif(p_limite, 0), 100)));
  p public.perfiles; hoy text; s_desde text; s_hasta text; ld text; lh text; tipos text[]; s_area text; s_ini text; s_persona text; inis text[];
  perm_i text; perm_h text; perm_t text; ver_h text; c text[]; nc int; filtro text; partes text[]; rango boolean; fuentes text[] := '{}';
  por_resumen boolean; todo boolean; sin_hitos text; h_uni bigint := 0; h_fil bigint := 0; c_uni bigint; dias jsonb; top jsonb; pag jsonb; total bigint; universo bigint; filtrados bigint; n int; ultima text; filas jsonb; u jsonb;
begin
  select * into p from public.perfiles z where z.email = public.apih_email() and z.activo;
  s_desde := apih_idx.texto(f, 'desde'); s_hasta := apih_idx.texto(f, 'hasta');
  if p.email is null or not apih_idx.fecha_valida(s_desde) or not apih_idx.fecha_valida(s_hasta) then
    return '{"dias":{},"filas":[],"cursor":null,"total":0,"universo":0,"filtrados":0}'::jsonb;
  end if;
  if s_hasta collate "C" < s_desde or s_hasta::date - s_desde::date >= 62 then return '{"dias":{},"filas":[],"cursor":null,"total":0,"universo":0,"filtrados":0}'::jsonb; end if;
  hoy := public.apih_hoy()::text;
  ld := greatest((case when apih_idx.fecha_valida(f ->> 'listaDesde') then f ->> 'listaDesde' else s_desde end) collate "C", s_desde collate "C");
  lh := least((case when apih_idx.fecha_valida(f ->> 'listaHasta') then f ->> 'listaHasta' else s_hasta end) collate "C", s_hasta collate "C");
  tipos := case when jsonb_typeof(f -> 'tipos') = 'array' then array(select jsonb_array_elements_text(f -> 'tipos')) else array['Hito', 'Entrega', 'Vencimiento'] end;
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_ini := apih_idx.texto(f, 'ini'); s_persona := apih_idx.texto(f, 'persona');
  if s_persona <> '' then inis := coalesce(apih_idx.inis_de(f), '{}'); end if;

  perm_i := apih_idx.alcance_ini(p);
  -- un hito con alcance propio distinto del de su iniciativa debe pasar los dos
  ver_h := case when p.rol = 'admin' then 'true' else '(h.area is not distinct from i.area or public.apih_ve_area(h.area))' end;
  perm_t := case when p.rol = 'admin' then 'true' when public.apih_restringido(p) then '(h.toks && $1 or not h.con_ficha)'
                 when p.app_rol = 'Responsable' or p.ve_todo then 'true' else '(h.comun or h.toks && $2)' end;

  todo := p.rol = 'admin' or (not public.apih_restringido(p) and (p.app_rol = 'Responsable' or p.ve_todo));
  -- el universo de hitos sale de los conteos mantenidos cuando el filtro lo permite (un millón de hitos no se recorre)
  por_resumen := 'Hito' = any(tipos) and s_persona = '' and not public.apih_restringido(p);

  -- cada origen: (f, o, id, reg, ini, col, pos, lista, propio, suyo, titulo, areas). $5 hoy, $6 desde, $7 hasta, $8 persona
  foreach rango in array array[true, false] loop
    partes := '{}';
    if 'Hito' = any(tipos) then
      partes := partes || format($q$select (left(h.fecha_t, 10)) collate "C" f, 0 o, h.id, ''::text collate "C" reg, h.ini, ''::text col, 0 pos, 'APIH_Hitos' lista,
          %s propio, true suyo, i.titulo, i.areas_f from apih_idx.hitos h join apih_idx.iniciativas i on i.id = h.ini and %s
          where i.estado is distinct from 'Stand By' and %s and apih_idx.fecha_valida(left(h.fecha_t, 10)) %s$q$,
        case when s_persona = '' then 'true' else 'coalesce(nullif(h.resp_t, ''''), i.lider, '''') = $8' end, perm_i, ver_h,
        case when rango then 'and h.fecha_t >= $6 and h.fecha_t < $7 || ''~''' else '' end);
    end if;
    if 'Entrega' = any(tipos) then
      partes := partes || format($q$select * from (select (left(coalesce(apih_idx.fin_hoy(r.fc, r.sube, $5), r.fin_alt), 10)) collate "C" f, 1 o, r.id, ''::text collate "C" reg, r.id ini, ''::text col, 0 pos, r.lista,
          %s propio, %s suyo, i.titulo, i.areas_f from %s r join apih_idx.iniciativas i on i.id = r.id and %s
          where not r.hecho and r.fase in ('Planificación', 'Ejecución', 'Transición', 'Cierre')) x where apih_idx.fecha_valida(x.f) %s$q$,
        case when s_persona = '' then 'true' else 'r.id = any($4)' end, case when s_persona = '' then 'true' else 'r.lider = $8' end,
        apih_idx.resumen_desde(p.rol = 'admin'), perm_i, case when rango then 'and x.f >= $6 and x.f <= $7' else '' end);
    end if;
    if 'Vencimiento' = any(tipos) then
      -- decisiones pendientes y puntos de acta abiertos: tramo de la clave de orden de los trámites abiertos
      filtro := case when rango then 'and h.clave >= ''0|'' || $6 and h.clave < ''0|'' || $7 || ''~''' else 'and h.clave < ''1|''' end;
      partes := partes || format($q$select (left(h.fecha, 10)) collate "C", 2, h.reg, ''::text collate "C", h.ini, ''::text, 0, h.origen, true, %s, i.titulo, i.areas_f
          from apih_idx.tramites h left join apih_idx.iniciativas i on i.id = h.ini and %s
          where h.clase = 'dec' and h.estado = 'Pendiente' and %s and i.estado is distinct from 'Stand By' and apih_idx.fecha_valida(left(h.fecha, 10)) %s$q$,
        case when s_persona = '' then 'true' else 'case when h.persona <> '''' then h.persona = $8 else h.ini = any($4) end' end, perm_i, perm_t, filtro);
      partes := partes || format($q$select v.fecha, 3, h.id, ''::text collate "C", h.ini, ''::text, 0, 'APIH_Riesgos', true, %s, i.titulo, i.areas_f
          from apih_idx.riesgo_rev v join apih_idx.riesgos h on h.id = v.id left join apih_idx.iniciativas i on i.id = h.ini and %s
          where h.estado <> 'Cerrado' and %s and i.estado is distinct from 'Stand By' %s$q$,
        case when s_persona = '' then 'true' else 'case when h.dueno <> '''' then h.dueno = $8 else h.ini = any($4) end' end, perm_i, perm_t,
        case when rango then 'and v.fecha >= $6 and v.fecha <= $7' else '' end);
      partes := partes || format($q$select (left(h.fecha, 10)) collate "C", 4, (case when h.id = '' then h.reg || '-' || h.k || '-' || h.pos else h.id end) collate "C", h.reg, h.ini, h.k, h.pos, h.origen,
          true, %s, i.titulo, i.areas_f from apih_idx.tramites h left join apih_idx.iniciativas i on i.id = h.ini and %s
          where h.clase = 'acu' and h.origen = 'APIH_Comites' and h.abierto and %s and apih_idx.fecha_valida(left(h.fecha, 10)) %s$q$,
        case when s_persona = '' then 'true' else 'case when h.persona <> '''' then h.persona = $8 else h.ini = any($4) end' end, perm_i, perm_t, filtro);
    end if;
    if not rango and por_resumen then   -- los demás orígenes, sin los hitos (siempre van primero)
      sin_hitos := case when cardinality(partes) > 1 then '(' || array_to_string(partes[2:], ' union all ') || ') e(f, o, id, reg, ini, col, pos, lista, propio, suyo, titulo, areas_f)' end;
    end if;
    if cardinality(partes) = 0 then partes := array['select ''''::text collate "C" f, 0 o, ''''::text collate "C" id, ''''::text collate "C" reg, ''''::text ini, ''''::text col, 0 pos, ''''::text lista, true propio, true suyo, ''''::text titulo, ''{}''::text[] areas_f where false']; end if;
    fuentes := fuentes || ('(' || array_to_string(partes, ' union all ') || ') e(f, o, id, reg, ini, col, pos, lista, propio, suyo, titulo, areas_f)');
  end loop;

  -- filtros globales: lo de la persona, el área de la iniciativa (solo si se ve) y la iniciativa elegida
  filtro := 'e.propio and e.suyo' || case when s_area <> '' then ' and coalesce($3 = any(e.areas_f), false)' else '' end || case when s_ini <> '' then ' and e.ini = $9' else '' end;

  c := string_to_array(coalesce(p_cursor, ''), '|'); nc := coalesce(cardinality(c), 0);
  if nc < 4 or c[2] !~ '^[0-9]{1,4}$' then c := null; end if;

  execute 'with ev as materialized (select * from ' || fuentes[1] || ' where ' || filtro || '),
      d as (select f, count(*) n from ev group by f),
      t as (select f, o, id, reg, ini, col, pos, lista, titulo from (select ev.*, row_number() over (partition by f order by o, id, reg) rn from ev) z where rn <= 4),
      l as (select * from ev where f >= $10 and f <= $11),
      pg as (select f, o, id, reg, ini, col, pos, lista, titulo from l '
      || case when c is not null then 'where (f, o, id, reg) > ($12, $13, $14, $15) ' else '' end || 'order by f, o, id, reg limit ' || (lim + 1) || ')
    select coalesce((select jsonb_object_agg(f, jsonb_build_object(''n'', n, ''top'', ''[]''::jsonb)) from d), ''{}''),
           coalesce((select jsonb_agg(to_jsonb(t) order by t.f, t.o, t.id, t.reg) from t), ''[]''),
           coalesce((select jsonb_agg(to_jsonb(pg) order by pg.f, pg.o, pg.id, pg.reg) from pg), ''[]''), (select count(*) from l)'
    into dias, top, pag, total
    using public.apih_tok(p.proyectos), p.areas, s_area, inis, hoy, s_desde, s_hasta, s_persona, s_ini, ld, lh,
          c[1], case when c is not null then c[2]::int end, case when c is not null then array_to_string(c[3:nc - 1], '|') end, c[nc];

  if not por_resumen then
    execute 'select count(*) filter (where e.propio), count(*) filter (where ' || filtro || ') from ' || fuentes[2]
      into universo, filtrados using public.apih_tok(p.proyectos), p.areas, s_area, inis, hoy, s_desde, s_hasta, s_persona, s_ini;
  else
    universo := 0; filtrados := 0;
    if sin_hitos is not null then
      execute 'select count(*), count(*) filter (where ' || filtro || ') from ' || sin_hitos
        into universo, filtrados using public.apih_tok(p.proyectos), p.areas, s_area, inis, hoy, s_desde, s_hasta, s_persona, s_ini;
    end if;
    execute 'select coalesce(sum(h.n), 0), coalesce(sum(h.n) filter (where $3 = '''' or $3 = any(h.areas_f)), 0) from apih_idx.hitos_resumen h where apih_idx.fecha_valida(left(h.fecha_t, 10))'
         || case when todo then '' else ' and (h.comun or h.toks && $2)' end || case when p.rol = 'admin' then '' else ' and (h.dif = '''' or public.apih_ve_area(nullif(h.dif, ''-'')))' end
      into h_uni, h_fil using public.apih_tok(p.proyectos), p.areas, s_area;
    universo := universo + h_uni; filtrados := filtrados + h_fil;
    -- los conteos no traen las canceladas, que el calendario sí muestra
    execute 'select count(*), count(*) filter (where $3 = '''' or $3 = any(i.areas_f)) from apih_idx.iniciativas i join apih_idx.hitos h on h.ini = i.id where i.estado = ''Cancelado'' and '
         || perm_i || ' and ' || ver_h || ' and apih_idx.fecha_valida(left(h.fecha_t, 10))'
      into c_uni, h_fil using public.apih_tok(p.proyectos), p.areas, s_area;
    universo := universo + c_uni; filtrados := filtrados + h_fil;
    if s_ini <> '' then   -- una iniciativa: se cuentan sus filas por índice
      execute 'select count(*) from ' || fuentes[2] || ' where ' || filtro into filtrados using public.apih_tok(p.proyectos), p.areas, s_area, inis, hoy, s_desde, s_hasta, s_persona, s_ini;
    end if;
  end if;

  for u in select apih_idx.evento(z.e, apih_idx.json_de(x.datos)) from jsonb_array_elements(top) with ordinality z(e, o)
             join public.registros x on x.lista = z.e ->> 'lista' and x.id = coalesce(nullif(z.e ->> 'reg', ''), z.e ->> 'id') order by z.o loop
    dias := jsonb_set(dias, array[u ->> 'f', 'top'], (dias -> (u ->> 'f') -> 'top') || jsonb_build_array(u));
  end loop;
  n := jsonb_array_length(pag);
  if n > lim then
    pag := pag - lim;
    u := pag -> (lim - 1);
    ultima := concat_ws('|', u ->> 'f', u ->> 'o', u ->> 'id', u ->> 'reg');
  end if;
  select coalesce(jsonb_agg(apih_idx.evento(z.e, apih_idx.json_de(x.datos)) order by z.o), '[]') into filas
    from jsonb_array_elements(pag) with ordinality z(e, o) join public.registros x on x.lista = z.e ->> 'lista' and x.id = coalesce(nullif(z.e ->> 'reg', ''), z.e ->> 'id');
  return jsonb_build_object('dias', dias, 'filas', filas, 'cursor', ultima, 'total', total, 'universo', universo, 'filtrados', filtrados);
end $$;
revoke all on function public.apih_lista_calendario(jsonb, text, int) from public, anon, authenticated;
