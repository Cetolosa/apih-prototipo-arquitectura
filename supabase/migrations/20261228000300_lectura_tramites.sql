-- =====================================================================================
-- APIH Prototipo · Lectura por pantalla para un millón (3): apih_lista_decisiones, apih_lista_cambios y apih_lista_compromisos
-- (con los puntos de acta). Sin exponer. Referencia: api/src/commands/listasTramites.ts (deReferencia) del Corporativo.
-- Aquí los filtros globales usan la iniciativa real; solo su título depende de que la persona la vea.
-- =====================================================================================
drop function if exists apih_idx.fila_tramite(text, text, text, text, int, text, jsonb);
drop function if exists apih_idx.filas_tramite(text, text, text, jsonb);
drop table if exists apih_idx.tramites, apih_idx.tramites_n;

create table apih_idx.tramites (
  clase    text not null,               -- dec | cam | acu
  origen   text not null,               -- lista de la fila
  reg      text collate "C" not null,   -- id de la fila
  k        text not null,               -- '' o el arreglo del acta
  pos      int not null,
  id       text not null,
  ini      text collate "C" not null,
  area     text,
  toks     text[] not null,
  comun    boolean not null,
  con_ficha boolean not null,
  hay_ini  boolean not null,
  raro     boolean not null,            -- alcance distinto del de su iniciativa: la visibilidad del título se revisa al leer
  sb       boolean not null,
  areas_f  text[] not null,
  lider    text,
  tipo     text not null,
  estado   text not null,
  abierto  boolean not null,
  persona  text not null,
  de       text not null,
  fecha    text collate "C" not null,
  texto    text not null,               -- lo que se busca, sin el título de la iniciativa
  busca    tsvector,
  clave    text collate "C" not null,   -- abiertos primero, por fecha
  primary key (origen, reg, k, pos)
);
create index tramites_clave_idx on apih_idx.tramites (clase, clave);
create index tramites_persona_idx on apih_idx.tramites (clase, (left(persona, 300)), clave);
create index tramites_de_idx on apih_idx.tramites (clase, (left(de, 300)), clave);
create index tramites_lider_idx on apih_idx.tramites (clase, (left(lider, 300))) where persona = '';
create index tramites_ini_idx on apih_idx.tramites (ini, clase, clave);
create index tramites_toks_idx on apih_idx.tramites using gin (toks);
create index tramites_sinficha_idx on apih_idx.tramites (clase, clave) where not con_ficha;
create index tramites_busca_idx on apih_idx.tramites using gin (busca);
create index tramites_raro_idx on apih_idx.tramites (clase, clave) where raro;

create table apih_idx.tramites_n (   -- conteos sin las iniciativas en Stand By; la fecha solo interesa en compromisos
  clase text not null, vis text[] not null, comun boolean not null, hay_ini boolean not null, areas_f text[] not null,
  tipo text not null, estado text not null, abierto boolean not null, fecha text collate "C" not null, n bigint not null,
  primary key (clase, vis, comun, hay_ini, areas_f, tipo, estado, abierto, fecha)
);
alter table apih_idx.tramites enable row level security;
alter table apih_idx.tramites_n enable row level security;

create or replace function apih_idx.fila_tramite(p_clase text, p_origen text, p_reg text, p_k text, p_pos int, p_area text, j jsonb)
returns apih_idx.tramites language sql immutable as
$$ select row(p_clase, p_origen, p_reg, p_k, p_pos, case when p_origen = 'APIH_Comites' then coalesce(j ->> 'id', '') else p_reg end, coalesce(j ->> 'ini', ''), p_area, t,
              (not exists (select 1 from unnest(t) x where x not like '@%') or 'Transversal' = any(t)) and not '@__huerfano' = any(t),
              exists (select 1 from unnest(t) x where x like '@%'),
              false, false, false, '{}', null, coalesce(j ->> 'tipo', ''), v.estado,
              v.estado = case p_clase when 'dec' then 'Pendiente' when 'cam' then 'Solicitado' else 'Abierto' end,
              v.persona, v.de, v.fecha, v.texto, null,
              (case when v.estado = case p_clase when 'dec' then 'Pendiente' when 'cam' then 'Solicitado' else 'Abierto' end then '0|' else '1|' end)
                || case when v.fecha = '' and p_clase <> 'cam' then '9' else left(v.fecha, 40) end || '|'
                || case when p_origen = 'APIH_Comites' then left(coalesce(j ->> 'id', ''), 100) else p_reg end || '|' || p_reg || '|' || p_k || '|' || p_pos)::apih_idx.tramites
     from (select public.apih_areas(p_area) t) a,
     lateral (select case when p_origen = 'APIH_Comites' then case when j ->> 'estado' in ('Abierta', 'Abierto') then 'Abierto' else 'Cumplido' end else coalesce(j ->> 'estado', '') end estado,
                     coalesce(case when p_clase = 'acu' then j ->> 'resp' else j ->> 'solicita' end, '') persona,
                     coalesce(case when p_clase = 'acu' and p_origen <> 'APIH_Comites' then j ->> 'de' end, '') de,
                     coalesce(case when p_clase = 'cam' then j ->> 'creada' else j ->> 'limite' end, '') fecha,
                     concat_ws(' ', variadic case when p_origen = 'APIH_Comites' then array[j ->> 'texto', j ->> 'resp']
                                                  when p_clase = 'dec' then array[j ->> 'titulo', j ->> 'recomendacion']
                                                  when p_clase = 'cam' then array[j ->> 'desc', j ->> 'motivo', j ->> 'solicita']
                                                  else array[j ->> 'texto', j ->> 'resp', j ->> 'de', j ->> 'tema'] end) texto) v $$;

create or replace function apih_idx.filas_tramite(p_lista text, p_reg text, p_area text, j jsonb) returns setof apih_idx.tramites language sql immutable as
$$ select f.* from apih_idx.fila_tramite(case p_lista when 'APIH_Decisiones' then 'dec' when 'APIH_Cambios' then 'cam' else 'acu' end, p_lista, p_reg, '', 0, p_area, j) f
    where p_lista in ('APIH_Decisiones', 'APIH_Cambios', 'APIH_Compromisos') and j is not null
   union all
   select f.* from unnest(array['acciones', 'compromisos']) k
     cross join lateral jsonb_array_elements(case when jsonb_typeof(j -> k) = 'array' then j -> k else '[]'::jsonb end) with ordinality x(e, o)
     cross join lateral apih_idx.fila_tramite('acu', p_lista, p_reg, k, (o - 1)::int, p_area, e) f
    where p_lista = 'APIH_Comites' and jsonb_typeof(e) = 'object' $$;

create or replace function apih_idx.contar_tramites(p_signo int, p_ini text, p_lista text, p_reg text) returns void language plpgsql security definer set search_path = public as
$$ begin
  insert into apih_idx.tramites_n as t
  select h.clase, apih_idx.sin_fichas(h.toks), h.comun, h.hay_ini, h.areas_f, h.tipo, h.estado, h.abierto, case when h.clase = 'acu' then left(h.fecha, 40) else '' end, p_signo * count(*)
    from apih_idx.tramites h where (p_reg is null and h.ini = p_ini or h.origen = p_lista and h.reg = p_reg) and not h.sb
   group by 1, 2, 3, 4, 5, 6, 7, 8, 9 order by 1, 2, 3, 4, 5, 6, 7, 8, 9
  on conflict (clase, vis, comun, hay_ini, areas_f, tipo, estado, abierto, fecha) do update set n = t.n + excluded.n;
  if p_signo < 0 then
    delete from apih_idx.tramites_n t using apih_idx.tramites h where (p_reg is null and h.ini = p_ini or h.origen = p_lista and h.reg = p_reg) and t.n = 0
      and t.clase = h.clase and t.vis = apih_idx.sin_fichas(h.toks) and t.comun = h.comun and t.tipo = h.tipo and t.estado = h.estado
      and t.fecha = case when h.clase = 'acu' then left(h.fecha, 40) else '' end;
  end if;
end $$;

create or replace function apih_idx.heredar_tramites(p_ini text, p_lista text, p_reg text) returns void language plpgsql security definer set search_path = public as
$$ begin
  update apih_idx.tramites h set
    hay_ini = i.id is not null, raro = apih_idx.alcance_raro(h.ini, h.area, i.id, i.area), sb = coalesce(i.estado = 'Stand By', false),
    areas_f = coalesce(i.areas_f, '{}'), lider = i.lider,
    busca = apih_idx.busca_de(concat_ws(' ', h.texto, case when not apih_idx.alcance_raro(h.ini, h.area, i.id, i.area) then i.titulo end))
   from apih_idx.tramites x left join apih_idx.iniciativas i on i.id = x.ini
   where h.origen = x.origen and h.reg = x.reg and h.k = x.k and h.pos = x.pos and (p_reg is null and x.ini = p_ini or x.origen = p_lista and x.reg = p_reg);
end $$;

create or replace function apih_idx.anotar_tramite(p_lista text, p_reg text) returns void language plpgsql security definer set search_path = public as
$$ begin
  perform apih_idx.contar_tramites(-1, null, p_lista, p_reg);
  delete from apih_idx.tramites where origen = p_lista and reg = p_reg;
  insert into apih_idx.tramites select f.* from public.registros r cross join lateral apih_idx.filas_tramite(r.lista, r.id, r.area, apih_idx.json_de(r.datos)) f
   where r.lista = p_lista and r.id = p_reg;
  if not found then return; end if;
  perform apih_idx.heredar_tramites(null, p_lista, p_reg);
  perform apih_idx.contar_tramites(1, null, p_lista, p_reg);
end $$;

create or replace function apih_idx.al_escribir_tramite() returns trigger language plpgsql security definer set search_path = public as
$$ begin
  if tg_op <> 'INSERT' and old.lista in ('APIH_Decisiones', 'APIH_Cambios', 'APIH_Compromisos', 'APIH_Comites') then perform apih_idx.anotar_tramite(old.lista, old.id); end if;
  if tg_op <> 'DELETE' and new.lista in ('APIH_Decisiones', 'APIH_Cambios', 'APIH_Compromisos', 'APIH_Comites')
     and (tg_op = 'INSERT' or (new.lista, new.id) is distinct from (old.lista, old.id) or new.datos <> old.datos or new.area is distinct from old.area) then
    perform apih_idx.anotar_tramite(new.lista, new.id);
  end if;
  return null;
end $$;

create or replace function apih_idx.iniciativa_en_tramites() returns trigger language plpgsql security definer set search_path = public as
$$ declare v_id text := case when tg_op = 'DELETE' then old.id else new.id end;
begin
  if tg_op = 'UPDATE' and row(old.area, old.areas_f, old.estado = 'Stand By', old.lider, old.titulo)
      is not distinct from row(new.area, new.areas_f, new.estado = 'Stand By', new.lider, new.titulo) then return null; end if;
  perform apih_idx.contar_tramites(-1, v_id, null, null);
  perform apih_idx.heredar_tramites(v_id, null, null);
  perform apih_idx.contar_tramites(1, v_id, null, null);
  return null;
end $$;

create or replace function apih_idx.vaciar_tramites() returns trigger language plpgsql security definer set search_path = public as
$$ begin truncate apih_idx.tramites, apih_idx.tramites_n; return null; end $$;

create or replace function apih_idx.reconstruir_tramites() returns void language plpgsql security definer set search_path = public as
$$ begin
  lock table public.registros in share row exclusive mode;
  truncate apih_idx.tramites, apih_idx.tramites_n;
  drop index if exists apih_idx.tramites_toks_idx, apih_idx.tramites_busca_idx;
  insert into apih_idx.tramites
  select h.clase, h.origen, h.reg, h.k, h.pos, h.id, h.ini, h.area, h.toks, h.comun, h.con_ficha, i.id is not null, apih_idx.alcance_raro(h.ini, h.area, i.id, i.area),
         coalesce(i.estado = 'Stand By', false), coalesce(i.areas_f, '{}'), i.lider, h.tipo, h.estado, h.abierto, h.persona, h.de, h.fecha, h.texto,
         apih_idx.busca_de(concat_ws(' ', h.texto, case when not apih_idx.alcance_raro(h.ini, h.area, i.id, i.area) then i.titulo end)), h.clave
    from (select f.* from (select lista, id, area, apih_idx.json_de(datos) j from public.registros where lista in ('APIH_Decisiones', 'APIH_Cambios', 'APIH_Compromisos', 'APIH_Comites') offset 0) q
           cross join lateral apih_idx.filas_tramite(q.lista, q.id, q.area, q.j) f offset 0) h
    left join apih_idx.iniciativas i on i.id = h.ini;
  create index tramites_toks_idx on apih_idx.tramites using gin (toks);
  create index tramites_busca_idx on apih_idx.tramites using gin (busca);
  insert into apih_idx.tramites_n select clase, apih_idx.sin_fichas(toks), comun, hay_ini, areas_f, tipo, estado, abierto, case when clase = 'acu' then left(fecha, 40) else '' end, count(*)
    from apih_idx.tramites where not sb group by 1, 2, 3, 4, 5, 6, 7, 8, 9;
  analyze apih_idx.tramites; analyze apih_idx.tramites_n;
end $$;

drop trigger if exists apih_idx_tramites on public.registros;
create trigger apih_idx_tramites after insert or update or delete on public.registros for each row execute function apih_idx.al_escribir_tramite();
drop trigger if exists apih_idx_tramites_vaciar on public.registros;
create trigger apih_idx_tramites_vaciar after truncate on public.registros for each statement execute function apih_idx.vaciar_tramites();
drop trigger if exists apih_idx_tramites on apih_idx.iniciativas;
create trigger apih_idx_tramites after insert or update or delete on apih_idx.iniciativas for each row execute function apih_idx.iniciativa_en_tramites();

-- ---- la lectura (una para las tres pantallas) ---------------------------------------------
create or replace function apih_idx.tramites_pagina(p_clase text, p_filtros jsonb, p_cursor text, p_limite int) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  s_area text; s_persona text; s_q text; s_ini text; s_tipo text; s_estado text; s_vista text; yo text;
  lim int := least(200, greatest(1, coalesce(nullif(p_limite, 0), 100)));
  p public.perfiles; restr boolean; todo boolean; ptoks text[]; terms text[]; tsq tsquery; hoy text := public.apih_hoy()::text; semana text := (public.apih_hoy() + 7)::text;
  def text := case p_clase when 'dec' then 'Pendiente' when 'cam' then 'Solicitado' else 'Abierto' end;
  perm text := 'true'; perm_i text := 'true'; vivos text[]; uni text[]; tab text[]; vuni text[]; rol boolean; resumen boolean;
  g_vivos text; g_uni text; filas jsonb; n_filas int; ultima text; total bigint; cuentas jsonb; base jsonb;
  unir constant text := 'apih_idx.tramites h where ';
  cols constant text := 'h.tipo, h.estado, h.abierto, case when h.clase = ''acu'' then left(h.fecha, 40) else '''' end fecha';
begin
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  rol := p.email is not null;
  if not rol then
    return jsonb_build_object('filas', '[]'::jsonb, 'cursor', null, 'total', 0) || case p_clase
      when 'dec' then '{"porTipo":[]}'::jsonb when 'cam' then '{"totales":{"Solicitado":0,"Aprobado":0,"Rechazado":0,"todos":0}}'::jsonb
      else '{"totales":{"abiertos":0,"vencidos":0,"semana":0,"cumplidos":0},"vistas":{"debo":0,"deben":0,"todos":0}}'::jsonb end;
  end if;
  s_area := case when jsonb_typeof(f -> 'area') = 'string' and f ->> 'area' <> 'Todas' then f ->> 'area' else '' end;
  s_persona := case when jsonb_typeof(f -> 'persona') = 'string' then f ->> 'persona' else '' end;
  s_q := case when jsonb_typeof(f -> 'q') = 'string' then f ->> 'q' else '' end;
  s_ini := case when jsonb_typeof(f -> 'ini') = 'string' then f ->> 'ini' else '' end;
  s_tipo := case when jsonb_typeof(f -> 'tipo') = 'string' then f ->> 'tipo' else '' end;
  s_estado := case when jsonb_typeof(f -> 'estado') = 'string' then f ->> 'estado' else def end;
  s_vista := case when p_clase <> 'acu' then '' when f ->> 'vista' in ('deben', 'todos') then f ->> 'vista' else 'debo' end;
  yo := coalesce(p.nombre, '');

  restr := public.apih_restringido(p); todo := p.rol = 'admin' or (not restr and (p.app_rol = 'Responsable' or p.ve_todo));
  ptoks := public.apih_tok(p.proyectos);
  if restr then perm := '(h.toks && $1 or not h.con_ficha)'; perm_i := '(i.toks && $1 or not i.con_ficha)';
  elsif not todo then perm := '(h.comun or h.toks && $2)'; perm_i := '(i.comun or i.toks && $2)'; end if;

  vivos := array[format('h.clase = %L', p_clase), perm, 'not h.sb'];
  uni := vivos;
  if s_area <> '' then uni := uni || '(not h.hay_ini or $3 = any(h.areas_f))'::text; end if;
  if s_persona <> '' then
    uni := uni || '(left(h.persona, 300) = left($4, 300) and h.persona = $4 or h.persona = '''' and left(h.lider, 300) = left($4, 300) and h.lider = $4)'::text;
  end if;
  tab := uni;
  if s_vista = 'debo' then tab := tab || 'left(h.persona, 300) = left($5, 300) and h.persona = $5'::text;
  elsif s_vista = 'deben' then tab := tab || 'left(h.de, 300) = left($5, 300) and h.de = $5 and h.persona <> $5'::text; end if;
  if s_estado <> '' then   -- abiertos y cerrados son dos tramos de la clave de orden
    if p_clase = 'acu' then tab := tab || case when s_estado = 'Abierto' then 'h.clave < ''1|''' else 'h.clave >= ''1|''' end;
    elsif s_estado = def then tab := tab || 'h.clave < ''1|'' and h.estado = $6'::text;
    else tab := tab || 'h.clave >= ''1|'' and h.estado = $6'::text; end if;
  end if;
  if s_tipo <> '' then tab := tab || 'h.tipo = $7'::text; end if;
  if s_ini <> '' then tab := tab || case when s_ini = '__gen' then 'h.ini = ''''' else 'h.ini = $8' end; end if;
  terms := (select coalesce(array_agg(w order by o), '{}') from (
              select w, min(o) o from unnest(apih_idx.en_orden(s_q)) with ordinality z(w, o) group by w order by min(o) limit 6) y);
  if cardinality(terms) > 0 then
    tsq := (select string_agg('''' || w || ''':*', ' & ') from unnest(terms) w)::tsquery;
    -- en las «raras» el título se suma al buscar, y solo si la persona ve la iniciativa
    tab := tab || format('(not h.raro and h.busca @@ %L::tsquery or h.raro and (h.busca || apih_idx.busca_de(coalesce((select i.titulo from apih_idx.iniciativas i where i.id = h.ini and %s), ''''))) @@ %L::tsquery)', tsq, perm_i, tsq);
  end if;

  execute 'select count(*), coalesce(jsonb_agg(jsonb_build_object(''origen'', q.origen, ''reg'', q.reg, ''k'', q.k, ''pos'', q.pos, ''id'', q.id, ''ini'', q.ini, ''clave'', q.clave) order by q.clave), ''[]'')
             from (select h.origen, h.reg, h.k, h.pos, h.id, h.ini, h.clave from ' || unir
          || array_to_string(tab || case when coalesce(p_cursor, '') <> '' then array['h.clave > $9'] else '{}'::text[] end, ' and ') || ' order by h.clave limit ' || (lim + 1) || ') q'
    into n_filas, filas using ptoks, p.areas, s_area, s_persona, yo, s_estado, s_tipo, s_ini, p_cursor;
  if n_filas > lim then filas := filas - lim; ultima := filas -> (lim - 1) ->> 'clave'; end if;
  -- el registro tal como lo puede ver la persona; de un comité, solo ese punto del acta
  execute $q$select coalesce(jsonb_agg(case when e ->> 'origen' <> 'APIH_Comites'
        then v.j || jsonb_build_object('id', e ->> 'id', 'iniTitulo', i.titulo, 'src', 'acu')
        else jsonb_build_object('id', e ->> 'id', 'texto', coalesce(v.x -> 'texto', '""'), 'resp', coalesce(v.x -> 'resp', '""'), 'de', '', 'limite', v.x -> 'limite',
               'ini', case when coalesce(v.x ->> 'ini', '') <> '' then v.x -> 'ini' end, 'estado', case when v.x ->> 'estado' in ('Abierta', 'Abierto') then 'Abierto' else 'Cumplido' end,
               'tema', '', 'iniTitulo', i.titulo, 'src', 'com', 'c', e ->> 'reg', 'k', e ->> 'k', 'comiteFecha', v.j -> 'fecha') end order by o), '[]')
     from jsonb_array_elements($3) with ordinality z(e, o)
     join public.registros r on r.lista = e ->> 'origen' and r.id = e ->> 'reg'
     cross join lateral (select substr(case when public.apih_ve_montos() then r.datos else public.apih_datos_sin_montos(r.lista, r.datos) end, 4)::jsonb j) u
     cross join lateral (select u.j, u.j -> (e ->> 'k') -> (e ->> 'pos')::int x) v
     left join apih_idx.iniciativas i on i.id = e ->> 'ini' and $q$ || perm_i
    into filas using ptoks, p.areas, filas;

  -- total de la tabla
  resumen := s_persona = '' and not restr;
  if cardinality(terms) = 0 and s_ini = '' and resumen and s_vista in ('', 'todos') then
    vuni := array[format('h.clase = %L', p_clase), case when todo then 'true' else '(h.comun or h.vis && $2)' end];
    if s_area <> '' then vuni := vuni || '(not h.hay_ini or $3 = any(h.areas_f))'::text; end if;
    if s_tipo <> '' then vuni := vuni || 'h.tipo = $7'::text; end if;
    if s_estado <> '' then vuni := vuni || case when p_clase = 'acu' then case when s_estado = 'Abierto' then 'h.abierto' else 'not h.abierto' end else 'h.estado = $6' end; end if;
    execute 'select coalesce(sum(n), 0)::bigint from apih_idx.tramites_n h where ' || array_to_string(vuni, ' and ')
      into total using ptoks, p.areas, s_area, s_persona, yo, s_estado, s_tipo, s_ini;
  else
    execute 'select count(*) from (select 1 from ' || unir || array_to_string(tab, ' and ') || case when cardinality(terms) > 0 then ' limit 10001' else '' end || ') q'
      into total using ptoks, p.areas, s_area, s_persona, yo, s_estado, s_tipo, s_ini;
  end if;

  -- contadores de la pantalla
  vuni := array[format('h.clase = %L', p_clase), case when todo then 'true' else '(h.comun or h.vis && $2)' end];
  g_vivos := case when not restr then 'select h.tipo, h.estado, h.abierto, h.fecha, h.n from apih_idx.tramites_n h where ' || array_to_string(vuni, ' and ')
                  else 'select ' || cols || ', 1::bigint n from ' || unir || array_to_string(vivos, ' and ') end;
  if p_clase = 'dec' then
    execute 'select jsonb_build_object(''porTipo'', coalesce(jsonb_agg(jsonb_build_object(''tipo'', tipo, ''pendientes'', a, ''resueltas'', c) order by tipo collate "C"), ''[]''))
               from (select tipo, coalesce(sum(n) filter (where abierto), 0)::bigint a, coalesce(sum(n) filter (where not abierto), 0)::bigint c from (' || g_vivos || ') g group by tipo having sum(n) <> 0) t'
      into cuentas using ptoks, p.areas;
  elsif p_clase = 'cam' then
    execute 'select jsonb_build_object(''totales'', jsonb_build_object(''Solicitado'', coalesce(sum(n) filter (where estado = ''Solicitado''), 0), ''Aprobado'', coalesce(sum(n) filter (where estado = ''Aprobado''), 0),
               ''Rechazado'', coalesce(sum(n) filter (where estado = ''Rechazado''), 0), ''todos'', coalesce(sum(n), 0))) from (' || g_vivos || ') g'
      into cuentas using ptoks, p.areas;
  else
    if resumen then
      if s_area <> '' then vuni := vuni || '(not h.hay_ini or $3 = any(h.areas_f))'::text; end if;
      g_uni := 'select h.abierto, h.fecha, h.n from apih_idx.tramites_n h where ' || array_to_string(vuni, ' and ');
    else
      g_uni := 'select h.abierto, h.fecha, 1::bigint n from ' || unir || array_to_string(uni, ' and ');
    end if;
    g_uni := 'with todos as materialized (' || g_uni || '),
      debo as materialized (select h.abierto, left(h.fecha, 40) collate "C" fecha, 1::bigint n from ' || unir || array_to_string(uni || 'left(h.persona, 300) = left($5, 300) and h.persona = $5'::text, ' and ') || '),
      deben as materialized (select h.abierto, left(h.fecha, 40) collate "C" fecha, 1::bigint n from ' || unir || array_to_string(uni || 'left(h.de, 300) = left($5, 300) and h.de = $5 and h.persona <> $5'::text, ' and ') || ')
      select jsonb_build_object(''totales'', (select jsonb_build_object(''abiertos'', coalesce(sum(n) filter (where abierto), 0),
          ''vencidos'', coalesce(sum(n) filter (where abierto and fecha <> '''' and fecha < $10), 0),
          ''semana'', coalesce(sum(n) filter (where abierto and fecha >= $10 and fecha <= $11), 0), ''cumplidos'', coalesce(sum(n) filter (where not abierto), 0)) from ' || s_vista || '),
        ''vistas'', jsonb_build_object(''debo'', (select coalesce(sum(n) filter (where abierto), 0) from debo), ''deben'', (select coalesce(sum(n) filter (where abierto), 0) from deben),
          ''todos'', (select coalesce(sum(n) filter (where abierto), 0) from todos)))';
    execute g_uni into cuentas using ptoks, p.areas, s_area, s_persona, yo, s_estado, s_tipo, s_ini, p_cursor, hoy, semana;
  end if;

  return jsonb_build_object('filas', filas, 'cursor', ultima) || cuentas
       || case when cardinality(terms) > 0 and total > 10000 then '{"total":10000,"totalMinimo":true}'::jsonb else jsonb_build_object('total', total) end;
end $$;

create or replace function public.apih_lista_decisiones(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null) returns jsonb
language sql stable security definer set search_path = public as $$ select apih_idx.tramites_pagina('dec', p_filtros, p_cursor, p_limite) $$;
create or replace function public.apih_lista_cambios(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null) returns jsonb
language sql stable security definer set search_path = public as $$ select apih_idx.tramites_pagina('cam', p_filtros, p_cursor, p_limite) $$;
create or replace function public.apih_lista_compromisos(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null) returns jsonb
language sql stable security definer set search_path = public as $$ select apih_idx.tramites_pagina('acu', p_filtros, p_cursor, p_limite) $$;

revoke all on function public.apih_lista_decisiones(jsonb, text, int), public.apih_lista_cambios(jsonb, text, int), public.apih_lista_compromisos(jsonb, text, int) from public, anon, authenticated;
revoke all on all tables in schema apih_idx from public, anon, authenticated;
revoke all on all functions in schema apih_idx from public, anon, authenticated;
select apih_idx.reconstruir_tramites();
