-- =====================================================================================
-- APIH Prototipo · Lectura por pantalla para un millón de registros (1): apih_lista_hitos.
-- Misma semántica que la implementación de referencia del Corporativo (api/src/commands/listas.ts).
-- Columnas tipadas e índices en un esquema privado (apih_idx), mantenidos por disparador sobre registros.
-- La función NO se concede a authenticated todavía: la pantalla no la usa hasta que la base real tenga estas migraciones.
-- =====================================================================================

create schema if not exists apih_idx;
revoke all on schema apih_idx from public, anon, authenticated;

-- Todo lo de apih_idx es derivado de registros: al repetir la migración se recrea y se vuelve a cargar.
drop function if exists apih_idx.fila_iniciativa(text, text, text, jsonb);
drop function if exists apih_idx.fila_hito(text, text, jsonb);
drop table if exists apih_idx.hitos, apih_idx.iniciativas, apih_idx.hitos_resumen;
do $$ declare r text; begin   -- las cargas de las migraciones siguientes: cada una vuelve a crear la suya (aquí no se ejecuta una versión anterior)
  for r in select proname::text from pg_proc where pronamespace = to_regnamespace('apih_idx') and proname like 'reconstruir\_%' loop execute format('drop function apih_idx.%I()', r); end loop;
end $$;

-- Iniciativas (proyectos y propuestas): lo que filtra y autoriza
create table apih_idx.iniciativas (
  id        text collate "C" primary key,
  area      text,                       -- alcance guardado en registros.area
  toks      text[] not null,            -- apih_areas(area)
  comun     boolean not null,           -- sin área propia o Transversal
  con_ficha boolean not null,           -- tiene «@id»
  areas_f   text[] not null,            -- áreas del contenido (filtro global por área)
  es_prop   boolean not null,
  estado    text,
  lider     text,
  lider_k   text not null,              -- primeros 300 caracteres (índice)
  titulo    text
);
create index iniciativas_lider_idx on apih_idx.iniciativas (lider_k);
create index iniciativas_toks_idx on apih_idx.iniciativas using gin (toks);
create index iniciativas_sinficha_idx on apih_idx.iniciativas (id) where not con_ficha;

create table apih_idx.hitos (
  id         text collate "C" primary key,
  ini        text collate "C" not null,
  area       text,
  nombre     jsonb,
  cat        text not null,
  cat_k      text collate "C" not null,
  fase       jsonb,
  fecha      jsonb,
  fecha_t    text collate "C" not null,
  fecha_real jsonb,
  resp       jsonb,
  resp_t     text,
  resp_k     text collate "C" not null,
  completado boolean not null,
  clave      text collate "C" not null,   -- orden y cursor: pendientes por fecha, luego completados
  busca      tsvector                     -- palabras del nombre del hito y del título de su iniciativa
);
create index hitos_clave_idx on apih_idx.hitos (clave);
create index hitos_ini_idx on apih_idx.hitos (ini, clave);
create index hitos_resp_idx on apih_idx.hitos (resp_k, clave);
create index hitos_cat_idx on apih_idx.hitos (cat_k, clave);
create index hitos_busca_idx on apih_idx.hitos using gin (busca);

-- Conteos mantenidos: totales y semanas sin recorrer los hitos. Excluye iniciativas en Stand By o canceladas.
create table apih_idx.hitos_resumen (
  toks       text[] not null,
  comun      boolean not null,
  areas_f    text[] not null,
  es_prop    boolean not null,
  dif        text not null,              -- alcance propio del hito cuando no es el de su iniciativa ('' = el mismo)
  cat_k      text collate "C" not null,
  completado boolean not null,
  fecha_t    text collate "C" not null,
  n          bigint not null,
  primary key (toks, comun, areas_f, es_prop, dif, cat_k, completado, fecha_t)
);
alter table apih_idx.iniciativas enable row level security;
alter table apih_idx.hitos enable row level security;
alter table apih_idx.hitos_resumen enable row level security;

create or replace function apih_idx.en_orden(t text) returns text[] language sql immutable as
$$ select coalesce(array(select left(p, 60) from unnest(string_to_array(translate(lower(coalesce(t, '')), E'.,;:!?¡¿()[]{}<>"''«»“”‘’/\\|+=*%$#@&^~-_—–·…`\t\n\r\u00a0', repeat(' ', 60)), ' ')) with ordinality u(p, o)
                        where p <> '' order by o), '{}') $$;
create or replace function apih_idx.palabras_de(t text) returns text[] language sql immutable as
$$ select coalesce(array(select distinct p collate "C" from unnest(apih_idx.en_orden(t)) p), '{}') $$;

create or replace function apih_idx.busca_de(t text) returns tsvector language sql immutable as
$$ select array_to_tsvector(apih_idx.palabras_de(t)) $$;

create or replace function apih_idx.sin_fichas(t text[]) returns text[] language sql immutable as
$$ select coalesce(array(select x from unnest(t) x where x not like '@%' order by x collate "C"), '{}') $$;

create or replace function apih_idx.json_de(p_datos text) returns jsonb language plpgsql immutable as
$$ declare j jsonb; begin
  if substr(p_datos, 4, 1) <> '{' then return null; end if;
  j := substr(p_datos, 4)::jsonb; return j;
exception when others then return null; end $$;

create or replace function apih_idx.fila_iniciativa(p_id text, p_lista text, p_area text, j jsonb) returns apih_idx.iniciativas language sql immutable as
$$ select row(p_id, p_area, t, not exists (select 1 from unnest(t) x where x not like '@%') or 'Transversal' = any(t),
              exists (select 1 from unnest(t) x where x like '@%'),
              coalesce(array(select btrim(x, E' \t\n\r') from unnest(string_to_array(j ->> 'area', ',')) x), '{}'),
              p_lista = 'APIH_Propuestas' or coalesce(j ->> 'tipo', '') = 'Propuesta',
              j ->> 'estado', j ->> 'lider', left(coalesce(j ->> 'lider', ''), 300), j ->> 'titulo')::apih_idx.iniciativas
     from (select public.apih_areas(p_area) t) a $$;

create or replace function apih_idx.fila_hito(p_id text, p_area text, j jsonb) returns apih_idx.hitos language sql immutable as
$$ select row(p_id, coalesce(j ->> 'ini', ''), p_area, nullif(j -> 'nombre', 'null'), coalesce(j ->> 'cat', ''), left(coalesce(j ->> 'cat', ''), 300),
              nullif(j -> 'fase', 'null'), nullif(j -> 'fecha', 'null'), left(coalesce(j ->> 'fecha', ''), 40), nullif(j -> 'fechaReal', 'null'),
              nullif(j -> 'resp', 'null'), j ->> 'resp', left(coalesce(j ->> 'resp', ''), 300), coalesce(j ->> 'completado', '') = 'true',
              (case when coalesce(j ->> 'completado', '') = 'true' then '9|' else '0|' end) || left(coalesce(j ->> 'fecha', ''), 40) || '|' || p_id, null)::apih_idx.hitos $$;

-- suma o resta del resumen los hitos de una iniciativa (p_hito nulo) o uno solo
create or replace function apih_idx.contar(p_signo int, p_ini text, p_hito text) returns void language plpgsql security definer set search_path = public as
$$ begin
  insert into apih_idx.hitos_resumen as r
  select apih_idx.sin_fichas(i.toks), i.comun, i.areas_f, i.es_prop, case when h.area is not distinct from i.area then '' else coalesce(h.area, '-') end, h.cat_k, h.completado, h.fecha_t, p_signo * count(*)
    from apih_idx.hitos h join apih_idx.iniciativas i on i.id = h.ini
   where (p_hito is null and h.ini = p_ini or h.id = p_hito) and coalesce(i.estado, '') not in ('Stand By', 'Cancelado')
   group by 1, 2, 3, 4, 5, 6, 7, 8
   order by 1, 2, 3, 4, 5, 6, 7, 8          -- mismo orden de bloqueo en todas las transacciones
  on conflict (toks, comun, areas_f, es_prop, dif, cat_k, completado, fecha_t) do update set n = r.n + excluded.n;
  if p_signo < 0 then
    delete from apih_idx.hitos_resumen r using apih_idx.hitos h, apih_idx.iniciativas i
     where r.n = 0 and i.id = h.ini and (p_hito is null and h.ini = p_ini or h.id = p_hito)
       and r.toks = apih_idx.sin_fichas(i.toks) and r.comun = i.comun and r.areas_f = i.areas_f and r.es_prop = i.es_prop
       and r.dif = case when h.area is not distinct from i.area then '' else coalesce(h.area, '-') end
       and r.cat_k = h.cat_k and r.completado = h.completado and r.fecha_t = h.fecha_t;
  end if;
end $$;

create or replace function apih_idx.anotar_hito(p_id text) returns void language plpgsql security definer set search_path = public as
$$ declare f apih_idx.hitos; r record;
begin
  perform apih_idx.contar(-1, null, p_id);
  delete from apih_idx.hitos where id = p_id;
  select area, apih_idx.json_de(datos) j into r from public.registros where lista = 'APIH_Hitos' and id = p_id;
  if r.j is null then return; end if;
  f := apih_idx.fila_hito(p_id, r.area, r.j);
  f.busca := apih_idx.busca_de(coalesce(r.j ->> 'nombre', '') || ' ' || coalesce((select titulo from apih_idx.iniciativas where id = f.ini), ''));
  insert into apih_idx.hitos select (f).*;
  perform apih_idx.contar(1, null, p_id);
end $$;

-- Una iniciativa puede existir como propuesta y como proyecto: manda la propuesta (como en la referencia)
create or replace function apih_idx.anotar_iniciativa(p_id text) returns void language plpgsql security definer set search_path = public as
$$ declare v apih_idx.iniciativas; f apih_idx.iniciativas; r record; cambia boolean;
begin
  select * into v from apih_idx.iniciativas where id = p_id;
  for r in select lista, area, apih_idx.json_de(datos) j from public.registros where lista in ('APIH_Propuestas', 'APIH_Proyectos') and id = p_id order by lista collate "C" loop
    if r.j is not null then f := apih_idx.fila_iniciativa(p_id, r.lista, r.area, r.j); exit; end if;
  end loop;
  -- los conteos dependen del alcance, las áreas, el tipo y si está en Stand By o cancelada: solo entonces se recalculan sus hitos
  cambia := v.id is null or f.id is null or row(v.area, v.areas_f, v.es_prop, coalesce(v.estado, '') in ('Stand By', 'Cancelado'))
            is distinct from row(f.area, f.areas_f, f.es_prop, coalesce(f.estado, '') in ('Stand By', 'Cancelado'));
  if cambia then perform apih_idx.contar(-1, p_id, null); end if;
  if f.id is null then delete from apih_idx.iniciativas where id = p_id;
  else
    insert into apih_idx.iniciativas select (f).* on conflict (id) do update set area = excluded.area, toks = excluded.toks, comun = excluded.comun,
      con_ficha = excluded.con_ficha, areas_f = excluded.areas_f, es_prop = excluded.es_prop, estado = excluded.estado, lider = excluded.lider,
      lider_k = excluded.lider_k, titulo = excluded.titulo;
  end if;
  if v.titulo is distinct from f.titulo then
    update apih_idx.hitos set busca = apih_idx.busca_de(coalesce(nombre #>> '{}', '') || ' ' || coalesce(f.titulo, '')) where ini = p_id;
  end if;
  if cambia then perform apih_idx.contar(1, p_id, null); end if;
end $$;

create or replace function apih_idx.al_escribir() returns trigger language plpgsql security definer set search_path = public as
$$ begin
  if tg_op <> 'INSERT' then
    if old.lista = 'APIH_Hitos' then perform apih_idx.anotar_hito(old.id);
    elsif old.lista in ('APIH_Proyectos', 'APIH_Propuestas') then perform apih_idx.anotar_iniciativa(old.id); end if;
  end if;
  if tg_op <> 'DELETE' and (tg_op = 'INSERT' or (new.lista, new.id) is distinct from (old.lista, old.id) or new.datos <> old.datos or new.area is distinct from old.area) then
    if new.lista = 'APIH_Hitos' then perform apih_idx.anotar_hito(new.id);
    elsif new.lista in ('APIH_Proyectos', 'APIH_Propuestas') then perform apih_idx.anotar_iniciativa(new.id); end if;
  end if;
  return null;
end $$;

create or replace function apih_idx.al_vaciar() returns trigger language plpgsql security definer set search_path = public as
$$ begin truncate apih_idx.iniciativas, apih_idx.hitos, apih_idx.hitos_resumen; return null; end $$;

-- Carga completa (primera vez o después de cargar datos con los disparadores apagados). Bloquea las escrituras mientras corre.
create or replace function apih_idx.reconstruir() returns void language plpgsql security definer set search_path = public as
$$ declare r text; begin
  lock table public.registros in share row exclusive mode;
  truncate apih_idx.iniciativas, apih_idx.hitos, apih_idx.hitos_resumen;
  insert into apih_idx.iniciativas
  select f.*
    from (select distinct on (id) id, lista, area, j from (select id, lista, area, apih_idx.json_de(datos) j from public.registros
                                                          where lista in ('APIH_Proyectos', 'APIH_Propuestas') offset 0) x
           where j is not null order by id, lista collate "C") q
   cross join lateral apih_idx.fila_iniciativa(q.id, q.lista, q.area, q.j) f;
  drop index if exists apih_idx.hitos_busca_idx;   -- más rápido crearlo al final
  insert into apih_idx.hitos
  select h.id, h.ini, h.area, h.nombre, h.cat, h.cat_k, h.fase, h.fecha, h.fecha_t, h.fecha_real, h.resp, h.resp_t, h.resp_k, h.completado, h.clave,
         apih_idx.busca_de(coalesce(h.nombre #>> '{}', '') || ' ' || coalesce(i.titulo, ''))
    from (select f.* from (select id, area, apih_idx.json_de(datos) j from public.registros where lista = 'APIH_Hitos' offset 0) q
           cross join lateral apih_idx.fila_hito(q.id, q.area, q.j) f where q.j is not null offset 0) h
    left join apih_idx.iniciativas i on i.id = h.ini;
  create index hitos_busca_idx on apih_idx.hitos using gin (busca);
  insert into apih_idx.hitos_resumen
  select apih_idx.sin_fichas(i.toks), i.comun, i.areas_f, i.es_prop, case when h.area is not distinct from i.area then '' else coalesce(h.area, '-') end, h.cat_k, h.completado, h.fecha_t, count(*)
    from apih_idx.hitos h join apih_idx.iniciativas i on i.id = h.ini where coalesce(i.estado, '') not in ('Stand By', 'Cancelado') group by 1, 2, 3, 4, 5, 6, 7, 8;
  analyze apih_idx.iniciativas; analyze apih_idx.hitos; analyze apih_idx.hitos_resumen;
  -- las demás tablas derivadas (migraciones siguientes) dependen de las iniciativas
  for r in select proname::text from pg_proc where pronamespace = 'apih_idx'::regnamespace and proname like 'reconstruir\_%' order by 1 loop
    execute format('select apih_idx.%I()', r);
  end loop;
end $$;

drop trigger if exists apih_idx_escribir on public.registros;
create trigger apih_idx_escribir after insert or update or delete on public.registros for each row execute function apih_idx.al_escribir();
drop trigger if exists apih_idx_vaciar on public.registros;
create trigger apih_idx_vaciar after truncate on public.registros for each statement execute function apih_idx.al_vaciar();

revoke all on all tables in schema apih_idx from public, anon, authenticated;
revoke all on all functions in schema apih_idx from public, anon, authenticated;

select apih_idx.reconstruir();

-- ---- la lectura ---------------------------------------------------------------------------
create or replace function public.apih_lista_hitos(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  s_area text; s_tipo text; s_persona text; s_q text; s_cat text; s_est text; s_ini text; s_resp text;
  lim int := least(200, greatest(1, coalesce(nullif(p_limite, 0), 100)));
  p public.perfiles; hoy date := public.apih_hoy(); h0 text; h7 text; h8 text; h70 text;
  todo boolean; restr boolean; permitidas text[]; terms text[];
  uni text[] := array['coalesce(i.estado, '''') not in (''Stand By'', ''Cancelado'')']; tab text[]; vuni text[] := array['true']; vtab text[];
  estado text; resumen boolean; resumen_tabla boolean; origen text; contar text; sql text;
  filas jsonb; n_filas int; ultima text; total bigint; totales jsonb; semanas jsonb;
  desde_filas constant text := 'from apih_idx.hitos h join apih_idx.iniciativas i on i.id = h.ini where ';
begin
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  h0 := hoy::text; h7 := (hoy + 7)::text; h8 := (hoy + 8)::text; h70 := (hoy + 69)::text;
  if p.email is null then
    return jsonb_build_object('filas', '[]'::jsonb, 'cursor', null, 'total', 0, 'totales', '{"over":0,"soon":0,"ok":0,"done":0}'::jsonb,
      'semanas', (select jsonb_agg(jsonb_build_object('desde', (hoy + 7 * k)::text, 'n', 0) order by k) from generate_series(0, 9) k));
  end if;
  s_area := case when jsonb_typeof(f -> 'area') = 'string' and f ->> 'area' <> 'Todas' then f ->> 'area' else '' end;
  s_tipo := case when jsonb_typeof(f -> 'tipo') = 'string' then f ->> 'tipo' else '' end;
  s_persona := case when jsonb_typeof(f -> 'persona') = 'string' then f ->> 'persona' else '' end;
  s_q := case when jsonb_typeof(f -> 'q') = 'string' then f ->> 'q' else '' end;
  s_cat := case when jsonb_typeof(f -> 'cat') = 'string' then f ->> 'cat' else '' end;
  s_est := case when jsonb_typeof(f -> 'est') = 'string' then f ->> 'est' else '' end;
  s_ini := case when jsonb_typeof(f -> 'ini') = 'string' then f ->> 'ini' else '' end;
  s_resp := case when jsonb_typeof(f -> 'resp') = 'string' then f ->> 'resp' else '' end;

  -- alcance: la regla de apih_ve_area escrita como condición de la consulta (las pruebas comparan ambas, perfil por perfil)
  restr := public.apih_restringido(p);
  todo := p.rol = 'admin' or (not restr and (p.app_rol = 'Responsable' or p.ve_todo));
  if restr then
    select coalesce(array_agg(x.id), '{}') into permitidas from (
      select id from apih_idx.iniciativas where toks && public.apih_tok(p.proyectos) union select id from apih_idx.iniciativas where not con_ficha) x;
    uni := uni || 'h.ini = any($1)'::text;
  elsif not todo then
    uni := uni || '(i.comun or i.toks && $2)'::text;
    vuni := vuni || '(h.comun or h.toks && $2)'::text;
  end if;
  if p.rol <> 'admin' then   -- un hito con alcance propio distinto del de su iniciativa debe pasar los dos
    uni := uni || '(h.area is not distinct from i.area or public.apih_ve_area(h.area))'::text;
    vuni := vuni || '(h.dif = '''' or public.apih_ve_area(nullif(h.dif, ''-'')))'::text;
  end if;
  if s_area <> '' then uni := uni || '$3 = any(i.areas_f)'::text; vuni := vuni || '$3 = any(h.areas_f)'::text; end if;
  if s_tipo in ('prj', 'prop') then
    uni := uni || format('i.es_prop = %L::boolean', s_tipo = 'prop'); vuni := vuni || format('h.es_prop = %L::boolean', s_tipo = 'prop');
  end if;
  if s_persona <> '' then   -- responde el hito, o no tiene responsable y lidera la iniciativa
    uni := uni || $c$h.id in (select id from apih_idx.hitos where resp_k = left($4, 300) and resp_t = $4
                             union all select x.id from apih_idx.iniciativas y join apih_idx.hitos x on x.ini = y.id and x.resp_k = '' where y.lider_k = left($4, 300) and y.lider = $4)$c$::text;
  end if;
  tab := uni;
  if s_cat <> '' then
    if s_cat = '—' then s_cat := ''; end if;
    tab := tab || 'h.cat_k = left($5, 300) and h.cat = $5'::text;
  end if;
  terms := (select coalesce(array_agg(w order by o), '{}') from (
              select w, min(o) o from unnest(apih_idx.en_orden(s_q)) with ordinality z(w, o) group by w order by min(o) limit 6) y);
  if cardinality(terms) > 0 then   -- cada palabra escrita inicia alguna del nombre del hito o del título de su iniciativa
    tab := tab || format('h.busca @@ %L::tsquery', (select string_agg('''' || w || ''':*', ' & ') from unnest(terms) w));
  end if;
  if s_ini <> '' then tab := tab || 'h.ini = $6'::text; end if;
  if s_resp <> '' then tab := tab || 'h.resp_k = left($7, 300) and h.resp_t = $7'::text; end if;

  estado := format($c$case when h.completado then 'done' when h.fecha_t !~ '^\d{4}-\d{2}-\d{2}' then 'ok' when left(h.fecha_t, 10) < %L then 'over' when left(h.fecha_t, 10) <= %L then 'soon' else 'ok' end$c$, h0, h7);
  if s_est <> '' then
    tab := tab || (estado || ' = $8');
    -- además, el tramo de la clave de orden que corresponde a cada estado, para entrar por índice
    if s_est = 'over' then tab := tab || format('h.clave < %L', '0|' || h0);
    elsif s_est = 'soon' then tab := tab || format('h.clave >= %L and h.clave < %L', '0|' || h0, '0|' || h8);
    elsif s_est = 'ok' then tab := tab || 'h.clave < ''9|'''::text;
    elsif s_est = 'done' then tab := tab || 'h.clave >= ''9|'''::text; end if;
  end if;

  -- la página
  sql := 'select h.* , i.titulo ini_titulo ' || desde_filas || array_to_string(tab || case when coalesce(p_cursor, '') <> '' then array['h.clave > $9'] else '{}'::text[] end, ' and ')
         || ' order by h.clave limit ' || (lim + 1);
  execute 'select count(*), coalesce(jsonb_agg(jsonb_build_object(''id'', q.id, ''ini'', q.ini, ''iniTitulo'', coalesce(q.ini_titulo, ''—''), ''nombre'', coalesce(q.nombre, ''""''),
             ''cat'', q.cat, ''fase'', coalesce(q.fase, ''""''), ''fecha'', q.fecha, ''fechaReal'', q.fecha_real, ''resp'', coalesce(q.resp, ''""''), ''completado'', q.completado,
             ''clave'', q.clave) order by q.clave), ''[]'') from (' || sql || ') q'
    into n_filas, filas using permitidas, p.areas, s_area, s_persona, s_cat, s_ini, s_resp, s_est, p_cursor;
  if n_filas > lim then filas := filas - lim; ultima := filas -> (lim - 1) ->> 'clave'; end if;
  select coalesce(jsonb_agg((e - 'clave') || jsonb_build_object('estado', case
      when (e ->> 'completado')::boolean then case when v.fr > v.f then '{"k":"late","t":"Completado con retraso","c":"#F2A100"}'::jsonb else '{"k":"done","t":"Completado","c":"#107C10"}'::jsonb end
      when v.f is null then '{"k":"ok","t":"En plazo","c":"#0D446A"}'::jsonb
      when v.f < h0 then jsonb_build_object('k', 'over', 't', 'Vencido (' || (hoy - v.d) || ' d)', 'c', '#D13438')
      when v.d - hoy <= 7 then jsonb_build_object('k', 'soon', 't', 'Vence ' || case v.d - hoy when 0 then 'hoy' when 1 then 'mañana' else 'en ' || (v.d - hoy) || ' d' end, 'c', '#F2A100')
      else '{"k":"ok","t":"En plazo","c":"#0D446A"}'::jsonb end) order by o), '[]'::jsonb)
    into filas
    from jsonb_array_elements(filas) with ordinality x(e, o),
    lateral (select (substring(e ->> 'fecha' from '^\d{4}-\d{2}-\d{2}')) collate "C" f, (substring(e ->> 'fechaReal' from '^\d{4}-\d{2}-\d{2}')) collate "C" fr) a,
    lateral (select a.f, a.fr,   -- sin ::date: una fecha imposible (31 de febrero) no puede romper la lectura
                    case when a.f >= '0001' then make_date(left(a.f, 4)::int, 1, 1) + make_interval(months => substr(a.f, 6, 2)::int - 1, days => substr(a.f, 9, 2)::int - 1) end::date d) v;

  -- totales y semanas: desde los conteos mantenidos si el filtro lo permite; si no, sobre las filas que entran por índice
  resumen := s_persona = '' and not restr;
  resumen_tabla := resumen and s_ini = '' and s_resp = '' and cardinality(terms) = 0 and length(s_cat) <= 300;
  origen := case when resumen then 'from apih_idx.hitos_resumen h where ' else desde_filas end;
  contar := case when resumen then 'coalesce(sum(h.n), 0)::bigint' else 'count(*)' end;
  if resumen then uni := vuni; end if;
  execute 'select jsonb_build_object(''over'', coalesce(sum(n) filter (where k = ''over''), 0), ''soon'', coalesce(sum(n) filter (where k = ''soon''), 0),
                                     ''ok'', coalesce(sum(n) filter (where k = ''ok''), 0), ''done'', coalesce(sum(n) filter (where k = ''done''), 0))
             from (select ' || estado || ' k, ' || contar || ' n ' || origen || array_to_string(uni, ' and ') || ' group by 1) q'
    into totales using permitidas, p.areas, s_area, s_persona;
  if cardinality(terms) > 0 then
    execute 'select count(*) from (select 1 ' || desde_filas || array_to_string(tab, ' and ') || ' limit 10001) q'
      into total using permitidas, p.areas, s_area, s_persona, s_cat, s_ini, s_resp, s_est;
  elsif resumen_tabla then
    vtab := vuni;
    if s_cat <> '' or f ->> 'cat' = '—' then vtab := vtab || 'h.cat_k = $5'::text; end if;
    if s_est <> '' then vtab := vtab || (estado || ' = $8'); end if;
    execute 'select ' || contar || ' ' || origen || array_to_string(vtab, ' and ') into total using permitidas, p.areas, s_area, s_persona, s_cat, s_ini, s_resp, s_est;
  else
    execute 'select count(*) ' || desde_filas || array_to_string(tab, ' and ') into total using permitidas, p.areas, s_area, s_persona, s_cat, s_ini, s_resp, s_est;
  end if;
  execute 'with y as materialized (select h.fecha_t, ' || contar || ' n ' || origen
          || array_to_string(uni || array['not h.completado', format('h.fecha_t >= %L and h.fecha_t <= %L', h0, h70)], ' and ') || ' group by h.fecha_t)
          select jsonb_agg(jsonb_build_object(''desde'', ($10 + 7 * k)::text,
                   ''n'', (select coalesce(sum(y.n), 0)::bigint from y where y.fecha_t >= ($10 + 7 * k)::text and y.fecha_t <= ($10 + 7 * k + 6)::text)) order by k)
            from generate_series(0, 9) k'
    into semanas using permitidas, p.areas, s_area, s_persona, null::text, null::text, null::text, null::text, null::text, hoy;

  return jsonb_build_object('filas', filas, 'cursor', ultima, 'totales', totales, 'semanas', semanas)
       || case when cardinality(terms) > 0 and total > 10000 then '{"total":10000,"totalMinimo":true}'::jsonb else jsonb_build_object('total', total) end;
end $$;
-- todavía no se expone: ver el encabezado
revoke all on function public.apih_lista_hitos(jsonb, text, int) from public, anon, authenticated;
