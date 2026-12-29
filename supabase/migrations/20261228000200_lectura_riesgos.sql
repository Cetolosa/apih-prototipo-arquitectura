-- =====================================================================================
-- APIH Prototipo · Lectura por pantalla para un millón (2): apih_lista_riesgos. Sin exponer (igual que hitos).
-- Referencia: api/src/commands/listas.ts (riesgosDeReferencia) del Corporativo.
-- Cada fila lleva su alcance y lo que hereda de la iniciativa; los conteos se mantienen con las mismas filas.
-- =====================================================================================
drop function if exists apih_idx.fila_riesgo(text, text, jsonb);
drop table if exists apih_idx.riesgos, apih_idx.riesgos_n, apih_idx.riesgos_ini, apih_idx.riesgos_duenos;

create table apih_idx.riesgos (
  id        text collate "C" primary key,
  ini       text collate "C" not null,
  area      text,
  toks      text[] not null,       -- alcance propio (registros.area)
  comun     boolean not null,
  con_ficha boolean not null,
  -- heredado de la iniciativa (se actualiza al cambiarla)
  hay_ini   boolean not null default false,
  raro      boolean not null default false,   -- alcance distinto del de su iniciativa: la visibilidad de esta se revisa al leer
  sb        boolean not null default false,
  areas_f   text[] not null default '{}',
  es_prop   boolean,
  lider_n   text not null default '',
  busca     tsvector,
  d_desc    text not null,
  cat       text not null,
  prob      numeric not null,
  imp       numeric not null,
  mit       text not null,
  dueno     text collate "C" not null,
  estado    text not null,
  clave     text collate "C" not null    -- mayor exposición primero
);
create index riesgos_clave_idx on apih_idx.riesgos (clave);
create index riesgos_abiertos_idx on apih_idx.riesgos (clave) where estado <> 'Cerrado';
create index riesgos_ini_idx on apih_idx.riesgos (ini, clave);
create index riesgos_dueno_idx on apih_idx.riesgos (dueno, clave);
create index riesgos_lider_idx on apih_idx.riesgos (lider_n) where lider_n <> '';
create index riesgos_raro_idx on apih_idx.riesgos (clave) where raro;
create index riesgos_toks_idx on apih_idx.riesgos using gin (toks);
create index riesgos_busca_idx on apih_idx.riesgos using gin (busca);

-- conteos (solo filas no «raras»): grupos de la matriz y totales, suma por iniciativa y dueños
create table apih_idx.riesgos_n (
  vis text[] not null, comun boolean not null, hay_ini boolean not null, areas_f text[] not null, es_prop boolean not null,
  estado text not null, cat text not null, prob numeric not null, imp numeric not null, n bigint not null,
  primary key (vis, comun, hay_ini, areas_f, es_prop, estado, cat, prob, imp)
);
create table apih_idx.riesgos_ini (ini text collate "C" primary key, v numeric not null, n bigint not null);
create index riesgos_ini_v_idx on apih_idx.riesgos_ini (v desc, ini);
create table apih_idx.riesgos_duenos (vis text[] not null, comun boolean not null, dueno text collate "C" not null, n bigint not null, primary key (dueno, vis, comun));
alter table apih_idx.riesgos enable row level security;
alter table apih_idx.riesgos_n enable row level security;
alter table apih_idx.riesgos_ini enable row level security;
alter table apih_idx.riesgos_duenos enable row level security;

create or replace function apih_idx.num(t text) returns numeric language sql immutable as
$$ select case when t ~ '^\s*-?\d{1,9}(\.\d{1,6})?\s*$' then t::numeric else 0 end $$;

-- suma (+1) o resta (-1) de los conteos las filas de una iniciativa (p_id nulo) o una sola
create or replace function apih_idx.contar_riesgos(p_signo int, p_ini text, p_id text) returns void language plpgsql security definer set search_path = public as
$$ begin
  insert into apih_idx.riesgos_duenos as t
  select apih_idx.sin_fichas(h.toks), h.comun, h.dueno, p_signo * count(*) from apih_idx.riesgos h
   where (p_id is null and h.ini = p_ini or h.id = p_id) and h.dueno <> '' group by 1, 2, 3 order by 3, 1, 2
  on conflict (dueno, vis, comun) do update set n = t.n + excluded.n;
  insert into apih_idx.riesgos_n as t
  select apih_idx.sin_fichas(h.toks), h.comun, h.hay_ini, h.areas_f, coalesce(h.es_prop, false), h.estado, h.cat, h.prob, h.imp, p_signo * count(*)
    from apih_idx.riesgos h where (p_id is null and h.ini = p_ini or h.id = p_id) and not h.sb and not h.raro
   group by 1, 2, 3, 4, 5, 6, 7, 8, 9 order by 1, 2, 3, 4, 5, 6, 7, 8, 9
  on conflict (vis, comun, hay_ini, areas_f, es_prop, estado, cat, prob, imp) do update set n = t.n + excluded.n;
  insert into apih_idx.riesgos_ini as t
  select h.ini, p_signo * sum(h.prob * h.imp), p_signo * count(*) from apih_idx.riesgos h
   where (p_id is null and h.ini = p_ini or h.id = p_id) and h.ini <> '' and h.estado <> 'Cerrado' and not h.sb and not h.raro group by 1 order by 1
  on conflict (ini) do update set v = t.v + excluded.v, n = t.n + excluded.n;
  if p_signo < 0 then
    delete from apih_idx.riesgos_n t using apih_idx.riesgos h where (p_id is null and h.ini = p_ini or h.id = p_id) and t.n = 0
      and t.vis = apih_idx.sin_fichas(h.toks) and t.comun = h.comun and t.estado = h.estado and t.cat = h.cat and t.prob = h.prob and t.imp = h.imp;
    delete from apih_idx.riesgos_duenos t using apih_idx.riesgos h where (p_id is null and h.ini = p_ini or h.id = p_id) and t.n = 0 and t.dueno = h.dueno;
    delete from apih_idx.riesgos_ini t using apih_idx.riesgos h where (p_id is null and h.ini = p_ini or h.id = p_id) and t.n = 0 and t.ini = h.ini;
  end if;
end $$;

-- ¿la fila tiene un alcance distinto del que le corresponde por su iniciativa? Las demás de una misma iniciativa se ven igual.
create or replace function apih_idx.alcance_raro(p_ini text, p_area text, p_i text, p_i_area text) returns boolean language sql immutable as
$$ select case when p_i is not null then p_area is distinct from p_i_area when p_ini <> '' then p_area is distinct from '@__huerfano' else p_area is not null end $$;

-- copia en las filas lo que heredan de su iniciativa
create or replace function apih_idx.heredar_riesgos(p_ini text, p_id text) returns void language plpgsql security definer set search_path = public as
$$ begin
  update apih_idx.riesgos h set
    hay_ini = i.id is not null, raro = apih_idx.alcance_raro(h.ini, h.area, i.id, i.area), sb = coalesce(i.estado = 'Stand By', false),
    areas_f = coalesce(i.areas_f, '{}'), es_prop = i.es_prop, lider_n = coalesce(lower(btrim(i.lider)), ''),
    -- en las «raras» el título se busca al leer, solo si la persona ve la iniciativa
    busca = apih_idx.busca_de(concat_ws(' ', h.d_desc, h.id, h.dueno, case when not apih_idx.alcance_raro(h.ini, h.area, i.id, i.area) then i.titulo end))
   from apih_idx.riesgos x left join apih_idx.iniciativas i on i.id = x.ini
   where h.id = x.id and (p_id is null and x.ini = p_ini or x.id = p_id);
end $$;

create or replace function apih_idx.fila_riesgo(p_id text, p_area text, j jsonb) returns apih_idx.riesgos language sql immutable as
$$ select row(p_id, coalesce(j ->> 'ini', ''), p_area, t,
              (not exists (select 1 from unnest(t) x where x not like '@%') or 'Transversal' = any(t)) and not '@__huerfano' = any(t),
              exists (select 1 from unnest(t) x where x like '@%'),
              false, false, false, '{}', null, '', null,
              coalesce(j ->> 'desc', ''), coalesce(j ->> 'cat', ''), a.prob, a.imp, coalesce(j ->> 'mit', ''), coalesce(j ->> 'dueno', ''), coalesce(j ->> 'estado', ''),
              trim_scale(200000 - a.prob * a.imp)::text || '|' || p_id)::apih_idx.riesgos
     from (select public.apih_areas(p_area) t, apih_idx.num(j ->> 'prob') prob, apih_idx.num(j ->> 'imp') imp) a $$;

create or replace function apih_idx.anotar_riesgo(p_id text) returns void language plpgsql security definer set search_path = public as
$$ declare f apih_idx.riesgos; r record;
begin
  perform apih_idx.contar_riesgos(-1, null, p_id);
  delete from apih_idx.riesgos where id = p_id;
  select area, apih_idx.json_de(datos) j into r from public.registros where lista = 'APIH_Riesgos' and id = p_id;
  if r.j is null then return; end if;
  f := apih_idx.fila_riesgo(p_id, r.area, r.j);
  insert into apih_idx.riesgos select (f).*;
  perform apih_idx.heredar_riesgos(null, p_id);
  perform apih_idx.contar_riesgos(1, null, p_id);
end $$;

create or replace function apih_idx.al_escribir_riesgo() returns trigger language plpgsql security definer set search_path = public as
$$ begin
  if tg_op <> 'INSERT' and old.lista = 'APIH_Riesgos' then perform apih_idx.anotar_riesgo(old.id); end if;
  if tg_op <> 'DELETE' and new.lista = 'APIH_Riesgos' and (tg_op = 'INSERT' or (new.lista, new.id) is distinct from (old.lista, old.id) or new.datos <> old.datos or new.area is distinct from old.area) then
    perform apih_idx.anotar_riesgo(new.id);
  end if;
  return null;
end $$;

create or replace function apih_idx.iniciativa_en_riesgos() returns trigger language plpgsql security definer set search_path = public as
$$ declare v_id text := case when tg_op = 'DELETE' then old.id else new.id end;
begin
  if tg_op = 'UPDATE' and row(old.area, old.areas_f, old.es_prop, old.estado = 'Stand By', old.lider, old.titulo)
      is not distinct from row(new.area, new.areas_f, new.es_prop, new.estado = 'Stand By', new.lider, new.titulo) then return null; end if;
  perform apih_idx.contar_riesgos(-1, v_id, null);
  perform apih_idx.heredar_riesgos(v_id, null);
  perform apih_idx.contar_riesgos(1, v_id, null);
  return null;
end $$;

create or replace function apih_idx.vaciar_riesgos() returns trigger language plpgsql security definer set search_path = public as
$$ begin truncate apih_idx.riesgos, apih_idx.riesgos_n, apih_idx.riesgos_ini, apih_idx.riesgos_duenos; return null; end $$;

create or replace function apih_idx.reconstruir_riesgos() returns void language plpgsql security definer set search_path = public as
$$ begin
  lock table public.registros in share row exclusive mode;
  truncate apih_idx.riesgos, apih_idx.riesgos_n, apih_idx.riesgos_ini, apih_idx.riesgos_duenos;
  drop index if exists apih_idx.riesgos_toks_idx, apih_idx.riesgos_busca_idx;
  insert into apih_idx.riesgos
  select h.id, h.ini, h.area, h.toks, h.comun, h.con_ficha, i.id is not null, apih_idx.alcance_raro(h.ini, h.area, i.id, i.area), coalesce(i.estado = 'Stand By', false),
         coalesce(i.areas_f, '{}'), i.es_prop, coalesce(lower(btrim(i.lider)), ''),
         apih_idx.busca_de(concat_ws(' ', h.d_desc, h.id, h.dueno, case when not apih_idx.alcance_raro(h.ini, h.area, i.id, i.area) then i.titulo end)),
         h.d_desc, h.cat, h.prob, h.imp, h.mit, h.dueno, h.estado, h.clave
    from (select f.* from (select id, area, apih_idx.json_de(datos) j from public.registros where lista = 'APIH_Riesgos' offset 0) q
           cross join lateral apih_idx.fila_riesgo(q.id, q.area, q.j) f where q.j is not null offset 0) h
    left join apih_idx.iniciativas i on i.id = h.ini;
  create index riesgos_toks_idx on apih_idx.riesgos using gin (toks);
  create index riesgos_busca_idx on apih_idx.riesgos using gin (busca);
  insert into apih_idx.riesgos_duenos select apih_idx.sin_fichas(toks), comun, dueno, count(*) from apih_idx.riesgos where dueno <> '' group by 1, 2, 3;
  insert into apih_idx.riesgos_n select apih_idx.sin_fichas(toks), comun, hay_ini, areas_f, coalesce(es_prop, false), estado, cat, prob, imp, count(*)
    from apih_idx.riesgos where not sb and not raro group by 1, 2, 3, 4, 5, 6, 7, 8, 9;
  insert into apih_idx.riesgos_ini select ini, sum(prob * imp), count(*) from apih_idx.riesgos where ini <> '' and estado <> 'Cerrado' and not sb and not raro group by 1;
  analyze apih_idx.riesgos; analyze apih_idx.riesgos_n; analyze apih_idx.riesgos_ini; analyze apih_idx.riesgos_duenos;
end $$;

drop trigger if exists apih_idx_riesgos on public.registros;
create trigger apih_idx_riesgos after insert or update or delete on public.registros for each row execute function apih_idx.al_escribir_riesgo();
drop trigger if exists apih_idx_riesgos_vaciar on public.registros;
create trigger apih_idx_riesgos_vaciar after truncate on public.registros for each statement execute function apih_idx.vaciar_riesgos();
drop trigger if exists apih_idx_riesgos on apih_idx.iniciativas;
create trigger apih_idx_riesgos after insert or update or delete on apih_idx.iniciativas for each row execute function apih_idx.iniciativa_en_riesgos();

revoke all on all tables in schema apih_idx from public, anon, authenticated;
revoke all on all functions in schema apih_idx from public, anon, authenticated;
select apih_idx.reconstruir_riesgos();

-- ---- la lectura ---------------------------------------------------------------------------
create or replace function public.apih_lista_riesgos(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  s_area text; s_tipo text; s_persona text; s_q text; s_ini text; s_estado text; s_cat text; s_dueno text; s_nivel text; s_prob numeric; s_imp numeric; abiertos boolean;
  lim int := least(200, greatest(1, coalesce(nullif(p_limite, 0), 100)));
  p public.perfiles; restr boolean; todo boolean; ptoks text[]; terms text[]; tsq tsquery;
  cfg jsonb; org numeric; propios jsonb := '{}'; u text; nivel text; resumen boolean;
  perm text := 'true'; perm_i text := 'true'; uni text[]; tab text[]; vuni text[]; gsql text; total_sql text; q_t text;
  filas jsonb; n_filas int; ultima text; totales jsonb; matriz jsonb; cats jsonb; total bigint; por_ini jsonb; duenos jsonb;
  unir text := 'apih_idx.riesgos h left join apih_idx.iniciativas i on i.id = h.ini and ';
begin
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  if p.email is null then
    return '{"filas":[],"cursor":null,"total":0,"totales":{"abiertos":0,"cerrados":0,"criticos":0,"altos":0,"medios":0,"bajos":0,"exposicion":0,"mitigacion":0},"matriz":[],"porCategoria":[],"porIniciativa":[],"duenos":[]}'::jsonb;
  end if;
  s_area := case when jsonb_typeof(f -> 'area') = 'string' and f ->> 'area' <> 'Todas' then f ->> 'area' else '' end;
  s_tipo := case when jsonb_typeof(f -> 'tipo') = 'string' then f ->> 'tipo' else '' end;
  s_persona := case when jsonb_typeof(f -> 'persona') = 'string' then f ->> 'persona' else '' end;
  s_q := case when jsonb_typeof(f -> 'q') = 'string' then f ->> 'q' else '' end;
  s_ini := case when jsonb_typeof(f -> 'ini') = 'string' then f ->> 'ini' else '' end;
  s_estado := case when jsonb_typeof(f -> 'estado') = 'string' then f ->> 'estado' else '' end;
  s_cat := case when jsonb_typeof(f -> 'cat') = 'string' then f ->> 'cat' else '' end;
  s_dueno := case when jsonb_typeof(f -> 'dueno') = 'string' then f ->> 'dueno' else '' end;
  s_nivel := case when jsonb_typeof(f -> 'nivel') = 'string' then f ->> 'nivel' else '' end;
  s_prob := trunc(apih_idx.num(f ->> 'prob')); s_imp := trunc(apih_idx.num(f ->> 'imp'));
  abiertos := f -> 'ocultarCerrados' is distinct from 'false'::jsonb;

  cfg := public.apih_cfg(); org := public.apih_cfg_num('umbralCritico');
  if coalesce(cfg #>> '{fijos,umbralCritico}', '') in ('', '0', 'false') then   -- umbral propio de quien lidera
    select coalesce(jsonb_object_agg(z.lider, z.v), '{}') into propios from (
      select distinct on (lower(btrim(pe.nombre))) lower(btrim(pe.nombre)) lider, apih_idx.json_de(r.datos) #> '{v,cfg,umbralCritico}' v
        from public.perfiles pe left join public.registros r on r.lista = 'APIH_Config' and r.id = 'cfgU:' || pe.email
       where btrim(coalesce(pe.nombre, '')) <> '' order by lower(btrim(pe.nombre)), pe.email) z
     where jsonb_typeof(z.v) = 'number' and (z.v #>> '{}')::numeric <> org;
  end if;

  restr := public.apih_restringido(p); todo := p.rol = 'admin' or (not restr and (p.app_rol = 'Responsable' or p.ve_todo));
  ptoks := public.apih_tok(p.proyectos);
  if restr then perm := '(h.toks && $1 or not h.con_ficha)'; perm_i := '(i.toks && $1 or not i.con_ficha)';
  elsif not todo then perm := '(h.comun or h.toks && $2)'; perm_i := '(i.comun or i.toks && $2)'; end if;
  unir := unir || perm_i;
  -- el universo de la pantalla: lo visible y los filtros globales (los de la iniciativa solo si la persona la ve)
  uni := array[perm, '(not h.sb or (h.raro and i.id is null))'];
  if s_area <> '' then uni := uni || '(not h.hay_ini or $3 = any(h.areas_f) or (h.raro and i.id is null))'::text; end if;
  if s_tipo in ('prj', 'prop') then uni := uni || format('(not h.hay_ini or h.es_prop = %L::boolean or (h.raro and i.id is null))', s_tipo = 'prop'); end if;
  if s_persona <> '' then
    uni := uni || $c$h.id in (select id from apih_idx.riesgos where dueno = $4
        union all select x.id from apih_idx.iniciativas y join apih_idx.riesgos x on x.ini = y.id and x.dueno = '' where y.lider_k = left($4, 300) and y.lider = $4) and (h.dueno <> '' or i.id is not null)$c$::text;
  end if;
  u := case when propios = '{}'::jsonb then '$5' else 'coalesce(case when i.id is not null then ($6 ->> h.lider_n)::numeric end, $5)' end;
  nivel := format('case when h.prob * h.imp >= %s then ''Crítico'' when h.prob * h.imp >= 10 then ''Alto'' when h.prob * h.imp >= 5 then ''Medio'' else ''Bajo'' end', u);

  tab := uni;
  if abiertos then tab := tab || 'h.estado <> ''Cerrado'''::text; end if;
  if s_ini <> '' then tab := tab || 'h.ini = $7'::text; end if;
  if s_estado <> '' then tab := tab || 'h.estado = $8'::text; end if;
  if s_cat <> '' then tab := tab || 'h.cat = $9'::text; end if;
  if s_dueno <> '' then tab := tab || 'h.dueno = $10'::text; end if;
  if s_nivel <> '' then tab := tab || (nivel || ' = $11'); end if;
  if s_prob <> 0 or s_imp <> 0 then   -- la celda de la matriz es un tramo de la clave de orden
    tab := tab || format('h.prob = %L and h.imp = %L and h.clave >= %L and h.clave < %L', s_prob, s_imp,
                         trim_scale(200000 - s_prob * s_imp)::text || '|', trim_scale(200000 - s_prob * s_imp)::text || '}');
  end if;
  terms := (select coalesce(array_agg(w order by o), '{}') from (
              select w, min(o) o from unnest(apih_idx.en_orden(s_q)) with ordinality z(w, o) group by w order by min(o) limit 6) y);
  if cardinality(terms) > 0 then
    tsq := (select string_agg('''' || w || ''':*', ' & ') from unnest(terms) w)::tsquery;
    q_t := format('((not h.raro and h.busca @@ %L::tsquery) or (h.raro and (h.busca || apih_idx.busca_de(coalesce(i.titulo, ''''))) @@ %L::tsquery))', tsq, tsq);
    tab := tab || q_t;
  end if;

  execute 'select count(*), coalesce(jsonb_agg(jsonb_build_object(''id'', q.id, ''ini'', q.ini, ''iniTitulo'', q.titulo, ''desc'', q.d_desc, ''cat'', q.cat, ''prob'', q.prob, ''imp'', q.imp,
             ''mit'', q.mit, ''dueno'', q.dueno, ''estado'', q.estado, ''expo'', q.prob * q.imp,
             ''nivel'', case when q.prob * q.imp >= q.u then ''Crítico'' when q.prob * q.imp >= 10 then ''Alto'' when q.prob * q.imp >= 5 then ''Medio'' else ''Bajo'' end,
             ''critico'', q.estado <> ''Cerrado'' and q.prob * q.imp >= q.u, ''clave'', q.clave) order by q.clave), ''[]'')
           from (select h.*, i.titulo, ' || u || ' u from ' || unir || ' where '
          || array_to_string(tab || case when coalesce(p_cursor, '') <> '' then array['h.clave > $12'] else '{}'::text[] end, ' and ') || ' order by h.clave limit ' || (lim + 1) || ') q'
    into n_filas, filas using ptoks, p.areas, s_area, s_persona, org, propios, s_ini, s_estado, s_cat, s_dueno, s_nivel, p_cursor, todo;
  if n_filas > lim then filas := filas - lim; ultima := filas -> (lim - 1) ->> 'clave'; end if;
  select coalesce(jsonb_agg(e - 'clave' order by o), '[]') into filas from jsonb_array_elements(filas) with ordinality x(e, o);

  -- grupos (estado, categoría, celda, umbral) de todo el universo: desde los conteos si se puede
  resumen := s_persona = '' and not restr;
  if resumen then
    vuni := array[case when todo then 'true' else '(h.comun or h.vis && $2)' end];
    if s_area <> '' then vuni := vuni || '(not h.hay_ini or $3 = any(h.areas_f))'::text; end if;
    if s_tipo in ('prj', 'prop') then vuni := vuni || format('(not h.hay_ini or h.es_prop = %L::boolean)', s_tipo = 'prop'); end if;
    gsql := 'select h.estado, h.cat, h.prob, h.imp, $5::numeric u, h.n from apih_idx.riesgos_n h where ' || array_to_string(vuni, ' and ')
         || ' union all select h.estado, h.cat, h.prob, h.imp, ' || u || ', 1 from ' || unir || ' where h.raro and ' || array_to_string(uni, ' and ');
    if propios <> '{}'::jsonb then   -- corrige las iniciativas con umbral propio
      gsql := gsql || ' union all select h.estado, h.cat, h.prob, h.imp, z.u, z.n from ' || unir
           || ' cross join lateral (values (($6 ->> h.lider_n)::numeric, 1), ($5::numeric, -1)) z(u, n) where h.lider_n <> '''' and h.lider_n in (select jsonb_object_keys($6)) and not h.raro and '
           || array_to_string(uni, ' and ');
    end if;
  else
    gsql := 'select h.estado, h.cat, h.prob, h.imp, ' || u || ' u, 1 n from ' || unir || ' where ' || array_to_string(uni, ' and ');
  end if;
  execute 'with g as materialized (select estado, cat, prob, imp, u, sum(n)::bigint n from (' || gsql || ') z group by 1, 2, 3, 4, 5 having sum(n) <> 0),
    gn as (select g.*, prob * imp e, case when prob * imp >= u then ''Crítico'' when prob * imp >= 10 then ''Alto'' when prob * imp >= 5 then ''Medio'' else ''Bajo'' end nivel from g)
    select jsonb_build_object(
      ''abiertos'', coalesce(sum(n) filter (where estado <> ''Cerrado''), 0), ''cerrados'', coalesce(sum(n) filter (where estado = ''Cerrado''), 0),
      ''criticos'', coalesce(sum(n) filter (where estado <> ''Cerrado'' and nivel = ''Crítico''), 0), ''altos'', coalesce(sum(n) filter (where estado <> ''Cerrado'' and nivel = ''Alto''), 0),
      ''medios'', coalesce(sum(n) filter (where estado <> ''Cerrado'' and nivel = ''Medio''), 0), ''bajos'', coalesce(sum(n) filter (where estado <> ''Cerrado'' and nivel = ''Bajo''), 0),
      ''exposicion'', coalesce(sum(e * n) filter (where estado <> ''Cerrado''), 0), ''mitigacion'', coalesce(sum(n) filter (where estado = ''En mitigación''), 0)),
      (select coalesce(jsonb_agg(jsonb_build_object(''prob'', prob, ''imp'', imp, ''n'', n) order by prob, imp), ''[]'') from (select prob, imp, sum(n) n from gn where estado <> ''Cerrado'' group by 1, 2) m),
      (select coalesce(jsonb_agg(jsonb_build_object(''cat'', cat, ''n'', n) order by cat collate "C"), ''[]'') from (select cat, sum(n) n from gn where estado <> ''Cerrado'' and cat <> '''' group by 1) c),
      coalesce(sum(n) filter (where (not $14 or estado <> ''Cerrado'') and ($8 = '''' or estado = $8) and ($9 = '''' or cat = $9) and ($11 = '''' or nivel = $11)
                               and (($15 = 0 and $16 = 0) or (prob = $15 and imp = $16))), 0)
    from gn'
    into totales, matriz, cats, total using ptoks, p.areas, s_area, s_persona, org, propios, s_ini, s_estado, s_cat, s_dueno, s_nivel, p_cursor, todo, abiertos, s_prob, s_imp;
  -- el total de la tabla sale de los grupos salvo que haya filtros que no están en ellos
  if cardinality(terms) > 0 or s_ini <> '' or s_dueno <> '' then
    total_sql := 'select count(*) from (select 1 from ' || unir || ' where ' || array_to_string(tab, ' and ') || case when cardinality(terms) > 0 then ' limit 10001' else '' end || ') q';
    execute total_sql into total using ptoks, p.areas, s_area, s_persona, org, propios, s_ini, s_estado, s_cat, s_dueno, s_nivel, p_cursor, todo;
  end if;

  -- las seis iniciativas con más exposición abierta
  if resumen then
    vuni := array[case when todo then 'true' else '(i.comun or i.toks && $2)' end, 'coalesce(i.estado, '''') <> ''Stand By'''];
    if s_area <> '' then vuni := vuni || '(i.id is null or $3 = any(i.areas_f))'::text; end if;
    if s_tipo in ('prj', 'prop') then vuni := vuni || format('(i.id is null or i.es_prop = %L::boolean)', s_tipo = 'prop'); end if;
    -- las filas normales de una iniciativa se ven si ella se ve (las de una inexistente, solo quien ve todo)
    q_t := 'select t.ini, t.v from apih_idx.riesgos_ini t left join apih_idx.iniciativas i on i.id = t.ini where '
         || case when todo then '' else 'i.id is not null and ' end || array_to_string(vuni, ' and ');
    -- una iniciativa con filas «raras» se suma entera aparte, para que el corte de las seis no pierda una parte
    gsql := 'select ini, v from (' || q_t || ' and t.ini not in (select x.ini from apih_idx.riesgos x where x.raro) order by t.v desc, t.ini limit 6) a
         union all ' || q_t || ' and t.ini in (select x.ini from apih_idx.riesgos x where x.raro)
         union all select h.ini, sum(h.prob * h.imp) from ' || unir || ' where h.raro and h.ini <> '''' and h.estado <> ''Cerrado'' and ' || array_to_string(uni, ' and ') || ' group by h.ini';
  else
    gsql := 'select h.ini, h.prob * h.imp v from ' || unir || ' where h.ini <> '''' and h.estado <> ''Cerrado'' and ' || array_to_string(uni, ' and ');
  end if;
  execute 'select coalesce(jsonb_agg(jsonb_build_object(''ini'', z.ini, ''titulo'', i.titulo, ''v'', z.v) order by z.v desc, z.ini), ''[]'')
             from (select ini, sum(v) v from (' || gsql || ') y group by ini order by sum(v) desc, ini limit 6) z
             left join apih_idx.iniciativas i on i.id = z.ini and ' || perm_i
    into por_ini using ptoks, p.areas, s_area, s_persona, org, propios, s_ini, s_estado, s_cat, s_dueno, s_nivel, p_cursor, todo;

  if restr then
    execute 'select coalesce(jsonb_agg(d order by d), ''[]'') from (select distinct h.dueno d from apih_idx.riesgos h where h.dueno <> '''' and ' || perm || ') q' into duenos using ptoks;
  else
    execute 'select coalesce(jsonb_agg(d order by d), ''[]'') from (select distinct h.dueno d from apih_idx.riesgos_duenos h where ' || case when todo then 'true' else '(h.comun or h.vis && $2)' end || ') q'
      into duenos using ptoks, p.areas;
  end if;

  return jsonb_build_object('filas', filas, 'cursor', ultima, 'totales', totales, 'matriz', matriz, 'porCategoria', cats, 'porIniciativa', por_ini, 'duenos', duenos)
       || case when cardinality(terms) > 0 and total > 10000 then '{"total":10000,"totalMinimo":true}'::jsonb else jsonb_build_object('total', total) end;
end $$;
revoke all on function public.apih_lista_riesgos(jsonb, text, int) from public, anon, authenticated;
