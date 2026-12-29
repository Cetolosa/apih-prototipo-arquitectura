-- =====================================================================================
-- APIH Prototipo · Resumen por iniciativa mantenido al guardar (base de las lecturas de portafolio, tablero, cronograma, roadmap y calendario).
-- Mismas columnas y reglas que el Corporativo (api/src/domain/resumen.ts; V019, V020, V025–V030). Las fechas quedan como texto AAAA-MM-DD
-- tal como se escribieron (apih_idx.dia las convierte sin fallar). La desviación depende del día: se guarda `fc` sin «hoy» y `sube`;
-- apih_idx.fin_hoy y apih_idx.desv la completan al consultar. Se lee con apih_idx.resumen_desde (hitos con alcance propio).
-- =====================================================================================
drop function if exists apih_idx.resumen_visible(text);
drop function if exists apih_idx.fila_resumen(text, text, text, jsonb, jsonb, text[], text[]);
drop table if exists apih_idx.resumen, apih_idx.resumen_config;

create table apih_idx.resumen (
  id            text collate "C" primary key,
  lista         text not null,
  titulo_orden  text collate "C" not null,
  lider         text collate "C" not null,
  tini          text collate "C" not null,
  fase          text collate "C" not null,
  estado        text collate "C" not null,
  rag           text collate "C" not null,
  prioridad     text collate "C" not null,
  categoria     text collate "C" not null,
  area          text not null,                    -- el texto del contenido (grupo y carril)
  fase_n int not null, estado_n int not null, rag_n int not null, prio_n int not null,
  es_prop boolean not null, hecho boolean not null,
  avance float8 not null, afase float8 not null, avance_reg float8 not null,
  listos int not null, total_hitos int not null, hitos_r float8 not null,
  prox_id text, prox_nombre jsonb, prox_fecha jsonb,
  fc text collate "C",                            -- fin proyectado sin contar el día de hoy
  sube boolean not null,                          -- viva y con trabajo pendiente: el fin proyectado no puede quedar antes de hoy
  fin_alt text collate "C" not null,              -- lo que muestran Roadmap y Calendario si no hay fin proyectado
  fin_plan text collate "C", fin_real text collate "C",
  inicio text collate "C" not null, fin text collate "C" not null,
  presupuesto float8 not null, gastado float8 not null, beneficio float8 not null, moneda text not null,
  cuenta_atraso boolean not null,
  cap_ini text collate "C", desde text collate "C", act text collate "C", est_rev text collate "C",
  pun_base float8, pun_f float8[],                -- evaluación: valor, estrategia, esfuerzo, riesgo (nulo: incompleta)
  con_score boolean not null,
  prioritaria boolean not null, atencion text not null,
  base_pres float8 not null, base_ini text collate "C", base_fin text collate "C",
  deps text[] not null, sin_sponsor boolean not null, sin_bc boolean not null,
  raro boolean not null,                          -- algún hito con alcance distinto del de la iniciativa
  busca tsvector not null,                        -- código, nombre, líder, sponsor, proveedor y descripción
  busca_it tsvector not null                      -- código y nombre (buscador de los filtros)
);
create index resumen_titulo_idx on apih_idx.resumen (titulo_orden, id);
create index resumen_fase_idx on apih_idx.resumen (fase_n, id);
create index resumen_inicio_idx on apih_idx.resumen (inicio, id);
create index resumen_raro_idx on apih_idx.resumen (id) where raro;
create index resumen_prioritaria_idx on apih_idx.resumen (atencion, id) where prioritaria;
create index resumen_busca_idx on apih_idx.resumen using gin (busca);
create index resumen_busca_it_idx on apih_idx.resumen using gin (busca_it);
create table apih_idx.resumen_config (fases text[] not null, fases_prop text[] not null);   -- metodología con la que se calculó
alter table apih_idx.resumen enable row level security;
alter table apih_idx.resumen_config enable row level security;

-- fecha como la interpreta la pantalla (un 31 de febrero pasa al mes siguiente): nunca falla
create or replace function apih_idx.dia(t text) returns date language sql immutable as
$$ select case when t ~ '^\d{4}-\d{2}-\d{2}' and left(t, 4) >= '0001'
               then (make_date(left(t, 4)::int, 1, 1) + make_interval(months => substr(t, 6, 2)::int - 1, days => substr(t, 9, 2)::int - 1))::date end $$;
create or replace function apih_idx.fecha_de(t text) returns text language sql immutable as
$$ select case when t ~ '^\d{4}-\d{2}-\d{2}' then left(t, 10) end $$;
create or replace function apih_idx.redondear(x float8) returns float8 language sql immutable as
$$ select sign(x) * floor(abs(x) + 0.5) $$;
-- fin proyectado y días de desviación a una fecha
create or replace function apih_idx.fin_hoy(fc text, sube boolean, hoy text) returns text language sql immutable as
$$ select case when sube and (fc is null or fc collate "C" < hoy) then hoy else fc end $$;
create or replace function apih_idx.desv(fc text, sube boolean, fin_plan text, hoy text) returns int language sql immutable as
$$ select coalesce(greatest(0, apih_idx.dia(apih_idx.fin_hoy(fc, sube, hoy)) - apih_idx.dia(fin_plan)), 0) $$;

-- fracción 0..1 de una fase según sus subfases e hitos (null si no tiene ni unas ni otros)
create or replace function apih_idx.avance_fase(p_subfases jsonb, hs jsonb, p_fase text) returns float8 language sql immutable as
$$ with h as (select x ->> 'subfase' sf, coalesce(x ->> 'completado' = 'true', false) c, n from jsonb_array_elements(hs) with ordinality z(x, n) where x ->> 'fase' = p_fase),
        s as (select e ->> 'id' id, o from jsonb_array_elements(case when jsonb_typeof(p_subfases) = 'array' then p_subfases else '[]'::jsonb end) with ordinality y(e, o) where e ->> 'fase' = p_fase),
        u as (select 0 g, s.o n, coalesce((select count(*) filter (where h.c)::float8 / nullif(count(*), 0) from h where h.sf = s.id), 0) v from s
              union all
              select 1, h.n, case when h.c then 1 else 0 end from h where not exists (select 1 from s where s.id = h.sf))
   select sum(v order by g, n) / count(*) from u having count(*) > 0 $$;

create or replace function apih_idx.fila_resumen(p_id text, p_lista text, p_area text, j jsonb, hs jsonb, p_fases text[], p_fases_prop text[])
returns apih_idx.resumen language plpgsql immutable as
$$
declare
  r apih_idx.resumen; estado text := coalesce(j ->> 'estado', ''); fase text := coalesce(j ->> 'fase', ''); prop boolean; hecho boolean; vivo boolean; en_fases boolean;
  fin_plan text := apih_idx.fecha_de(j ->> 'finPlan'); fc text; ultimo text; manual float8; avance float8; pr float8; listos int; total int; prox jsonb;
  ff jsonb := case when jsonb_typeof(j -> 'fasesFechas') = 'object' then j -> 'fasesFechas' else '{}'::jsonb end;
  f text; k int := 0; idx int; pesar boolean := true; w float8 := 0; s float8 := 0; peso float8; u float8; cats text[];
  sc jsonb := j -> 'score'; pf float8[]; b jsonb := j -> 'base';
begin
  prop := p_lista = 'APIH_Propuestas' or coalesce(j ->> 'tipo', '') = 'Propuesta';
  hecho := case when prop then estado in ('Aprobada', 'Rechazada', 'Retirada') else estado in ('Finalizado', 'Cancelado') end;
  vivo := not hecho and estado <> 'Stand By';
  en_fases := coalesce(j ->> 'fase' <> 'Cierre' and j ->> 'fase' = any(p_fases), false);
  select count(*), count(*) filter (where x ->> 'completado' = 'true'),
         max(apih_idx.fecha_de(x ->> 'fecha') collate "C") filter (where coalesce(x ->> 'completado', '') <> 'true')
    into total, listos, ultimo from jsonb_array_elements(hs) x;
  select x into prox from jsonb_array_elements(hs) x where coalesce(x ->> 'completado', '') <> 'true' and coalesce(x ->> 'fecha', '') <> ''
   order by (x ->> 'fecha') collate "C", (x ->> 'id') collate "C" limit 1;
  if estado = 'Finalizado' then fc := coalesce(apih_idx.fecha_de(j ->> 'finReal'), apih_idx.fecha_de(j ->> 'finEst'), fin_plan);
  else
    fc := coalesce(apih_idx.fecha_de(j ->> 'finEst'), fin_plan);
    if ultimo is not null and en_fases and (fc is null or ultimo > fc collate "C") then fc := ultimo; end if;
  end if;

  manual := case when not prop and jsonb_typeof(j -> 'avanceManual') = 'number' then greatest(0, least(100, apih_idx.redondear((j ->> 'avanceManual')::float8))) end;
  if prop then avance := public.apih_num(j, 'avance');
  elsif estado = 'Finalizado' then avance := 100;
  elsif manual is not null then avance := manual;
  else   -- avance ponderado por la duración de cada fase
    idx := array_position(p_fases, j ->> 'fase');
    foreach f in array p_fases loop if public.apih_fecha_fase_ok(ff -> f) is not true then pesar := false; end if; end loop;
    foreach f in array p_fases loop
      k := k + 1;
      peso := case when pesar then greatest(1, apih_idx.dia(ff -> f ->> 'fin') - apih_idx.dia(ff -> f ->> 'ini') + 1) else 1 end;
      u := apih_idx.avance_fase(j -> 'subfases', hs, f);
      if u is null then u := case when idx is not null and k < idx then 1 else 0 end; end if;
      w := w + peso; s := s + peso * u;
    end loop;
    avance := case when w > 0 then apih_idx.redondear(s / w * 100) else 0 end;
  end if;
  if j ->> 'fase' = any(case when prop then p_fases_prop else p_fases end) then pr := apih_idx.avance_fase(j -> 'subfases', hs, fase); end if;

  if jsonb_typeof(sc) = 'object' then
    select array_agg(case when btrim(coalesce(sc ->> c, '')) ~ '^-?(\d{1,9}(\.\d{0,9})?|\.\d{1,9})$' then btrim(sc ->> c)::float8 end order by n) into pf
      from unnest(array['valor', 'estrategia', 'esfuerzo', 'riesgo']) with ordinality z(c, n);
    if array_position(pf, null) is not null then pf := null; end if;
  end if;

  r.id := p_id; r.lista := p_lista;
  r.titulo_orden := rtrim(left(lower(coalesce(j ->> 'titulo', '')), 400), E' \t\n\r');
  r.lider := coalesce(j ->> 'lider', ''); r.tini := coalesce(j ->> 'tipoIni', ''); r.fase := fase; r.estado := estado; r.rag := coalesce(j ->> 'rag', '');
  r.prioridad := coalesce(j ->> 'prioridad', ''); r.categoria := coalesce(j ->> 'categoria', ''); r.area := coalesce(j ->> 'area', '');
  -- los catálogos ordenan las columnas de la tabla (la fase además es la columna del tablero)
  r.fase_n := coalesce(array_position(array['Recepción', 'Evaluación', 'Caso de Negocio', 'Aprobación', 'Planificación', 'Ejecución', 'Transición', 'Cierre'], j ->> 'fase'), 0) - 1;
  cats := array['En curso', 'Pausado', 'Stand By', 'Finalizado', 'Cancelado', 'Vigente', 'En espera', 'Stand By', 'Aprobada', 'Rechazada', 'Retirada'];
  r.estado_n := coalesce(array_position(cats, j ->> 'estado'), 0) - 1;
  r.rag_n := coalesce(array_position(array['Verde', 'Ámbar', 'Rojo'], j ->> 'rag'), 0) - 1;
  r.prio_n := coalesce(array_position(array['Alta', 'Media', 'Baja'], j ->> 'prioridad'), 0) - 1;
  r.es_prop := prop; r.hecho := hecho; r.avance := avance; r.afase := case when pr is null then apih_idx.redondear(avance) else apih_idx.redondear(pr * 100) end;
  r.avance_reg := public.apih_num(j, 'avance');
  r.listos := listos; r.total_hitos := total; r.hitos_r := case when total > 0 then listos::float8 / total else -1 end;
  if prox is not null then r.prox_id := prox ->> 'id'; r.prox_nombre := coalesce(nullif(prox -> 'nombre', 'null'), '""'); r.prox_fecha := prox -> 'fecha'; end if;
  r.fc := fc; r.sube := estado <> 'Finalizado' and vivo and en_fases and public.apih_num(j, 'avance') < 100;
  r.fin_alt := left(coalesce(nullif(j ->> 'finEst', ''), j ->> 'finPlan', ''), 10);
  r.fin_plan := fin_plan; r.fin_real := apih_idx.fecha_de(j ->> 'finReal');
  r.inicio := coalesce(j ->> 'inicioPlan', ''); r.fin := coalesce(j ->> 'finPlan', '');
  r.presupuesto := public.apih_num(j, 'presupuesto'); r.gastado := public.apih_num(j, 'gastado'); r.beneficio := public.apih_num(j, 'beneficio');
  r.moneda := case when j ->> 'moneda' in ('CLP', 'USD', 'UF') then j ->> 'moneda' else 'CLP' end;
  r.cuenta_atraso := vivo and en_fases;
  r.cap_ini := coalesce(apih_idx.fecha_de(j ->> 'inicioPlan'), apih_idx.fecha_de(j ->> 'inicioReal'), apih_idx.fecha_de(j ->> 'creada'));
  r.desde := coalesce(apih_idx.fecha_de(j ->> 'faseDesde'), apih_idx.fecha_de(j ->> 'actualizada'), apih_idx.fecha_de(j ->> 'creada'));
  r.act := case when public.apih_vacio(j, 'actualizada') then null else coalesce(apih_idx.fecha_de(j ->> 'actualizada'), '9999-12-31') end;
  r.est_rev := case when public.apih_vacio(j, 'estadoRev') then null else apih_idx.fecha_de(j ->> 'estadoRev') end;
  r.pun_f := pf; r.pun_base := pf[1] * 30 + pf[2] * 25 + (6 - pf[3]) * 15 + (6 - pf[4]) * 5; r.con_score := coalesce(jsonb_typeof(sc) = 'object', false);
  r.prioritaria := coalesce(j -> 'prioritaria' = 'true'::jsonb, false); r.atencion := left(coalesce(j ->> 'atencion', ''), 200);
  r.base_pres := 0;
  if jsonb_typeof(b) = 'object' and public.apih_num(b, 'pres') > 0 and not public.apih_vacio(b, 'inicio') and not public.apih_vacio(b, 'fin') then
    r.base_pres := public.apih_num(b, 'pres'); r.base_ini := apih_idx.fecha_de(b ->> 'inicio'); r.base_fin := apih_idx.fecha_de(b ->> 'fin');
  end if;
  r.deps := case when jsonb_typeof(j -> 'deps') = 'array' then array(select d #>> '{}' from jsonb_array_elements(j -> 'deps') d) else '{}' end;
  r.sin_sponsor := public.apih_vacio(j, 'sponsor'); r.sin_bc := public.apih_vacio(j, 'bc');
  r.raro := exists (select 1 from jsonb_array_elements(hs) x where x ->> '_a' is distinct from p_area);
  r.busca := apih_idx.busca_de(concat_ws(' ', p_id, j ->> 'titulo', j ->> 'lider', j ->> 'sponsor', j ->> 'proveedor', j ->> 'desc'));
  r.busca_it := apih_idx.busca_de(concat_ws(' ', p_id, j ->> 'titulo'));
  return r;
end $$;

-- lo que la fila necesita de un hito (más su código y alcance)
create or replace function apih_idx.hito_res(p_id text, p_area text, j jsonb) returns jsonb language sql immutable as
$$ select jsonb_build_object('id', p_id, '_a', p_area, 'fase', j -> 'fase', 'subfase', j -> 'subfase', 'completado', j -> 'completado', 'fecha', j -> 'fecha', 'nombre', j -> 'nombre') $$;

-- la fila calculada solo con los hitos que ve quien llama (el avance usa todos, como la referencia)
create or replace function apih_idx.resumen_visible(p_id text) returns apih_idx.resumen language plpgsql stable security definer set search_path = public as
$$
declare t apih_idx.resumen; v apih_idx.resumen; i apih_idx.iniciativas; rg record; hs jsonb; vis jsonb; fases text[]; fases_prop text[];
begin
  select * into t from apih_idx.resumen where id = p_id;
  select * into i from apih_idx.iniciativas where id = p_id;
  select lista, apih_idx.json_de(datos) j into rg from public.registros where lista = t.lista and id = p_id;
  select c.fases, c.fases_prop into fases, fases_prop from apih_idx.resumen_config c;
  select coalesce(jsonb_agg(apih_idx.hito_res(x.id, x.area, apih_idx.json_de(x.datos)) order by x.id), '[]'),
         coalesce(jsonb_agg(apih_idx.hito_res(x.id, x.area, apih_idx.json_de(x.datos)) order by x.id) filter (where x.area is not distinct from i.area or public.apih_ve_area(x.area)), '[]')
    into hs, vis
    from apih_idx.hitos h join public.registros x on x.lista = 'APIH_Hitos' and x.id = h.id where h.ini = p_id;
  v := apih_idx.fila_resumen(p_id, rg.lista, i.area, rg.j, vis, fases, fases_prop);
  t.listos := v.listos; t.total_hitos := v.total_hitos; t.hitos_r := v.hitos_r; t.prox_id := v.prox_id; t.prox_nombre := v.prox_nombre; t.prox_fecha := v.prox_fecha; t.fc := v.fc;
  return t;
end $$;

-- de dónde leer el resumen: las iniciativas con hitos de alcance propio se recalculan para quien no administra
create or replace function apih_idx.resumen_desde(p_admin boolean) returns text language sql immutable as
$$ select case when p_admin then 'apih_idx.resumen' else
  '(select * from apih_idx.resumen where not raro union all select v.* from apih_idx.resumen y cross join lateral apih_idx.resumen_visible(y.id) v where y.raro)' end $$;

create or replace function apih_idx.anotar_resumen(p_id text) returns void language plpgsql security definer set search_path = public as
$$ declare i apih_idx.iniciativas; rg record; f apih_idx.resumen; hs jsonb; fases text[]; fases_prop text[];
begin
  perform pg_advisory_xact_lock(hashtextextended('apih_idx.resumen:' || p_id, 0));   -- dos hitos de la misma iniciativa a la vez
  delete from apih_idx.resumen where id = p_id;
  select * into i from apih_idx.iniciativas where id = p_id;
  if i.id is null then return; end if;
  select lista, apih_idx.json_de(datos) j into rg from public.registros
   where lista in ('APIH_Propuestas', 'APIH_Proyectos') and id = p_id and apih_idx.json_de(datos) is not null order by lista collate "C" limit 1;
  if rg.j is null then return; end if;
  select c.fases, c.fases_prop into fases, fases_prop from apih_idx.resumen_config c;
  select coalesce(jsonb_agg(apih_idx.hito_res(x.id, x.area, apih_idx.json_de(x.datos)) order by x.id), '[]') into hs
    from apih_idx.hitos h join public.registros x on x.lista = 'APIH_Hitos' and x.id = h.id where h.ini = p_id;
  f := apih_idx.fila_resumen(p_id, rg.lista, i.area, rg.j, hs, fases, fases_prop);
  insert into apih_idx.resumen select (f).*;
end $$;

-- Carga completa (primera vez, al cambiar la metodología o después de cargar datos con los disparadores apagados).
create or replace function apih_idx.reconstruir_resumen() returns void language plpgsql security definer set search_path = public as
$$ begin
  lock table public.registros in share row exclusive mode;
  truncate apih_idx.resumen, apih_idx.resumen_config;
  insert into apih_idx.resumen_config select public.apih_fases(false), public.apih_fases(true);
  drop index if exists apih_idx.resumen_busca_idx, apih_idx.resumen_busca_it_idx;
  insert into apih_idx.resumen
  with q as (select distinct on (id) id, lista, j from (select id, lista, apih_idx.json_de(datos) j from public.registros
                                                          where lista in ('APIH_Proyectos', 'APIH_Propuestas') offset 0) x where j is not null order by id, lista collate "C"),
       hs as (select h.ini, jsonb_agg(apih_idx.hito_res(x.id, x.area, apih_idx.json_de(x.datos)) order by x.id) a
                from apih_idx.hitos h join public.registros x on x.lista = 'APIH_Hitos' and x.id = h.id group by h.ini)
  select f.*
    from q join apih_idx.iniciativas i on i.id = q.id left join hs on hs.ini = q.id cross join apih_idx.resumen_config c
   cross join lateral apih_idx.fila_resumen(q.id, q.lista, i.area, q.j, coalesce(hs.a, '[]'), c.fases, c.fases_prop) f;
  create index resumen_busca_idx on apih_idx.resumen using gin (busca);
  create index resumen_busca_it_idx on apih_idx.resumen using gin (busca_it);
  analyze apih_idx.resumen;
end $$;

-- Corre después de apih_idx_escribir (orden alfabético), así las tablas de iniciativas e hitos ya están al día.
create or replace function apih_idx.al_escribir_resumen() returns trigger language plpgsql security definer set search_path = public as
$$
declare ids text[] := '{}'; v text; cambio boolean := true;
begin
  if tg_op = 'UPDATE' then cambio := (new.lista, new.id) is distinct from (old.lista, old.id) or new.datos <> old.datos or new.area is distinct from old.area; end if;
  if not cambio then return null; end if;
  if tg_op <> 'INSERT' then
    if old.lista in ('APIH_Proyectos', 'APIH_Propuestas') then ids := ids || old.id;
    elsif old.lista = 'APIH_Hitos' then ids := ids || (apih_idx.json_de(old.datos) ->> 'ini'); end if;
  end if;
  if tg_op <> 'DELETE' then
    if new.lista in ('APIH_Proyectos', 'APIH_Propuestas') then ids := ids || new.id;
    elsif new.lista = 'APIH_Hitos' then ids := ids || (apih_idx.json_de(new.datos) ->> 'ini'); end if;
  end if;
  for v in select distinct x from unnest(ids) x where x is not null order by 1 loop perform apih_idx.anotar_resumen(v); end loop;
  if (tg_op <> 'INSERT' and old.lista = 'APIH_Config' and old.id like 'cfg%') or (tg_op <> 'DELETE' and new.lista = 'APIH_Config' and new.id like 'cfg%') then
    begin   -- una configuración partida en trozos no se puede leer hasta escribir el último
      cambio := exists (select 1 from apih_idx.resumen_config c where c.fases is distinct from public.apih_fases(false) or c.fases_prop is distinct from public.apih_fases(true));
    exception when others then cambio := false; end;
    if cambio then perform apih_idx.reconstruir_resumen(); end if;
  end if;
  return null;
end $$;

create or replace function apih_idx.vaciar_resumen() returns trigger language plpgsql security definer set search_path = public as
$$ begin truncate apih_idx.resumen; return null; end $$;

drop trigger if exists apih_idx_resumen on public.registros;
create trigger apih_idx_resumen after insert or update or delete on public.registros for each row execute function apih_idx.al_escribir_resumen();
drop trigger if exists apih_idx_resumen_vaciar on public.registros;
create trigger apih_idx_resumen_vaciar after truncate on public.registros for each statement execute function apih_idx.vaciar_resumen();

revoke all on all tables in schema apih_idx from public, anon, authenticated;
revoke all on all functions in schema apih_idx from public, anon, authenticated;
select apih_idx.reconstruir_resumen();
