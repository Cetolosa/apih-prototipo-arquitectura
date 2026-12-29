-- =====================================================================================
-- APIH Prototipo · Lectura por pantalla: apih_lista_bitacora. Sin exponer (igual que hitos).
-- Referencia: api/src/commands/listas.ts (listaBitacora) del Corporativo.
-- De lo más nuevo a lo más antiguo, por página; total y temas desde conteos mantenidos con las mismas filas.
-- =====================================================================================
drop function if exists apih_idx.fila_bitacora(text, text, jsonb);
drop table if exists apih_idx.bitacora, apih_idx.bitacora_n, apih_idx.bitacora_f;

create table apih_idx.bitacora (
  id        text collate "C" primary key,
  ini       text collate "C" not null,
  area      text,
  toks      text[] not null,
  comun     boolean not null,
  con_ficha boolean not null,
  -- heredado de la iniciativa (se actualiza al cambiarla)
  hay_ini   boolean not null default false,
  raro      boolean not null default false,   -- alcance distinto del de su iniciativa: la visibilidad de esta se revisa al leer
  areas_f   text[] not null default '{}',
  tipo      text not null,
  tema      text collate "C" not null,
  ts_f      text collate "C" not null,        -- orden de la ficha
  busca     tsvector,
  busca_sm  tsvector,                         -- lo que puede buscar quien no ve montos, solo si difiere
  clave     text collate "C" not null         -- orden y cursor (descendente)
);
create index bitacora_clave_idx on apih_idx.bitacora (clave);
create index bitacora_ini_idx on apih_idx.bitacora (ini, clave);
create index bitacora_ficha_idx on apih_idx.bitacora (ini, ts_f desc, id desc);
create index bitacora_tema_idx on apih_idx.bitacora ((left(tema, 300)), clave) where tema <> '';
create index bitacora_tipo_idx on apih_idx.bitacora ((left(tipo, 100)), clave);
create index bitacora_raro_idx on apih_idx.bitacora (clave) where raro;
create index bitacora_sinficha_idx on apih_idx.bitacora (clave) where not con_ficha;
create index bitacora_toks_idx on apih_idx.bitacora using gin (toks);
create index bitacora_busca_idx on apih_idx.bitacora using gin (busca);
create index bitacora_busca_sm_idx on apih_idx.bitacora using gin ((coalesce(busca_sm, busca)));

-- conteos (solo filas no «raras»): por alcance sin fichas, y por fichas para el perfil restringido a proyectos
create table apih_idx.bitacora_n (
  vis text[] not null, comun boolean not null, hay_ini boolean not null, areas_f text[] not null, tipo text not null, tema text collate "C" not null, n bigint not null,
  primary key (vis, comun, hay_ini, areas_f, tipo, tema)
);
create table apih_idx.bitacora_f (
  toks text[] not null, con_ficha boolean not null, hay_ini boolean not null, areas_f text[] not null, tipo text not null, tema text collate "C" not null, n bigint not null,
  primary key (toks, con_ficha, hay_ini, areas_f, tipo, tema)
);
alter table apih_idx.bitacora enable row level security;
alter table apih_idx.bitacora_n enable row level security;
alter table apih_idx.bitacora_f enable row level security;

-- el contenido tal como lo ve la persona (registros_v): con o sin montos
create or replace function apih_idx.registro_de(p_lista text, p_datos text, p_ve boolean) returns jsonb language plpgsql stable security definer set search_path = public as
$$ declare j jsonb := apih_idx.json_de(p_datos); begin
  if j is null or p_ve then return j; end if;
  return apih_idx.json_de(public.apih_datos_sin_montos(p_lista, p_datos));
end $$;

-- suma (+1) o resta (-1) de los conteos las filas de una iniciativa (p_id nulo) o una sola
create or replace function apih_idx.contar_bitacora(p_signo int, p_ini text, p_id text) returns void language plpgsql security definer set search_path = public as
$$ begin
  insert into apih_idx.bitacora_n as t
  select apih_idx.sin_fichas(h.toks), h.comun, h.hay_ini, h.areas_f, h.tipo, h.tema, p_signo * count(*)
    from apih_idx.bitacora h where (p_id is null and h.ini = p_ini or h.id = p_id) and not h.raro
   group by 1, 2, 3, 4, 5, 6 order by 1, 2, 3, 4, 5, 6
  on conflict (vis, comun, hay_ini, areas_f, tipo, tema) do update set n = t.n + excluded.n;
  insert into apih_idx.bitacora_f as t
  select h.toks, h.con_ficha, h.hay_ini, h.areas_f, h.tipo, h.tema, p_signo * count(*)
    from apih_idx.bitacora h where (p_id is null and h.ini = p_ini or h.id = p_id) and not h.raro
   group by 1, 2, 3, 4, 5, 6 order by 1, 2, 3, 4, 5, 6
  on conflict (toks, con_ficha, hay_ini, areas_f, tipo, tema) do update set n = t.n + excluded.n;
  if p_signo < 0 then
    delete from apih_idx.bitacora_n t using apih_idx.bitacora h where (p_id is null and h.ini = p_ini or h.id = p_id) and t.n = 0
      and t.vis = apih_idx.sin_fichas(h.toks) and t.comun = h.comun and t.hay_ini = h.hay_ini and t.areas_f = h.areas_f and t.tipo = h.tipo and t.tema = h.tema;
    delete from apih_idx.bitacora_f t using apih_idx.bitacora h where (p_id is null and h.ini = p_ini or h.id = p_id) and t.n = 0
      and t.toks = h.toks and t.con_ficha = h.con_ficha and t.hay_ini = h.hay_ini and t.areas_f = h.areas_f and t.tipo = h.tipo and t.tema = h.tema;
  end if;
end $$;

-- copia en las filas lo que heredan de su iniciativa y rearma las palabras (llevan su título)
create or replace function apih_idx.heredar_bitacora(p_ini text, p_id text) returns void language plpgsql security definer set search_path = public as
$$ begin
  update apih_idx.bitacora h set
    hay_ini = i.id is not null, raro = apih_idx.alcance_raro(h.ini, h.area, i.id, i.area), areas_f = coalesce(i.areas_f, '{}'),
    busca = apih_idx.busca_de(concat_ws(' ', w.completo, case when not apih_idx.alcance_raro(h.ini, h.area, i.id, i.area) then i.titulo end)),
    busca_sm = case when w.sin is distinct from w.completo then
      apih_idx.busca_de(concat_ws(' ', w.sin, case when not apih_idx.alcance_raro(h.ini, h.area, i.id, i.area) then i.titulo end)) end
   from apih_idx.bitacora x left join apih_idx.iniciativas i on i.id = x.ini
   join public.registros r on r.lista = 'APIH_Bitacora' and r.id = x.id
   cross join lateral (select concat_ws(' ', j ->> 'texto', j ->> 'autor', j ->> 'tema') completo, concat_ws(' ', s ->> 'texto', s ->> 'autor', s ->> 'tema') sin
                         from (select apih_idx.json_de(r.datos) j, apih_idx.registro_de(r.lista, r.datos, false) s offset 0) z) w
   where h.id = x.id and (p_id is null and x.ini = p_ini or x.id = p_id);
end $$;

create or replace function apih_idx.fila_bitacora(p_id text, p_area text, j jsonb) returns apih_idx.bitacora language sql immutable as
$$ select row(p_id, coalesce(j ->> 'ini', ''), p_area, t,
              (not exists (select 1 from unnest(t) x where x not like '@%') or 'Transversal' = any(t)) and not '@__huerfano' = any(t),
              exists (select 1 from unnest(t) x where x like '@%'),
              false, false, '{}', coalesce(j ->> 'tipo', ''), coalesce(j ->> 'tema', ''),
              left(coalesce(j ->> 'ts', case when j ? 'ts' then 'null' else 'undefined' end), 40), null, null,
              left(coalesce(j ->> 'ts', ''), 40) || '|' || p_id)::apih_idx.bitacora
     from (select public.apih_areas(p_area) t) a $$;

create or replace function apih_idx.anotar_bitacora(p_id text) returns void language plpgsql security definer set search_path = public as
$$ begin
  perform apih_idx.contar_bitacora(-1, null, p_id);
  delete from apih_idx.bitacora where id = p_id;
  insert into apih_idx.bitacora
  select f.* from (select id, area, apih_idx.json_de(datos) j from public.registros where lista = 'APIH_Bitacora' and id = p_id offset 0) q
    cross join lateral apih_idx.fila_bitacora(q.id, q.area, q.j) f where q.j is not null;
  if not found then return; end if;
  perform apih_idx.heredar_bitacora(null, p_id);
  perform apih_idx.contar_bitacora(1, null, p_id);
end $$;

create or replace function apih_idx.al_escribir_bitacora() returns trigger language plpgsql security definer set search_path = public as
$$ begin
  if tg_op <> 'INSERT' and old.lista = 'APIH_Bitacora' then perform apih_idx.anotar_bitacora(old.id); end if;
  if tg_op <> 'DELETE' and new.lista = 'APIH_Bitacora' and (tg_op = 'INSERT' or (new.lista, new.id) is distinct from (old.lista, old.id) or new.datos <> old.datos or new.area is distinct from old.area) then
    perform apih_idx.anotar_bitacora(new.id);
  end if;
  return null;
end $$;

create or replace function apih_idx.iniciativa_en_bitacora() returns trigger language plpgsql security definer set search_path = public as
$$ declare v_id text := case when tg_op = 'DELETE' then old.id else new.id end;
begin
  if tg_op = 'UPDATE' and row(old.area, old.areas_f, old.titulo) is not distinct from row(new.area, new.areas_f, new.titulo) then return null; end if;
  perform apih_idx.contar_bitacora(-1, v_id, null);
  perform apih_idx.heredar_bitacora(v_id, null);
  perform apih_idx.contar_bitacora(1, v_id, null);
  return null;
end $$;

create or replace function apih_idx.vaciar_bitacora() returns trigger language plpgsql security definer set search_path = public as
$$ begin truncate apih_idx.bitacora, apih_idx.bitacora_n, apih_idx.bitacora_f; return null; end $$;

create or replace function apih_idx.reconstruir_bitacora() returns void language plpgsql security definer set search_path = public as
$$ begin
  lock table public.registros in share row exclusive mode;
  truncate apih_idx.bitacora, apih_idx.bitacora_n, apih_idx.bitacora_f;
  drop index if exists apih_idx.bitacora_toks_idx, apih_idx.bitacora_busca_idx, apih_idx.bitacora_busca_sm_idx;
  insert into apih_idx.bitacora
  select h.id, h.ini, h.area, h.toks, h.comun, h.con_ficha, i.id is not null, apih_idx.alcance_raro(h.ini, h.area, i.id, i.area), coalesce(i.areas_f, '{}'),
         h.tipo, h.tema, h.ts_f,
         apih_idx.busca_de(concat_ws(' ', h.completo, case when not apih_idx.alcance_raro(h.ini, h.area, i.id, i.area) then i.titulo end)),
         case when h.sin is distinct from h.completo then
           apih_idx.busca_de(concat_ws(' ', h.sin, case when not apih_idx.alcance_raro(h.ini, h.area, i.id, i.area) then i.titulo end)) end,
         h.clave
    from (select f.*, concat_ws(' ', q.j ->> 'texto', q.j ->> 'autor', q.j ->> 'tema') completo, concat_ws(' ', q.s ->> 'texto', q.s ->> 'autor', q.s ->> 'tema') sin
            from (select id, area, apih_idx.json_de(datos) j, apih_idx.registro_de(lista, datos, false) s from public.registros where lista = 'APIH_Bitacora' offset 0) q
           cross join lateral apih_idx.fila_bitacora(q.id, q.area, q.j) f where q.j is not null offset 0) h
    left join apih_idx.iniciativas i on i.id = h.ini;
  create index bitacora_toks_idx on apih_idx.bitacora using gin (toks);
  create index bitacora_busca_idx on apih_idx.bitacora using gin (busca);
  create index bitacora_busca_sm_idx on apih_idx.bitacora using gin ((coalesce(busca_sm, busca)));
  insert into apih_idx.bitacora_n select apih_idx.sin_fichas(toks), comun, hay_ini, areas_f, tipo, tema, count(*) from apih_idx.bitacora where not raro group by 1, 2, 3, 4, 5, 6;
  insert into apih_idx.bitacora_f select toks, con_ficha, hay_ini, areas_f, tipo, tema, count(*) from apih_idx.bitacora where not raro group by 1, 2, 3, 4, 5, 6;
  analyze apih_idx.bitacora; analyze apih_idx.bitacora_n; analyze apih_idx.bitacora_f;
end $$;

drop trigger if exists apih_idx_bitacora on public.registros;
create trigger apih_idx_bitacora after insert or update or delete on public.registros for each row execute function apih_idx.al_escribir_bitacora();
drop trigger if exists apih_idx_bitacora_vaciar on public.registros;
create trigger apih_idx_bitacora_vaciar after truncate on public.registros for each statement execute function apih_idx.vaciar_bitacora();
drop trigger if exists apih_idx_bitacora on apih_idx.iniciativas;
create trigger apih_idx_bitacora after insert or update or delete on apih_idx.iniciativas for each row execute function apih_idx.iniciativa_en_bitacora();

revoke all on all tables in schema apih_idx from public, anon, authenticated;
revoke all on all functions in schema apih_idx from public, anon, authenticated;
select apih_idx.reconstruir_bitacora();

-- ---- la lectura ---------------------------------------------------------------------------
create or replace function public.apih_lista_bitacora(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  s_area text; s_q text; s_ini text; s_tema text; s_tipos text[]; s_inis text[];
  lim int := least(200, greatest(1, coalesce(nullif(p_limite, 0), 60)));
  p public.perfiles; restr boolean; todo boolean; ve boolean; ptoks text[]; terms text[]; tsq tsquery;
  perm text := 'true'; perm_i text := 'true'; perm_n text := 'true'; conteos text := 'apih_idx.bitacora_n';
  base text[]; uni text[]; vuni text[]; unir text := 'apih_idx.bitacora h left join apih_idx.iniciativas i on i.id = h.ini and ';
  filas jsonb; n_filas int; ultima text; total bigint; temas jsonb;
begin
  if jsonb_typeof(f -> 'persona') = 'string' and f ->> 'persona' <> '' then
    raise exception 'APIH: la bitácora todavía no filtra por persona en el servidor' using errcode = '22023';
  end if;
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  if p.email is null then return '{"filas":[],"cursor":null,"total":0,"temas":[]}'::jsonb; end if;
  if jsonb_typeof(f -> 'inis') = 'array' then
    if jsonb_array_length(f -> 'inis') > 5000 or exists (select 1 from jsonb_array_elements(f -> 'inis') e where jsonb_typeof(e) <> 'string' or length(e #>> '{}') > 100) then
      raise exception 'APIH: filtro de iniciativas no válido' using errcode = '22023';
    end if;
    s_inis := array(select jsonb_array_elements_text(f -> 'inis'));
  end if;
  s_area := case when jsonb_typeof(f -> 'area') = 'string' and f ->> 'area' <> 'Todas' then f ->> 'area' else '' end;
  s_q := case when jsonb_typeof(f -> 'q') = 'string' then f ->> 'q' else '' end;
  s_ini := case when jsonb_typeof(f -> 'ini') = 'string' then f ->> 'ini' else '' end;
  s_tema := case when jsonb_typeof(f -> 'tema') = 'string' then f ->> 'tema' else '' end;
  s_tipos := case when jsonb_typeof(f -> 'tipos') = 'array' then array(select coalesce(x, 'null') from jsonb_array_elements_text(f -> 'tipos') x)
             else array['Cambio', 'Actualización', 'Riesgo', 'Comentario', 'Decisión'] end;

  restr := public.apih_restringido(p); todo := p.rol = 'admin' or (not restr and (p.app_rol = 'Responsable' or p.ve_todo));
  ve := p.rol = 'admin' or p.ve_montos; ptoks := public.apih_tok(p.proyectos);
  if restr then
    perm := '(h.toks && $1 or not h.con_ficha)'; perm_i := '(i.toks && $1 or not i.con_ficha)'; perm_n := perm; conteos := 'apih_idx.bitacora_f';
  elsif not todo then
    perm := '(h.comun or h.toks && $2)'; perm_i := '(i.comun or i.toks && $2)'; perm_n := '(h.comun or h.vis && $2)';
  end if;
  unir := unir || perm_i;
  -- filtros que están en los conteos (área, tipos, tema) y sobre las filas
  base := array[case when cardinality(s_tipos) = 1 then 'left(h.tipo, 100) = left($4[1], 100) and h.tipo = $4[1]' else 'h.tipo = any($4)' end];
  if s_tema <> '' then base := base || 'h.tema <> '''' and left(h.tema, 300) = left($5, 300) and h.tema = $5'::text; end if;
  uni := array[perm] || base;
  if s_area <> '' then uni := uni || '(not h.hay_ini or $3 = any(h.areas_f) or (h.raro and i.id is null))'::text; end if;
  if s_ini = '__gen' then uni := uni || 'h.ini = '''''::text; elsif s_ini <> '' then uni := uni || 'h.ini = $6'::text; end if;
  if s_inis is not null then uni := uni || '(h.ini = '''' or h.ini = any($7))'::text; end if;
  terms := (select coalesce(array_agg(w order by o), '{}') from (
              select w, min(o) o from unnest(apih_idx.en_orden(s_q)) with ordinality z(w, o) group by w order by min(o) limit 6) y);
  if cardinality(terms) > 0 then
    tsq := (select string_agg('''' || w || ''':*', ' & ') from unnest(terms) w)::tsquery;
    uni := uni || format('((not h.raro and %1$s @@ %2$L::tsquery) or (h.raro and (%1$s || apih_idx.busca_de(coalesce(i.titulo, ''''))) @@ %2$L::tsquery))',
                         case when ve then 'h.busca' else 'coalesce(h.busca_sm, h.busca)' end, tsq);
  end if;

  execute 'select count(*), coalesce(jsonb_agg(jsonb_build_object(''id'', q.id, ''clave'', q.clave) order by q.clave desc), ''[]'') from (select h.id, h.clave from ' || unir || ' where '
          || array_to_string(uni || case when coalesce(p_cursor, '') <> '' then array['h.clave < $8'] else '{}'::text[] end, ' and ') || ' order by h.clave desc limit ' || (lim + 1) || ') q'
    into n_filas, filas using ptoks, p.areas, s_area, s_tipos, s_tema, s_ini, s_inis, p_cursor;
  if n_filas > lim then filas := filas - lim; ultima := filas -> (lim - 1) ->> 'clave'; end if;
  -- el contenido se lee solo para las filas de la página
  select coalesce(jsonb_agg(jsonb_build_object('id', e.v ->> 'id', 'ini', nullif(j ->> 'ini', ''), 'tipo', coalesce(nullif(j -> 'tipo', 'null'), '""'),
           'tema', coalesce(nullif(j -> 'tema', 'null'), '""'), 'autor', coalesce(nullif(j -> 'autor', 'null'), '""'), 'ts', coalesce(nullif(j -> 'ts', 'null'), '""'),
           'texto', coalesce(nullif(j -> 'texto', 'null'), '""'), 'meta', j -> 'meta', 'inPres', (j -> 'inPres') is distinct from 'false'::jsonb) order by e.o), '[]')
    into filas
    from jsonb_array_elements(filas) with ordinality e(v, o)
    join public.registros r on r.lista = 'APIH_Bitacora' and r.id = e.v ->> 'id'
    cross join lateral (select apih_idx.registro_de(r.lista, r.datos, ve) j offset 0) z;

  -- total: desde los conteos si los filtros lo permiten (las «raras» se cuentan aparte)
  if cardinality(terms) > 0 then
    execute 'select count(*) from (select 1 from ' || unir || ' where ' || array_to_string(uni, ' and ') || ' limit 10001) q'
      into total using ptoks, p.areas, s_area, s_tipos, s_tema, s_ini, s_inis;
  elsif s_ini <> '' or s_inis is not null then
    execute 'select count(*) from ' || unir || ' where ' || array_to_string(uni, ' and ') into total using ptoks, p.areas, s_area, s_tipos, s_tema, s_ini, s_inis;
  else
    vuni := array[perm_n] || base;
    if s_area <> '' then vuni := vuni || '(not h.hay_ini or $3 = any(h.areas_f))'::text; end if;
    execute 'select coalesce((select sum(h.n) from ' || conteos || ' h where ' || array_to_string(vuni, ' and ') || '), 0)::bigint
                  + (select count(*) from ' || unir || ' where h.raro and ' || array_to_string(uni, ' and ') || ')'
      into total using ptoks, p.areas, s_area, s_tipos, s_tema;
  end if;

  -- temas de todo lo que la persona ve, sin filtros
  execute 'select coalesce(jsonb_agg(tema order by tema), ''[]'') from (select h.tema from ' || conteos || ' h where h.tema <> '''' and ' || perm_n || '
             union select h.tema from apih_idx.bitacora h where h.raro and h.tema <> '''' and ' || perm || ') q' into temas using ptoks, p.areas;

  return jsonb_build_object('filas', filas, 'cursor', ultima, 'temas', temas)
       || case when cardinality(terms) > 0 and total > 10000 then '{"total":10000,"totalMinimo":true}'::jsonb else jsonb_build_object('total', total) end;
end $$;
revoke all on function public.apih_lista_bitacora(jsonb, text, int) from public, anon, authenticated;
