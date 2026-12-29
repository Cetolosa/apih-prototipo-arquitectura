-- =====================================================================================
-- APIH Prototipo · Lectura para un millón (B2): apih_lista_portafolio (tabla de Iniciativas, con agrupación, puntaje y días en fase). Sin exponer.
-- Referencia: api/src/commands/listaPortafolio.ts (listaPortafolio) del Corporativo.
-- =====================================================================================

-- ¿quien llama ve este campo de monto?
create or replace function apih_idx.ve_monto(p public.perfiles, p_clave text) returns boolean language sql stable security definer set search_path = public as
$$ select p.rol = 'admin' or p.ve_montos or not exists (select 1 from public.claves_monto where clave = p_clave) $$;
create or replace function apih_idx.sin_montos(p_datos text, p_lista text, p public.perfiles) returns jsonb language sql stable security definer set search_path = public as
$$ select substr(case when p.rol = 'admin' or p.ve_montos then p_datos else public.apih_datos_sin_montos(p_lista, p_datos) end, 4)::jsonb $$;
-- los códigos del filtro por persona (null: no viene)
create or replace function apih_idx.inis_de(f jsonb) returns text[] language plpgsql immutable as
$$ begin
  if jsonb_typeof(f -> 'inis') is distinct from 'array' then return null; end if;
  if jsonb_array_length(f -> 'inis') > 5000 or exists (select 1 from jsonb_array_elements(f -> 'inis') x where jsonb_typeof(x) <> 'string' or length(x #>> '{}') > 100) then
    raise exception 'APIH: filtro de iniciativas no válido' using errcode = '22023';
  end if;
  return array(select jsonb_array_elements_text(f -> 'inis'));
end $$;
create or replace function apih_idx.cursor_de(p_cursor text) returns jsonb language plpgsql immutable as
$$ declare j jsonb; begin
  if coalesce(p_cursor, '') = '' then return null; end if;
  j := p_cursor::jsonb; return case when jsonb_typeof(j) = 'array' then j end;
exception when others then return null; end $$;
-- como JSON.stringify de la pantalla (sin espacios)
create or replace function apih_idx.cursor_a(variadic p jsonb[]) returns text language sql immutable as
$$ select '[' || string_agg(coalesce(x::text, 'null'), ',' order by o) || ']' from unnest(p) with ordinality z(x, o) $$;
-- tolerancia propia de quien lidera (nombre en minúsculas → valor), salvo que la organización la haya fijado
create or replace function apih_idx.umbrales(p_k text) returns jsonb language plpgsql stable security definer set search_path = public as
$$ declare org numeric := public.apih_cfg_num(p_k); begin
  if coalesce(public.apih_cfg() #>> array['fijos', p_k], '') not in ('', '0', 'false') then return '{}'::jsonb; end if;
  return (select coalesce(jsonb_object_agg(z.lider, z.v), '{}') from (
    select distinct on (lower(btrim(pe.nombre))) lower(btrim(pe.nombre)) lider, apih_idx.json_de(r.datos) #> array['v', 'cfg', p_k] v
      from public.perfiles pe left join public.registros r on r.lista = 'APIH_Config' and r.id = 'cfgU:' || pe.email
     where btrim(coalesce(pe.nombre, '')) <> '' order by lower(btrim(pe.nombre)), pe.email) z
   where jsonb_typeof(z.v) = 'number' and (z.v #>> '{}')::numeric <> org);
end $$;
revoke all on all functions in schema apih_idx from public, anon, authenticated;

create or replace function public.apih_lista_portafolio(p_filtros jsonb default '{}'::jsonb, p_cursor text default null, p_limite int default null)
returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  lim int := least(200, greatest(1, coalesce(nullif(p_limite, 0), 100)));
  p public.perfiles; hoy text; s_area text; s_tipo text; s_orden text; s_grupo text; dir int; inis text[]; tsq tsquery; cur jsonb; ve_pres boolean; ve_gas boolean; ve_ben boolean;
  uni text[]; tab text[]; desde text; col text; grupo text := ''; numerico boolean; k record; despues text; cargas text := ''; cap numeric; tol jsonb; org numeric;
  filas jsonb; n int; ultima text; universo jsonb; totales jsonb; total bigint; grupos jsonb;
begin
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  if p.email is null then
    return '{"filas":[],"cursor":null,"total":0,"universo":{"proyectos":0,"propuestas":0,"responsables":[]},"totales":{"presupuesto":{},"gastado":{},"beneficio":{},"avance":0,"atrasados":0}}'::jsonb;
  end if;
  hoy := public.apih_hoy()::text; inis := apih_idx.inis_de(f);
  s_area := apih_idx.texto(f, 'area'); if s_area = 'Todas' then s_area := ''; end if;
  s_tipo := apih_idx.texto(f, 'tipo'); tsq := apih_idx.consulta(apih_idx.texto(f, 'q'));
  s_orden := apih_idx.texto(f, 'orden');
  if s_orden not in ('id', 'titulo', 'lider', 'fase', 'estado', 'rag', 'prioridad', 'avance', 'afase', 'desv', 'hitosn', 'inicioPlan', 'finPlan', 'presupuesto', 'score', 'dfase') then s_orden := 'id'; end if;
  dir := case when f ->> 'dir' ~ '^\s*-1(\.0*)?\s*$' then -1 else 1 end;
  s_grupo := apih_idx.texto(f, 'group');
  if s_grupo = 'area' then grupo := 'left(r.area, 400)'; elsif s_grupo = 'fase' then grupo := 'left(r.fase, 100)'; elsif s_grupo = 'rag' then grupo := 'left(r.rag, 40)';
  elsif s_grupo = 'lider' then grupo := 'left(r.lider, 200)'; elsif s_grupo = 'prioridad' then grupo := 'left(r.prioridad, 40)';
  elsif s_grupo = 'categoria' then grupo := 'left(r.categoria, 100)'; elsif s_grupo = 'estado' then grupo := 'left(r.estado, 40)'; end if;
  ve_pres := apih_idx.ve_monto(p, 'presupuesto'); ve_gas := apih_idx.ve_monto(p, 'gastado'); ve_ben := apih_idx.ve_monto(p, 'beneficio');

  -- universo: lo visible y el filtro global de área y persona; el resto solo acota la tabla
  uni := array[apih_idx.alcance_ini(p)];
  if s_area <> '' then uni := uni || '$3 = any(i.areas_f)'::text; end if;
  if inis is not null then uni := uni || 'r.id = any($4)'::text; end if;
  tab := uni;
  if s_tipo in ('prj', 'prop') then tab := tab || format('r.es_prop = %L::boolean', s_tipo = 'prop'); end if;
  for k in select * from (values ('fase', 'fase'), ('estado', 'estado'), ('rag', 'rag'), ('tini', 'tini'), ('prio', 'prioridad'), ('resp', 'lider')) v(filtro, columna) loop
    if apih_idx.texto(f, k.filtro) <> '' then tab := tab || format('r.%I = %L', k.columna, apih_idx.texto(f, k.filtro)); end if;
  end loop;
  if f -> 'hideDone' = 'true'::jsonb then tab := tab || 'not r.hecho'::text; end if;
  if tsq is not null then tab := tab || format('r.busca @@ %L::tsquery', tsq); end if;
  desde := 'from ' || apih_idx.resumen_desde(p.rol = 'admin') || ' r join apih_idx.iniciativas i on i.id = r.id ';

  col := case s_orden when 'id' then 'r.id' when 'titulo' then 'r.titulo_orden' when 'lider' then 'r.lider' when 'fase' then 'r.fase_n' when 'estado' then 'r.estado_n'
    when 'rag' then 'r.rag_n' when 'prioridad' then 'r.prio_n' when 'avance' then 'r.avance' when 'afase' then 'r.afase' when 'desv' then 'apih_idx.desv(r.fc, r.sube, r.fin_plan, $5)'
    when 'hitosn' then 'r.hitos_r' when 'inicioPlan' then 'r.inicio' when 'finPlan' then 'r.fin' when 'presupuesto' then case when ve_pres then 'r.presupuesto' else '0' end
    when 'dfase' then 'coalesce($5::date - apih_idx.dia(r.desde), 0)' end;
  if s_orden = 'score' then   -- quien ya lleva proyectos suma menos; el retorno, solo si se ven los montos
    cap := greatest(1, round(public.apih_cfg_num('capacidadMax')));
    cargas := ' left join (select r.lider, count(*) n from apih_idx.resumen r join apih_idx.iniciativas i on i.id = r.id where ' || uni[1]
           || ' and not r.es_prop and r.lider <> '''' and i.estado not in (''Finalizado'', ''Cancelado'', ''Stand By'') group by r.lider) l on l.lider = r.lider ';
    col := format($c$case when not r.es_prop or not r.con_score or r.pun_f is null then 0 else apih_idx.redondear((r.pun_f[1] * 30 + r.pun_f[2] * 25
        + %s * 15 + (6 - r.pun_f[3]) * 15 + (case when r.lider = '' then 0 else greatest(0, least(1, 1 - coalesce(l.n, 0)::float8 / %s)) * 5 end) * 10 + (6 - r.pun_f[4]) * 5) / 5) end$c$,
      case when ve_pres then format('(case when r.presupuesto > 0 then greatest(0, least(1, ((%s - r.presupuesto) / r.presupuesto) * 100 / 200)) * 5 else 0 end)', case when ve_ben then 'r.beneficio' else '0' end)
           else '0' end, cap);
  end if;
  numerico := s_orden not in ('id', 'titulo', 'lider', 'inicioPlan', 'finPlan');
  col := case when numerico then '(' || col || ')::float8' else col end;

  cur := apih_idx.cursor_de(p_cursor);
  if cur is not null and (jsonb_array_length(cur) <> case when grupo <> '' then 3 else 2 end or jsonb_typeof(cur -> 0) <> case when numerico then 'number' else 'string' end) then cur := null; end if;
  if cur is not null then
    despues := format('(%s %s $6%s or (%s = $6%s and r.id > $7))', col, case when dir = 1 then '>' else '<' end, case when numerico then '::float8' else '' end, col, case when numerico then '::float8' else '' end);
    if grupo <> '' then despues := format('(%s > $8 collate "C" or (%s = $8 and %s))', grupo, grupo, despues); end if;
  end if;

  execute 'select count(*), coalesce(jsonb_agg(jsonb_build_object(''id'', q.id, ''lista'', q.lista, ''v'', q.v, ''g'', q.g, ''avance'', q.avance, ''desv'', q.desv, ''afase'', q.afase,
             ''listos'', q.listos, ''total'', q.total_hitos, ''proximo'', case when q.prox_id is not null then jsonb_build_object(''id'', q.prox_id, ''nombre'', q.prox_nombre, ''fecha'', q.prox_fecha) end)
             order by q.o), ''[]'')
           from (select *, row_number() over () o from (select r.id, r.lista, r.avance, r.afase, apih_idx.desv(r.fc, r.sube, r.fin_plan, $5) desv, r.listos, r.total_hitos, r.prox_id, r.prox_nombre, r.prox_fecha, '
          || col || ' v, ' || case when grupo <> '' then grupo else '''''' end || ' g ' || desde || cargas || 'where ' || array_to_string(tab || case when despues is not null then array[despues] else '{}'::text[] end, ' and ')
          || ' order by ' || case when grupo <> '' then grupo || ' collate "C", ' else '' end || col || case when dir = 1 then '' else ' desc' end || ', r.id limit ' || (lim + 1) || ') s) q'
    into n, filas using public.apih_tok(p.proyectos), p.areas, s_area, inis, hoy, cur ->> 0, cur ->> 1, cur ->> 2;
  if n > lim then
    filas := filas - lim;
    ultima := case when grupo <> '' then apih_idx.cursor_a(filas -> (lim - 1) -> 'v', filas -> (lim - 1) -> 'id', filas -> (lim - 1) -> 'g')
                   else apih_idx.cursor_a(filas -> (lim - 1) -> 'v', filas -> (lim - 1) -> 'id') end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', e ->> 'id', 'registro', apih_idx.sin_montos(x.datos, x.lista, p), 'calc', jsonb_build_object('avance', e -> 'avance', 'desv', e -> 'desv'),
           'hitos', jsonb_build_object('listos', e -> 'listos', 'total', e -> 'total', 'proximo', e -> 'proximo'), 'afase', e -> 'afase')
           || case when grupo <> '' then jsonb_build_object('grupo', e -> 'g') else '{}'::jsonb end order by o), '[]')
    into filas
    from jsonb_array_elements(filas) with ordinality z(e, o) join public.registros x on x.lista = z.e ->> 'lista' and x.id = z.e ->> 'id';

  execute 'select jsonb_build_object(''proyectos'', count(*) filter (where not r.es_prop), ''propuestas'', count(*) filter (where r.es_prop),
             ''responsables'', coalesce(to_jsonb(array_agg(distinct r.lider order by r.lider) filter (where r.lider <> '''')), ''[]'')) '
          || desde || 'where ' || array_to_string(uni, ' and ')
    into universo using public.apih_tok(p.proyectos), p.areas, s_area, inis;

  -- el pie: montos por moneda, avance promedio de proyectos y atrasados según la tolerancia de quien lidera
  tol := apih_idx.umbrales('tolDesv'); org := public.apih_cfg_num('tolDesv');
  execute 'with t as materialized (select r.id, r.es_prop, r.moneda, r.presupuesto, r.gastado, r.beneficio, r.avance,
             (not r.es_prop and r.cuenta_atraso and apih_idx.desv(r.fc, r.sube, r.fin_plan, $5) > coalesce(($6 ->> lower(btrim(r.lider)))::numeric, $7)) atrasado ' || desde || 'where ' || array_to_string(tab, ' and ') || '),
           m as (select moneda, sum(presupuesto order by id) filter (where presupuesto <> 0) p, sum(gastado order by id) filter (where gastado <> 0 and not es_prop) g,
                        sum(beneficio order by id) filter (where beneficio <> 0) b from t group by moneda)
           select (select count(*) from t), jsonb_build_object(
             ''presupuesto'', coalesce((select jsonb_object_agg(moneda, p) filter (where p is not null and $8) from m), ''{}''),
             ''gastado'', coalesce((select jsonb_object_agg(moneda, g) filter (where g is not null and $9) from m), ''{}''),
             ''beneficio'', coalesce((select jsonb_object_agg(moneda, b) filter (where b is not null and $10) from m), ''{}''),
             ''avance'', coalesce((select apih_idx.redondear(sum(avance order by id) / count(*) * 100) / 100 from t where not es_prop), 0),
             ''atrasados'', (select count(*) from t where atrasado))'
    into total, totales using public.apih_tok(p.proyectos), p.areas, s_area, inis, hoy, tol, org, ve_pres, ve_gas, ve_ben;

  if grupo <> '' then
    execute 'with t as materialized (select r.id, ' || grupo || ' g, r.moneda, r.presupuesto, r.avance_reg ' || desde || 'where ' || array_to_string(tab, ' and ') || '),
             c as (select g, count(*) n, sum(avance_reg order by id) / count(*) avance from t group by g),
             m as (select g, jsonb_object_agg(moneda, p) p from (select g, moneda, sum(presupuesto order by id) p from t where presupuesto <> 0 and $5 group by g, moneda) y group by g)
             select coalesce(jsonb_agg(jsonb_build_object(''g'', c.g, ''n'', c.n, ''presupuesto'', coalesce(m.p, ''{}''), ''avance'', c.avance) order by c.g collate "C"), ''[]'')
               from c left join m using (g)'
      into grupos using public.apih_tok(p.proyectos), p.areas, s_area, inis, ve_pres;
  end if;

  return jsonb_build_object('filas', filas, 'cursor', ultima, 'total', total, 'universo', universo, 'totales', totales)
       || case when grupo <> '' then jsonb_build_object('grupos', grupos) else '{}'::jsonb end;
end $$;
revoke all on function public.apih_lista_portafolio(jsonb, text, int) from public, anon, authenticated;
