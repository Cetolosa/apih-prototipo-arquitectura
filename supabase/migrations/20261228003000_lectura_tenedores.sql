-- =====================================================================================
-- APIH Prototipo · Lectura para un millón: apih_tenedores_cartera («Salón de chefs» y meta del equipo). Sin exponer.
-- Referencia: api/src/commands/tenedores.ts del Corporativo (V031/V034). Un resumen por proyecto con la misma cuenta que
-- apih_cielo (apih_cielo_estrellas), recalculado al escribir. La semana en curso cambia con el día: el resumen completo se
-- rehace con apih_idx.reconstruir_tenedores() (tarea diaria); mientras no termine valen las cifras de ayer y, si no, se calcula todo.
-- =====================================================================================
drop function if exists apih_idx.tenedor_de(text, boolean);
drop table if exists apih_idx.tenedores, apih_idx.tenedores_hijas, apih_idx.tenedores_estado;

create table apih_idx.tenedores (
  id        text collate "C" primary key,
  toks      text[] not null,          -- alcance del proyecto
  comun     boolean not null,
  con_ficha boolean not null,
  areas     text[] not null,          -- áreas del contenido, sin recortar (como la pantalla)
  con       int not null,             -- tenedores encendidos esta semana
  sin       int not null,             -- pendientes
  lleno     boolean not null,
  h         int[] not null,           -- 8 encendidos y 8 pendientes, de la semana más antigua a la actual
  raro      boolean not null          -- algún registro suyo tiene otro alcance: se calcula al leer, con lo que la persona ve
);
create table apih_idx.tenedores_hijas (lista text not null, id text collate "C" not null, ini text collate "C" not null,
  autor text,      -- autor de una actualización de bitácora (insignias de quien llama)
  primary key (lista, id));
create index tenedores_hijas_ini_idx on apih_idx.tenedores_hijas (ini);
create index tenedores_hijas_autor_idx on apih_idx.tenedores_hijas ((left(autor, 300))) where autor is not null;
create table apih_idx.tenedores_estado (hoy date);   -- día del último cálculo completo; nulo: no vale
alter table apih_idx.tenedores enable row level security;
alter table apih_idx.tenedores_hijas enable row level security;
alter table apih_idx.tenedores_estado enable row level security;
insert into apih_idx.tenedores_estado values (null);

create or replace function apih_idx.autor_de(p_lista text, j jsonb) returns text language sql immutable as
$$ select case when p_lista = 'APIH_Bitacora' and j ->> 'tipo' = 'Actualización' then j ->> 'autor' end $$;

-- Fila de un proyecto leyendo solo lo suyo; sin fila si no entra en la cartera. p_visibles: solo los registros que la persona ve.
create or replace function apih_idx.tenedor_de(p_id text, p_visibles boolean) returns setof apih_idx.tenedores language plpgsql stable security definer set search_path = public as
$$
declare
  v_area text; j jsonb; hoy date := public.apih_hoy(); w0 date := date_trunc('week', public.apih_hoy())::date; w date;
  fase text; estado text; ctx jsonb; hs jsonb; umb numeric; fases text[]; vivo boolean; fc date; fin_plan date; ti date; ci jsonb;
  o jsonb; actual jsonb; on_ int[] := '{}'; off_ int[] := '{}'; v_raro boolean; t text[];
begin
  select r.area, apih_idx.json_de(r.datos) into v_area, j from public.registros r where r.lista = 'APIH_Proyectos' and r.id = p_id;
  if j is null then return; end if;
  fase := j ->> 'fase'; estado := coalesce(j ->> 'estado', '');
  if coalesce(j ->> 'tipo', '') = 'Propuesta' or estado in ('Finalizado', 'Cancelado', 'Stand By')
     or (fase is not null and fase not in ('Planificación', 'Ejecución', 'Transición') and not (fase = 'Cierre' and estado = 'En curso'))
     or coalesce(left(j ->> 'creada', 10), '0') > (w0 + 6)::text then return; end if;

  umb := public.apih_umbral(j, 'umbralCritico');
  select jsonb_build_object(
      'hit', jsonb_build_object(p_id, coalesce(jsonb_agg(x order by id) filter (where lista = 'APIH_Hitos'), '[]')),
      'cmp', jsonb_build_object(p_id, coalesce(jsonb_agg(x order by id) filter (where lista = 'APIH_Compromisos'), '[]')),
      'cam', jsonb_build_object(p_id, coalesce(jsonb_agg(x order by id) filter (where lista = 'APIH_Cambios'), '[]')),
      'rsk', jsonb_build_object(p_id, coalesce(jsonb_agg(x || jsonb_build_object('_crit', public.apih_num(x, 'prob') * public.apih_num(x, 'imp') >= umb) order by id)
                                                 filter (where lista = 'APIH_Riesgos' and x ->> 'estado' is distinct from 'Cerrado'), '[]')),
      'bit', jsonb_build_object(p_id, coalesce(jsonb_agg(jsonb_build_array(left(x ->> 'ts', 10), case when coalesce(x ->> 'texto', '') ~* 'sin novedades' then 'nc' else 'real' end))
                                                 filter (where lista = 'APIH_Bitacora' and x ->> 'tipo' = 'Actualización' and x ->> 'ts' ~ '^\d{4}-\d{2}-\d{2}'), '[]'))),
    coalesce(bool_or(area is distinct from v_area), false)
    into ctx, v_raro
    from (select h.lista, h.id, r.area, apih_idx.json_de(r.datos) x
            from apih_idx.tenedores_hijas h join public.registros r on r.lista = h.lista and r.id = h.id
           where h.ini = p_id and (not p_visibles or public.apih_ve_area(r.area)) offset 0) q
   where x is not null;
  hs := ctx -> 'hit' -> p_id;

  -- fin proyectado y desviación, como en apih_calculos_base
  fases := array_remove(public.apih_fases(false), 'Cierre');
  vivo := estado not in ('Finalizado', 'Cancelado', 'Stand By');
  fin_plan := public.apih_fecha(j, 'finPlan');
  fc := coalesce(case when public.apih_vacio(j, 'finEst') then null else public.apih_fecha(j, 'finEst') end, fin_plan);
  select max(public.apih_fecha(e, 'fecha')) into ti from jsonb_array_elements(hs) e where e ->> 'completado' is distinct from 'true';
  if ti is not null and fase = any (fases) and (fc is null or ti > fc) then fc := ti; end if;
  if vivo and fase = any (fases) and public.apih_num(j, 'avance') < 100 and (fc is null or fc < hoy) then fc := hoy; end if;
  ci := jsonb_build_object('forecast', fc, 'desv', case when fin_plan is not null and fc is not null then greatest(0, fc - fin_plan) else 0 end);

  for wk in reverse 7 .. 0 loop   -- de la más antigua a la actual, como la serie de la pantalla
    w := w0 - 7 * wk;
    o := case when coalesce(left(j ->> 'creada', 10), '0') > (w + 6)::text then null else public.apih_cielo_estrellas(ctx, j, p_id, w, hoy, ci) end;
    on_ := on_ || (select count(*)::int from unnest(array['dia', 'hit', 'cmp']) q where o ->> q = 'on');
    off_ := off_ || (select count(*)::int from unnest(array['dia', 'hit', 'cmp']) q where o ->> q = 'off');
    if wk = 0 then actual := o; end if;
  end loop;
  if actual is null then return; end if;
  t := public.apih_areas(v_area);
  return query select p_id::text, t,
    not exists (select 1 from unnest(t) x where x not like '@%') or 'Transversal' = any(t),
    exists (select 1 from unnest(t) x where x like '@%'),
    coalesce(string_to_array(j ->> 'area', ','), '{}'),
    (select count(*)::int from unnest(array['dia', 'hit', 'cmp', 'rsk', 'gob']) q where actual ->> q = 'on'),
    (select count(*)::int from unnest(array['dia', 'hit', 'cmp', 'rsk', 'gob']) q where actual ->> q = 'off'),
    coalesce(public.apih_cielo_lleno(actual), false), on_ || off_, v_raro;
end $$;

create or replace function apih_idx.tenedores_vigente() returns boolean language sql stable security definer set search_path = public as
$$ select coalesce((select hoy >= public.apih_hoy() - 1 and hoy <= public.apih_hoy() from apih_idx.tenedores_estado), false) $$;

create or replace function apih_idx.anotar_tenedores(p_inis text[]) returns void language plpgsql security definer set search_path = public as
$$ declare v text;
begin
  if not apih_idx.tenedores_vigente() then return; end if;   -- se calculará entero
  for v in select distinct x collate "C" from unnest(p_inis) x where x <> '' order by 1 loop
    perform pg_advisory_xact_lock(hashtextextended('apih_tenedor:' || v, 0));   -- dos escrituras del mismo proyecto, en orden
    delete from apih_idx.tenedores where id = v;
    begin
      insert into apih_idx.tenedores select f.* from apih_idx.tenedor_de(v, false) f;
    exception when data_exception then   -- un dato ilegible no puede impedir guardar: el resumen deja de valer
      update apih_idx.tenedores_estado set hoy = null;
      return;
    end;
  end loop;
end $$;

-- Por sentencia (no por fila): una carga masiva calcula cada proyecto una sola vez. TG_ARGV no se usa.
create or replace function apih_idx.al_escribir_tenedores() returns trigger language plpgsql security definer set search_path = public as
$$
declare
  inis text[] := '{}'; mas_ text[];
  listas constant text[] := array['APIH_Hitos', 'APIH_Compromisos', 'APIH_Cambios', 'APIH_Riesgos', 'APIH_Bitacora'];
  invalida boolean := false;
begin
  if tg_op <> 'INSERT' then   -- lo que salió
    delete from apih_idx.tenedores_hijas h using viejas v where h.lista = v.lista and h.id = v.id and v.lista = any (listas)
      and not exists (select 1 from public.registros r where r.lista = v.lista and r.id = v.id);
  end if;
  if tg_op <> 'DELETE' then
    with n as (select lista, id, coalesce(j ->> 'ini', '') ini, apih_idx.autor_de(lista, j) autor
                 from (select lista, id, apih_idx.json_de(datos) j from nuevas where lista = any (listas) offset 0) q),
    antes as (select h.ini from apih_idx.tenedores_hijas h join n using (lista, id)),
    pone as (insert into apih_idx.tenedores_hijas as h select lista, id, ini, autor from n order by lista, id
              on conflict (lista, id) do update set ini = excluded.ini, autor = excluded.autor returning h.ini)
    select coalesce(array_agg(ini), '{}') into mas_ from (select ini from antes union select ini from pone) z;
    inis := inis || mas_ || coalesce((select array_agg(id) from nuevas where lista = 'APIH_Proyectos'), '{}');
  end if;
  if tg_op <> 'INSERT' then
    inis := inis || coalesce((select array_agg(coalesce(apih_idx.json_de(datos) ->> 'ini', '')) from viejas where lista = any (listas)), '{}')
                 || coalesce((select array_agg(id) from viejas where lista = 'APIH_Proyectos'), '{}');
  end if;
  -- la configuración general o las tolerancias propias cambian las cifras de muchos proyectos: deja de valer hasta recalcular todo
  if tg_op = 'INSERT' then
    invalida := exists (select 1 from nuevas where lista = 'APIH_Config' and (id ~ '^cfg(#\d+)?$'
      or (id like 'cfgU:%' and apih_idx.json_de(datos) #> '{v,cfg}' ?| array['tolDesv', 'umbralCritico'])));
  elsif tg_op = 'DELETE' then
    invalida := exists (select 1 from viejas where lista = 'APIH_Config' and (id ~ '^cfg(#\d+)?$'
      or (id like 'cfgU:%' and apih_idx.json_de(datos) #> '{v,cfg}' ?| array['tolDesv', 'umbralCritico'])));
  else
    invalida := exists (
      select 1 from (select id, apih_idx.json_de(datos) #> '{v,cfg}' c, datos from nuevas where lista = 'APIH_Config') n
        full join (select id, apih_idx.json_de(datos) #> '{v,cfg}' c, datos from viejas where lista = 'APIH_Config') v using (id)
       where (id ~ '^cfg(#\d+)?$' and n.datos is distinct from v.datos)
          or (id like 'cfgU:%' and (n.c -> 'tolDesv', n.c -> 'umbralCritico') is distinct from (v.c -> 'tolDesv', v.c -> 'umbralCritico')));
  end if;
  if invalida then update apih_idx.tenedores_estado set hoy = null where hoy is not null;
  else perform apih_idx.anotar_tenedores(inis); end if;
  return null;
end $$;

-- el umbral propio se busca por el nombre de quien lidera
create or replace function apih_idx.perfil_en_tenedores() returns trigger language plpgsql security definer set search_path = public as
$$ begin
  if tg_op = 'UPDATE' and new.nombre is not distinct from old.nombre and new.email = old.email then return null; end if;
  if exists (select 1 from public.registros r where r.lista = 'APIH_Config' and r.id = 'cfgU:' || case when tg_op = 'DELETE' then old.email else new.email end
              and apih_idx.json_de(r.datos) #> '{v,cfg}' ?| array['tolDesv', 'umbralCritico']) then
    update apih_idx.tenedores_estado set hoy = null where hoy is not null;
  end if;
  return null;
end $$;

create or replace function apih_idx.vaciar_tenedores() returns trigger language plpgsql security definer set search_path = public as
$$ begin truncate apih_idx.tenedores, apih_idx.tenedores_hijas; return null; end $$;

create or replace function apih_idx.reconstruir_tenedores() returns void language plpgsql security definer set search_path = public as
$$ begin
  lock table public.registros in share row exclusive mode;
  truncate apih_idx.tenedores, apih_idx.tenedores_hijas;
  insert into apih_idx.tenedores_hijas
  select lista, id, coalesce(j ->> 'ini', ''), apih_idx.autor_de(lista, j)
    from (select lista, id, apih_idx.json_de(datos) j from public.registros
           where lista in ('APIH_Hitos', 'APIH_Compromisos', 'APIH_Cambios', 'APIH_Riesgos', 'APIH_Bitacora') offset 0) q;
  analyze apih_idx.tenedores_hijas;
  begin
    insert into apih_idx.tenedores
    select f.* from (select id from public.registros where lista = 'APIH_Proyectos' offset 0) q cross join lateral apih_idx.tenedor_de(q.id, false) f;
    update apih_idx.tenedores_estado set hoy = public.apih_hoy();
  exception when data_exception then
    update apih_idx.tenedores_estado set hoy = null;
    raise warning 'resumen de tenedores sin calcular: %', sqlerrm;
  end;
  analyze apih_idx.tenedores;
end $$;

drop trigger if exists apih_idx_tenedores_i on public.registros;
create trigger apih_idx_tenedores_i after insert on public.registros referencing new table as nuevas for each statement execute function apih_idx.al_escribir_tenedores();
drop trigger if exists apih_idx_tenedores_u on public.registros;
create trigger apih_idx_tenedores_u after update on public.registros referencing old table as viejas new table as nuevas for each statement execute function apih_idx.al_escribir_tenedores();
drop trigger if exists apih_idx_tenedores_d on public.registros;
create trigger apih_idx_tenedores_d after delete on public.registros referencing old table as viejas for each statement execute function apih_idx.al_escribir_tenedores();
drop trigger if exists apih_idx_tenedores_vaciar on public.registros;
create trigger apih_idx_tenedores_vaciar after truncate on public.registros for each statement execute function apih_idx.vaciar_tenedores();
drop trigger if exists apih_idx_tenedores on public.perfiles;
create trigger apih_idx_tenedores after insert or update or delete on public.perfiles for each row execute function apih_idx.perfil_en_tenedores();

revoke all on all tables in schema apih_idx from public, anon, authenticated;
revoke all on all functions in schema apih_idx from public, anon, authenticated;
select apih_idx.reconstruir_tenedores();

-- ---- la lectura ---------------------------------------------------------------------------
-- Cifras de lo visible para quien llama desde el resumen; null si el resumen no vale. p_area '' = todas.
create or replace function apih_idx.cartera(p_area text) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare p public.perfiles; restr boolean; todo boolean; r jsonb;
begin
  if not apih_idx.tenedores_vigente() then return null; end if;
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  restr := public.apih_restringido(p); todo := p.rol = 'admin' or (not restr and (p.app_rol = 'Responsable' or p.ve_todo));
  with v as (select * from apih_idx.tenedores t
              where p.email is not null and case when todo then true when restr then t.toks && public.apih_tok(p.proyectos) or not t.con_ficha
                                                 else t.comun or t.toks && p.areas end),
  -- los de alcance distinto se calculan con lo que la persona ve
  x as materialized (select * from v where not raro union all select f.* from v cross join lateral apih_idx.tenedor_de(v.id, true) f where v.raro),
  a as materialized (select * from x where p_area = '' or p_area = any (areas)),
  s as (select k, sum(a.h[k]) on_, sum(a.h[k + 8]) off_ from a cross join generate_series(1, 8) k group by k)
  select jsonb_build_object(
    'n', count(*), 'on', coalesce(sum(con), 0), 'off', coalesce(sum(sin), 0), 'llenas', count(*) filter (where lleno),
    'serie', (select jsonb_agg(case when coalesce(s.on_ + s.off_, 0) > 0 then floor(s.on_::float8 / (s.on_ + s.off_) * 100 + 0.5)::int else 0 end order by g)
                from generate_series(1, 8) g left join s on s.k = g),
    'ayuda', jsonb_build_object('ids', coalesce((select jsonb_agg(id order by sin desc, id) from (select id, sin from a where sin > 0 order by sin desc, id limit 4) q), '[]'),
                                'total', count(*) filter (where sin > 0)),
    'pct', (select case when coalesce(sum(con + sin), 0) > 0 then floor(sum(con)::float8 / sum(con + sin) * 100 + 0.5)::int else 0 end from x))
    into r from a;
  return r;
end $$;

create or replace function public.apih_tenedores_cartera(p_filtros jsonb default '{}'::jsonb) returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  s_area text; r jsonb; c jsonb;
  nada constant jsonb := '{"n":0,"on":0,"off":0,"llenas":0,"serie":[0,0,0,0,0,0,0,0],"ayuda":{"ids":[],"total":0},"pct":0}';
begin
  s_area := case when jsonb_typeof(f -> 'area') = 'string' and f ->> 'area' <> 'Todas' then f ->> 'area' else '' end;
  if public.apih_rol() is null or coalesce(public.apih_cfg() ->> 'cieloOn', 'true') = 'false' then return nada; end if;
  r := apih_idx.cartera(s_area);
  if r is not null then return r; end if;
  -- sin resumen al día: el cálculo completo
  c := public.apih_cielo();
  with x as materialized (
    select e.key id, e.value -> 'st' st, (e.value ->> 'lleno')::boolean lleno, c -> 'hist' -> e.key h, string_to_array(j.j ->> 'area', ',') areas
      from jsonb_each(c -> 'proy') e
      join (select id, apih_idx.json_de(datos) j from public.registros_v where lista = 'APIH_Proyectos') j on j.id = e.key),
  y as materialized (select x.*, (select count(*) from unnest(array['dia', 'hit', 'cmp', 'rsk', 'gob']) q where st ->> q = 'on') con,
                            (select count(*) from unnest(array['dia', 'hit', 'cmp', 'rsk', 'gob']) q where st ->> q = 'off') sin from x),
  a as materialized (select * from y where s_area = '' or s_area = any (areas))
  select jsonb_build_object(
    'n', count(*), 'on', coalesce(sum(con), 0), 'off', coalesce(sum(sin), 0), 'llenas', count(*) filter (where lleno),
    'serie', (select jsonb_agg(case when q.on_ + q.off_ > 0 then floor(q.on_::float8 / (q.on_ + q.off_) * 100 + 0.5)::int else 0 end order by g)
                from generate_series(0, 7) g cross join lateral (select coalesce(sum((a.h -> g ->> 0)::int), 0) on_, coalesce(sum((a.h -> g ->> 1)::int), 0) off_ from a) q),
    'ayuda', jsonb_build_object('ids', coalesce((select jsonb_agg(id order by sin desc, id collate "C") from (select id, sin from a where sin > 0 order by sin desc, id collate "C" limit 4) z), '[]'),
                                'total', count(*) filter (where sin > 0)),
    'pct', (select case when coalesce(sum(con + sin), 0) > 0 then floor(sum(con)::float8 / sum(con + sin) * 100 + 0.5)::int else 0 end from y))
    into r from a;
  return r;
end $$;
revoke all on all functions in schema apih_idx from public, anon, authenticated;
revoke all on function public.apih_tenedores_cartera(jsonb) from public, anon, authenticated;
