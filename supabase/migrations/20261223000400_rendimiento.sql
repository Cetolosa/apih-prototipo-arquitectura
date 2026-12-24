-- Rendimiento, sin cambiar resultados ni permisos:
--  1) apih_email, apih_rol y apih_ve_area pasan de SQL a PL/pgSQL (mismo cuerpo): se llaman miles de veces por carga y así reutilizan su plan.
--  2) apih_calculos_base, apih_trabajo y apih_hallazgos leen hitos y riesgos una vez por llamada, no una vez por iniciativa.
create or replace function public.apih_email() returns text language plpgsql stable security definer set search_path = public as
$$ begin return (
     select coalesce(
     (select s.como from public.sesion_como s join public.perfiles a on a.email = s.admin and a.rol = 'admin' and a.activo
       where s.admin = lower(coalesce(auth.jwt() ->> 'email','')) and s.hasta > now()),
     lower(coalesce(auth.jwt() ->> 'email','')))
   ); end $$;

create or replace function public.apih_rol() returns text language plpgsql stable security definer set search_path = public as
$$ begin return (
     select rol from public.perfiles where email = public.apih_email() and activo
   ); end $$;

create or replace function public.apih_ve_area(a text) returns boolean language plpgsql stable security definer set search_path = public as
$$ begin return (
     select coalesce((select case
                       when p.rol = 'admin' then true
                       when public.apih_restringido(p) then public.apih_areas(a) && public.apih_tok(p.proyectos)
                            or not exists (select 1 from unnest(public.apih_areas(a)) x where x like '@%')
                       else p.app_rol = 'Responsable' or p.ve_todo or cardinality(public.apih_areas(public.apih_area_vis(a))) = 0
                            or 'Transversal' = any(public.apih_areas(a)) or public.apih_areas(a) && p.areas end
                      from public.perfiles p where p.email = public.apih_email() and p.activo), false)
   ); end $$;

CREATE OR REPLACE FUNCTION public.apih_calculos_base()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  hoy date := public.apih_hoy(); fases text[] := array_remove(public.apih_fases(false), 'Cierre');
  ini jsonb := '{}'::jsonb; hit jsonb := '{}'::jsonb; rsk jsonb := '{}'::jsonb;
  r record; j jsonb; i record; ff text[]; ix int; sig jsonb;
  hitos jsonb := '{}'::jsonb;      -- por iniciativa: arreglo de hitos
  riesgos jsonb := '{}'::jsonb;    -- por iniciativa: arreglo de {id, expo, abierto}
  hs jsonb; rs jsonb; abiertas date[]; n_hit int; vivo boolean; hecho boolean; es_prop boolean; fc date; fin_plan date; ds int; tol numeric; umb numeric;
  dsu int; cc2 int; m2 int; ef2 numeric; esp numeric; av numeric; p int; why jsonb; hv int; rc int; exp_ numeric; sumexp numeric; rag text; crit numeric; ti date; tt int; tz int;
begin
  -- 1) hitos (por iniciativa) y su estado
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' loop
    hit := hit || jsonb_build_object(r.id, public.apih_estado_hito(r.j, hoy));
    hitos := jsonb_set(hitos, array[coalesce(r.j ->> 'ini', '')], coalesce(hitos -> coalesce(r.j ->> 'ini', ''), '[]'::jsonb) || jsonb_build_array(r.j), true);
  end loop;
  -- 2) riesgos: se calculan con el umbral de su iniciativa (después de leer las iniciativas)
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into riesgos from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(zv order by zn) za from (select row_number() over () zn, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
  -- 3) iniciativas
  for i in select lista, id, substr(datos, 4)::jsonb j from public.registros_v where lista in ('APIH_Proyectos', 'APIH_Propuestas') and left(substr(datos, 4), 1) = '{' loop
    j := i.j; es_prop := j ->> 'tipo' = 'Propuesta' or i.lista = 'APIH_Propuestas';
    hecho := j ->> 'estado' = any (case when es_prop then array['Aprobada','Rechazada','Retirada'] else array['Finalizado','Cancelado'] end);
    vivo := not hecho and coalesce(j ->> 'estado', '') <> 'Stand By';
    hs := coalesce(hitos -> i.id, '[]'::jsonb);
    tol := public.apih_umbral(j, 'tolDesv'); umb := public.apih_umbral(j, 'umbralCritico');
    -- fin proyectado
    fin_plan := public.apih_fecha(j, 'finPlan');
    if j ->> 'estado' = 'Finalizado' then fc := coalesce(public.apih_fecha(j, 'finReal'), public.apih_fecha(j, 'finEst'), fin_plan);
    else
      fc := coalesce(case when public.apih_vacio(j, 'finEst') then null else public.apih_fecha(j, 'finEst') end, fin_plan);
      select max(public.apih_fecha(h, 'fecha')) into ti from jsonb_array_elements(hs) h where h ->> 'completado' is distinct from 'true';
      if ti is not null and (j ->> 'fase') = any (fases) and (fc is null or ti > fc) then fc := ti; end if;
      if vivo and (j ->> 'fase') = any (fases) and public.apih_num(j, 'avance') < 100 and (fc is null or fc < hoy) then fc := hoy; end if;
    end if;
    ds := case when fin_plan is not null and fc is not null then greatest(0, fc - fin_plan) else 0 end;
    -- avance esperado (lineal)
    ti := public.apih_fecha(j, 'inicioPlan');
    esp := case when ti is null or fin_plan is null then 0
                else greatest(0, least(100, (hoy - ti)::numeric / greatest(1, fin_plan - ti) * 100)) end;
    dsu := case when public.apih_vacio(j, 'actualizada') then 999 else hoy - public.apih_fecha(j, 'actualizada') end;
    select count(*) into hv from jsonb_array_elements(hs) h where h ->> 'completado' is distinct from 'true' and public.apih_fecha(h, 'fecha') < hoy;
    -- riesgos de la iniciativa
    select coalesce(sum(public.apih_num(x.j, 'prob') * public.apih_num(x.j, 'imp')) filter (where x.j ->> 'estado' is distinct from 'Cerrado'), 0),
           count(*) filter (where x.j ->> 'estado' is distinct from 'Cerrado' and public.apih_num(x.j, 'prob') * public.apih_num(x.j, 'imp') >= umb)
      into sumexp, rc
      from (select ze j from jsonb_array_elements(coalesce(riesgos -> i.id, '[]'::jsonb)) ze) x;
    -- semáforo sugerido
    p := 0; why := '[]'::jsonb;
    if ds > 30 then p := p + 2; why := why || to_jsonb('desviación de ' || ds || ' d');
    elsif ds > tol then p := p + 1; why := why || to_jsonb('desviación de ' || ds || ' d'); end if;
    if hv >= 2 then p := p + 2; why := why || to_jsonb(hv || ' hitos vencidos');
    elsif hv = 1 then p := p + 1; why := why || to_jsonb('1 hito vencido'::text); end if;
    if rc > 0 then p := p + 2; why := why || to_jsonb(rc || ' riesgo(s) crítico(s)'); end if;
    av := public.apih_num(j, 'avance');
    if (j ->> 'fase') = any (fases) and esp - av > 25 then p := p + 1; why := why || to_jsonb('avance bajo lo esperado'::text); end if;
    if vivo and (j ->> 'fase') = any (fases) and dsu > public.apih_umbral(j, 'diasSinUpdate') * 2 then p := p + 1; why := why || to_jsonb('sin actualización'::text); end if;
    rag := case when p >= 4 then 'Rojo' when p >= 2 then 'Ámbar' else 'Verde' end;
    crit := (case j ->> 'rag' when 'Rojo' then 40 when 'Ámbar' then 20 else 0 end) + least(30, ds / 2.0) + sumexp / 2
            + (case j ->> 'prioridad' when 'Alta' then 12 when 'Media' then 6 else 0 end) + hv * 4;
    -- compuertas del siguiente paso: próxima fase; si no hay, aprobar (propuesta) o completar (proyecto)
    ff := public.apih_fases(es_prop); ix := array_position(ff, j ->> 'fase');
    sig := case when hecho then '[]'::jsonb
                when ix is not null and ix < cardinality(ff) then public.apih_compuertas(i.id, ff[ix + 1])
                when es_prop then public.apih_compuertas_aprobar(i.id)
                else public.apih_compuertas(i.id, 'Cierre') end;
    cc2 := case when es_prop then 0 else public.apih_avance_calc(j, i.id) end;
    m2 := case when not es_prop and jsonb_typeof(j -> 'avanceManual') = 'number' then greatest(0, least(100, round((j ->> 'avanceManual')::numeric)))::int end;
    ef2 := case when es_prop then public.apih_num(j, 'avance') when j ->> 'estado' = 'Finalizado' then 100 else coalesce(m2, cc2) end;
    ini := ini || jsonb_build_object(i.id, jsonb_build_object('sig', sig, 'avance', ef2, 'avanceCalc', cc2, 'avanceManual', m2,
      'fasesFechas', j -> 'fasesFechas', 'inicioPlan', j -> 'inicioPlan', 'finPlan', j -> 'finPlan',
      'ventanas', case when es_prop then public.apih_ventanas(j, i.id, true) else public.apih_ventanas(j, i.id, false) end,
      'forecast', fc, 'desv', ds, 'atrasado', (vivo and (j ->> 'fase') = any (fases) and ds > tol), 'esperado', esp,
      'roi', case when public.apih_num(j, 'presupuesto') > 0 then ((public.apih_num(j, 'beneficio') - public.apih_num(j, 'presupuesto')) / public.apih_num(j, 'presupuesto')) * 100 end,
      'rag', jsonb_build_object('rag', rag, 'why', why), 'crit', crit, 'dsu', dsu, 'hv', hv, 'umbral', umb, 'tol', tol,
      'compl', public.apih_completitud(j, jsonb_array_length(hs) > 0)));
  end loop;
  -- 4) riesgos con su exposición y nivel (umbral de la iniciativa; si no existe, el de la organización)
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' loop
    umb := coalesce((ini -> (r.j ->> 'ini') ->> 'umbral')::numeric, public.apih_num(public.apih_cfg(), 'umbralCritico'));
    exp_ := public.apih_num(r.j, 'prob') * public.apih_num(r.j, 'imp');
    rsk := rsk || jsonb_build_object(r.id, jsonb_build_object('expo', exp_, 'nivel', public.apih_nivel_riesgo(exp_, umb),
                                      'critico', (r.j ->> 'estado' is distinct from 'Cerrado' and exp_ >= umb)));
  end loop;
  return jsonb_build_object('hoy', hoy, 'ini', ini, 'hitos', hit, 'riesgos', rsk);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_trabajo()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare hm jsonb; rm jsonb;   -- hitos y riesgos por iniciativa, leídos una sola vez
 hoy date := public.apih_hoy(); calc jsonb; per public.perfiles; me text; r record; h record; x jsonb; ci jsonb; out jsonb; sen jsonb := '{}'::jsonb; items jsonb := '[]'::jsonb;
  dv numeric; ven jsonb; rk jsonb; pres numeric; gas numeric; gp int; av int; umb numeric; dsu numeric; f text; j jsonb; ini jsonb := '{}'::jsonb;
begin
  if public.apih_rol() is null then return jsonb_build_object('senales', '{}'::jsonb, 'trabajo', '[]'::jsonb); end if;
  calc := public.apih_calculos_base();
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into hm from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(zv order by zn) za from (select row_number() over () zn, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into rm from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(jsonb_build_object('id', id, 'x', zv) order by zn) za from (select row_number() over () zn, id, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
  select * into per from public.perfiles where email = public.apih_email();
  me := coalesce(nullif(per.nombre, ''), per.email, '');
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista in ('APIH_Proyectos','APIH_Propuestas') and left(substr(datos, 4), 1) = '{' loop
    ini := ini || jsonb_build_object(r.id, r.j);
  end loop;
  -- señales por iniciativa
  for r in select key id, value j from jsonb_each(ini) loop
    out := '[]'::jsonb; ci := coalesce(calc -> 'ini' -> r.id, '{}'::jsonb);
    dv := coalesce((ci ->> 'desv')::numeric, 0);
    if dv > 0 then out := out || jsonb_build_object('bad', true, 't', 'Atrasado ' || dv || ' d.', 'd', 'Termina el ' || public.apih_fmt_d(ci ->> 'forecast') || '; el plan decía ' || public.apih_fmt_d(r.j ->> 'finPlan') || '.'); end if;
    select coalesce(jsonb_agg(q.h order by q.h ->> 'fecha'), '[]'::jsonb) into ven from (select ze h from jsonb_array_elements(coalesce(hm -> r.id, '[]'::jsonb)) ze) q
      where q.h ->> 'ini' = r.id and coalesce((q.h ->> 'completado')::boolean, false) = false and coalesce(q.h ->> 'fecha', '') <> '' and (q.h ->> 'fecha') < hoy::text;
    if jsonb_array_length(ven) > 0 then
      out := out || jsonb_build_object('bad', true, 't', jsonb_array_length(ven) || case when jsonb_array_length(ven) = 1 then ' hito vencido:' else ' hitos vencidos:' end,
        'd', (select string_agg((v ->> 'nombre') || ' (' || (hoy - (v ->> 'fecha')::date) || ' d)', ', ' order by n) from jsonb_array_elements(ven) with ordinality e(v, n) where n <= 2)
             || case when jsonb_array_length(ven) > 2 then ' y ' || (jsonb_array_length(ven) - 2) || ' más.' else '.' end);
    end if;
    select coalesce(jsonb_agg(q.x order by q.id), '[]'::jsonb) into rk from (select ze ->> 'id' id, ze -> 'x' x from jsonb_array_elements(coalesce(rm -> r.id, '[]'::jsonb)) ze) q
      where q.x ->> 'ini' = r.id and coalesce((calc -> 'riesgos' -> q.id ->> 'critico')::boolean, false) and btrim(coalesce(q.x ->> 'mit', '')) = '';
    if jsonb_array_length(rk) > 0 then
      out := out || jsonb_build_object('bad', true, 't', jsonb_array_length(rk) || case when jsonb_array_length(rk) = 1 then ' riesgo crítico sin mitigación:' else ' riesgos críticos sin mitigación:' end,
        'd', left(coalesce(nullif(rk -> 0 ->> 'desc', ''), rk -> 0 ->> 'id'), 60) || case when jsonb_array_length(rk) > 1 then ' y ' || (jsonb_array_length(rk) - 1) || ' más.' else '.' end);
    end if;
    pres := public.apih_num(r.j, 'presupuesto');
    gas := case when coalesce(r.j ->> 'gastado', '') ~ '^-?\d+(\.\d+)?$' then (r.j ->> 'gastado')::numeric end;
    if pres > 0 and gas is not null then
      gp := round(gas / pres * 100); av := round(coalesce((ci ->> 'avance')::numeric, (r.j ->> 'avance')::numeric, 0));
      out := out || jsonb_build_object('bad', gp > av + 10, 't', 'Gasto ' || gp || ' %', 'd', 'con ' || av || ' % de avance.');
    end if;
    if not exists (select 1 from jsonb_array_elements(out) e where (e ->> 'bad')::boolean) then out := jsonb_build_array(jsonb_build_object('bad', false, 't', 'Sin señales de alerta.', 'd', '')) || out; end if;
    sen := sen || jsonb_build_object(r.id, out);
  end loop;
  -- Mi trabajo (lo vencido y lo que vence en 14 días)
  for h in select substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' loop
    j := ini -> (h.x ->> 'ini'); f := h.x ->> 'fecha';
    if j is null or j ->> 'tipo' = 'Propuesta' or j ->> 'estado' in ('Stand By','Finalizado','Cancelado') or j ->> 'lider' is distinct from me or coalesce(h.x ->> 'completado', '') = 'true' then continue; end if;
    if coalesce(f, '') <> '' and f::date - hoy <= 14 then items := items || jsonb_build_object('k','hito','id',h.x->>'id','t',h.x->>'nombre','s',j->>'titulo','when',f,'over',f::date < hoy,'ic','flag','ini',h.x->>'ini','areaFiltro',true); end if;
  end loop;
  for r in select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' loop
    if (ini -> (r.x ->> 'ini') ->> 'estado') = 'Stand By' then continue; end if; f := r.x ->> 'fRev';
    if r.x ->> 'dueno' = me and r.x ->> 'estado' is distinct from 'Cerrado' and coalesce(f, '') <> '' and f::date - hoy <= 14 then
      items := items || jsonb_build_object('k','risk','id',r.id,'t','Revisar riesgo: ' || (r.x->>'desc'),'s',coalesce(ini -> (r.x->>'ini') ->> 'titulo','—'),'when',f,'over',f::date < hoy,'ic','shield','ini',r.x->>'ini'); end if;
  end loop;
  for r in select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Decisiones' and left(substr(datos, 4), 1) = '{' loop
    if (ini -> (r.x ->> 'ini') ->> 'estado') = 'Stand By' then continue; end if; f := r.x ->> 'limite';
    if r.x ->> 'estado' = 'Pendiente' and r.x ->> 'solicita' = me and coalesce(f, '') <> '' and f::date - hoy <= 14 then
      items := items || jsonb_build_object('k','dec','id',r.id,'t','Decisión: ' || (r.x->>'titulo'),'s',case when r.x->>'ini' is null then '' else coalesce(ini -> (r.x->>'ini') ->> 'titulo','—') end,'when',f,'over',f::date < hoy,'ic','gavel','ini',r.x->>'ini'); end if;
  end loop;
  for r in select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Comites' and left(substr(datos, 4), 1) = '{' loop
    for x in select jsonb_build_object('a', a, 'tp', tp) from (select a, 'Acción' tp from jsonb_array_elements(case when jsonb_typeof(r.x->'acciones')='array' then r.x->'acciones' else '[]' end) a
                                                           union all select a, 'Compromiso' from jsonb_array_elements(case when jsonb_typeof(r.x->'compromisos')='array' then r.x->'compromisos' else '[]' end) a) q loop
      f := x -> 'a' ->> 'limite';
      if jsonb_typeof(x -> 'a') = 'object' and x -> 'a' ->> 'resp' = me and x -> 'a' ->> 'estado' in ('Abierta','Abierto') and coalesce(f, '') <> '' and f::date - hoy <= 14 then
        items := items || jsonb_build_object('k','acc','id',x->'a'->>'id','t',(x->>'tp') || ': ' || (x->'a'->>'texto'),'s',case when x->'a'->>'ini' is null then r.x->>'nombre' else coalesce(ini -> (x->'a'->>'ini') ->> 'titulo','—') end,'when',f,'over',f::date < hoy,'ic','check','ini',x->'a'->>'ini'); end if;
    end loop;
  end loop;
  for r in select id, substr(datos, 4)::jsonb x from public.registros_v where lista = 'APIH_Compromisos' and left(substr(datos, 4), 1) = '{' loop
    if (ini -> (r.x ->> 'ini') ->> 'estado') = 'Stand By' then continue; end if; f := r.x ->> 'limite';
    if r.x ->> 'resp' = me and r.x ->> 'estado' = 'Abierto' and coalesce(f, '') <> '' and f::date - hoy <= 14 then
      items := items || jsonb_build_object('k','acu','id',r.id,'t','Compromiso: ' || (r.x->>'texto'),'s',case when r.x->>'ini' is null then coalesce(r.x->>'tema','General') else coalesce(ini -> (r.x->>'ini') ->> 'titulo','—') end,'when',f,'over',f::date < hoy,'ic','check','ini',r.x->>'ini'); end if;
  end loop;
  for r in select key id, value j from jsonb_each(ini) loop
    if r.j ->> 'lider' is distinct from me or r.j ->> 'estado' in ('Stand By','Finalizado','Cancelado','Aprobada','Rechazada','Retirada') or coalesce(r.j ->> 'fase', '') not in ('Planificación','Ejecución','Transición') then continue; end if;
    umb := public.apih_umbral(r.j, 'diasSinUpdate'); dsu := coalesce((calc -> 'ini' -> r.id ->> 'dsu')::numeric, 999);
    if dsu > umb then items := items || jsonb_build_object('k','upd','id',r.id,'t','Actualizar avance (hace ' || dsu || ' d)','s',r.j->>'titulo',
      'when', case when coalesce(r.j->>'actualizada','') <> '' then (left(r.j->>'actualizada', 10)::date + umb::int)::text else hoy::text end,'over',true,'ic','refresh','ini',r.id,'areaFiltro',true); end if;
  end loop;
  select coalesce(jsonb_agg(e order by e ->> 'when'), '[]'::jsonb) into items from jsonb_array_elements(items) e;
  return jsonb_build_object('senales', sen, 'trabajo', items);
end $function$;

CREATE OR REPLACE FUNCTION public.apih_hallazgos(c jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare hm jsonb; rm jsonb;   -- hitos y riesgos por iniciativa, leídos una sola vez

  hoy date := public.apih_hoy(); cfg jsonb := public.apih_cfg();
  cap int := greatest(1, coalesce(nullif(cfg ->> 'capacidadMax', '')::numeric, 5)::int); esc int := coalesce(nullif(cfg ->> 'decEscalaDias', '')::int, 7);
  M jsonb := '{}'::jsonb;            -- id -> iniciativa (con _prop)
  ids text[] := '{}'; r record; j jsonb; k text; x jsonb; ci jsonb;
  out jsonb := '[]'::jsonb; pun jsonb := '{}'::jsonb;
  vivo boolean; es_prop boolean; hecho boolean; sb boolean;
  carga jsonb := '{}'::jsonb;        -- líder -> [ids de proyectos vivos en fases activas]
  nl int; tol numeric; thr numeric; d int; sug text; fc date; fp date; b jsonb; pv numeric; ev numeric; ac numeric; spi numeric; cpi numeric; dfin int;
  hv jsonb; nhv int; mx int; du int; why text[]; rc int; e numeric; dep text; dj jsonb; ii text;
  amb numeric; roj numeric; dias int; falta text[]; pq int; fq int; py int; fy int; fe date; cnt int;
  cand record; semm jsonb := '{}'::jsonb; camm jsonb := '{}'::jsonb; per public.perfiles; evmm jsonb := '{}'::jsonb; em jsonb; mov int; nue int; bh jsonb;
begin
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into hm from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(zv order by zn) za from (select row_number() over () zn, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into rm from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(jsonb_build_object('id', id, 'x', zv) order by zn) za from (select row_number() over () zn, id, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
  -- iniciativas visibles para quien llama
  for r in select lista, id, substr(datos, 4)::jsonb j from public.registros_v where lista in ('APIH_Proyectos', 'APIH_Propuestas') and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j || jsonb_build_object('_prop', (r.j ->> 'tipo' = 'Propuesta' or r.lista = 'APIH_Propuestas'));
    M := M || jsonb_build_object(r.id, j); ids := ids || r.id;
  end loop;
  -- vivo = no finalizada y no en Stand By
  -- carga por líder (proyectos vivos en fases activas)
  foreach k in array ids loop
    j := M -> k;
    if not (j ->> '_prop')::boolean and j ->> 'estado' not in ('Finalizado', 'Cancelado', 'Stand By') and (j ->> 'fase') = any (array['Planificación', 'Ejecución', 'Transición']) and coalesce(j ->> 'lider', '') <> '' then
      carga := jsonb_set(carga, array[j ->> 'lider'], coalesce(carga -> (j ->> 'lider'), '[]'::jsonb) || to_jsonb(k), true); end if;
  end loop;

  -- puntaje de las propuestas evaluadas
  foreach k in array ids loop
    j := M -> k;
    if (j ->> '_prop')::boolean and jsonb_typeof(j -> 'score') = 'object' then
      select count(*) into nl from jsonb_each(M) q where not (q.value ->> '_prop')::boolean and q.value ->> 'estado' not in ('Finalizado', 'Cancelado', 'Stand By') and coalesce(q.value ->> 'lider', '') <> '' and q.value ->> 'lider' = j ->> 'lider';
      pun := pun || jsonb_build_object(k, public.apih_puntaje(j, nullif(c -> 'ini' -> k ->> 'roi', '')::numeric, nl, cap));
    end if;
  end loop;

  -- valor ganado contra la línea base congelada (SPI, CPI, desvío del fin y cambios de hitos)
  foreach k in array ids loop
    j := M -> k; b := j -> 'base'; ci := c -> 'ini' -> k;
    continue when (j ->> '_prop')::boolean or ci is null or jsonb_typeof(b) <> 'object' or not (public.apih_num(b, 'pres') > 0) or public.apih_vacio(b, 'inicio') or public.apih_vacio(b, 'fin');
    pv := public.apih_num(b, 'pres') * greatest(0, least(1, (hoy - public.apih_fecha(b, 'inicio'))::numeric / greatest(1, public.apih_fecha(b, 'fin') - public.apih_fecha(b, 'inicio'))));
    ev := public.apih_num(b, 'pres') * coalesce((ci ->> 'avance')::numeric, 0) / 100; ac := public.apih_num(j, 'gastado');
    bh := case when jsonb_typeof(b -> 'hitos') = 'array' then b -> 'hitos' else '[]'::jsonb end;
    select count(*) filter (where o is not null and public.apih_fecha(h, 'fecha') > public.apih_fecha(o, 'fecha')), count(*) filter (where o is null) into mov, nue
      from (select h, (select ob from jsonb_array_elements(bh) ob where ob ->> 'id' = h ->> 'id' limit 1) o
              from (select ze h from jsonb_array_elements(coalesce(hm -> k, '[]'::jsonb)) ze) q where h ->> 'ini' = k) t;
    evmm := evmm || jsonb_build_object(k, jsonb_build_object('pv', pv, 'ev', ev, 'ac', ac, 'spi', case when pv > 0 then ev / pv end, 'cpi', case when ac > 0 then ev / ac end,
        'dfin', nullif(ci ->> 'forecast', '')::date - public.apih_fecha(b, 'fin'), 'movidos', mov, 'nuevos', nue));
  end loop;

  -- ===== Reglas PMO =====
  foreach k in array ids loop
    j := M -> k; es_prop := (j ->> '_prop')::boolean; continue when es_prop;
    hecho := j ->> 'estado' in ('Finalizado', 'Cancelado'); sb := j ->> 'estado' = 'Stand By'; continue when sb;
    ci := c -> 'ini' -> k; continue when ci is null;
    if not hecho and j ->> 'estado' = 'En curso' and (j ->> 'fase') = any (array['Planificación', 'Ejecución', 'Transición']) then
      d := coalesce((ci ->> 'desv')::int, 0); tol := public.apih_umbral(j, 'tolDesv');
      if d > tol then
        sug := ci -> 'rag' ->> 'rag';
        out := out || public.apih_hf('PMO', 'Proyecto atrasado', case when d > 30 then 3 else 2 end, k, jsonb_build_array(k),
          (j ->> 'titulo') || ' está atrasado (+' || d || ' d)',
          'Fin plan ' || public.apih_fd(public.apih_fecha(j, 'finPlan')) || ', proyectado ' || public.apih_fd(nullif(ci ->> 'forecast', '')::date) || '. Avance ' || public.apih_pct((ci ->> 'avance')::numeric) || ' vs ' || public.apih_pct((ci ->> 'esperado')::numeric) || ' esperado.',
          case when j ->> 'rag' is distinct from sug then jsonb_build_array(jsonb_build_object('t', 'Marcar RAG ' || sug, 'a', 'fxrag', 'id', k, 'rag', sug))
               else jsonb_build_array(jsonb_build_object('t', 'Crear acción de recuperación', 'a', 'fxacc', 'id', k)) end);
      end if;
      em := evmm -> k;
      if em is not null then
        spi := nullif(em ->> 'spi', '')::numeric; cpi := nullif(em ->> 'cpi', '')::numeric; dfin := (em ->> 'dfin')::int;
        if (spi is not null and spi < .85) or (cpi is not null and cpi < .85) then
          out := out || public.apih_hf('PMO', 'Desempeño vs línea base', case when (spi is not null and spi < .7) or (cpi is not null and cpi < .7) then 3 else 2 end, k, jsonb_build_array(k),
            (j ->> 'titulo') || ': desempeño bajo la línea base',
            'SPI ' || coalesce(to_char(spi, 'FM990.00'), '—') || ' · CPI ' || coalesce(to_char(cpi, 'FM990.00'), '—') || ' · ' || case when dfin > 0 then '+' || dfin || ' d' else 'sin atraso' end || ' vs fin base.',
            jsonb_build_array(jsonb_build_object('t', 'Abrir proyecto', 'a', 'fxsel', 'id', k)));
        end if;
      end if;
      du := coalesce((ci ->> 'dsu')::int, 999); thr := public.apih_umbral(j, 'diasSinUpdate');
      if du > thr then
        out := out || public.apih_hf('PMO', 'Sin actualización', case when du > thr * 2 then 2 else 1 end, k, jsonb_build_array(k),
          (j ->> 'titulo') || ' sin actualización hace ' || du || ' d',
          'Última actualización: ' || public.apih_fd(public.apih_fecha(j, 'actualizada')) || '. Responsable: ' || coalesce(j ->> 'lider', '') || '. Umbral: ' || thr::int || ' d.',
          jsonb_build_array(jsonb_build_object('t', 'Solicitar actualización', 'a', 'fxnudge', 'id', k)));
      end if;
    end if;
    if j ->> 'estado' = 'Pausado' and not public.apih_vacio(j, 'estadoRev') and public.apih_fecha(j, 'estadoRev') < hoy then
      out := out || public.apih_hf('PMO', 'Proyecto atrasado', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ': revisión de “Pausado” vencida (' || public.apih_fd(public.apih_fecha(j, 'estadoRev')) || ')',
        'Motivo: ' || coalesce(nullif(j ->> 'estadoMotivo', ''), '—') || '. Decidir si se reanuda o se cancela.', jsonb_build_array(jsonb_build_object('t', 'Abrir proyecto', 'a', 'fxsel', 'id', k)));
    end if;
    if not hecho and j ->> 'estado' = 'En curso' then
      select coalesce(jsonb_agg(h order by h ->> 'fecha', h ->> 'id'), '[]'::jsonb) into hv
        from (select ze h from jsonb_array_elements(coalesce(hm -> k, '[]'::jsonb)) ze) q
       where h ->> 'ini' = k and h ->> 'completado' is distinct from 'true' and public.apih_fecha(h, 'fecha') < hoy;
      nhv := jsonb_array_length(hv);
      if nhv > 0 then
        mx := hoy - public.apih_fecha(hv -> 0, 'fecha');
        out := out || public.apih_hf('PMO', 'Hito vencido', case when mx > 30 or nhv > 2 then 3 else 2 end, k, jsonb_build_array(k),
          nhv || ' hito(s) vencido(s) en ' || (j ->> 'titulo'),
          (select string_agg('“' || (h ->> 'nombre') || '” (' || public.apih_fd(public.apih_fecha(h, 'fecha')) || ', hace ' || (hoy - public.apih_fecha(h, 'fecha')) || ' d)', '; ') from (select h from jsonb_array_elements(hv) h limit 3) t3) || case when nhv > 3 then '…' else '' end,
          jsonb_build_array(jsonb_build_object('t', 'Replanificar primer hito', 'a', 'fxhito', 'id', hv -> 0 ->> 'id'), jsonb_build_object('t', 'Marcar completado', 'a', 'fxdone', 'id', hv -> 0 ->> 'id')));
      end if;
    end if;
  end loop;
  -- decisiones vencidas y escaladas
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Decisiones' and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j; continue when j ->> 'estado' is distinct from 'Pendiente' or public.apih_vacio(j, 'limite');
    continue when coalesce(j ->> 'ini', '') <> '' and not (M ? (j ->> 'ini'));
    d := hoy - public.apih_fecha(j, 'limite');
    if d > 0 then
      out := out || public.apih_hf('PMO', 'Decisión vencida', 2, j ->> 'ini', case when coalesce(j ->> 'ini', '') <> '' then jsonb_build_array(j ->> 'ini') else '[]'::jsonb end,
        'Decisión vencida hace ' || d || ' d: ' || coalesce(j ->> 'titulo', ''), coalesce(j ->> 'tipo', '') || ' · solicitada por ' || coalesce(j ->> 'solicita', '') || '. Debe resolverse en comité.',
        jsonb_build_array(jsonb_build_object('t', 'Resolver ahora', 'a', 'resolvedec', 'id', r.id)));
    end if;
  end loop;
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Decisiones' and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j; continue when j ->> 'estado' is distinct from 'Pendiente' or public.apih_vacio(j, 'limite');
    continue when coalesce(j ->> 'ini', '') <> '' and not (M ? (j ->> 'ini'));
    d := hoy - public.apih_fecha(j, 'limite');
    if d > esc then
      out := out || public.apih_hf('PMO', 'Decisión escalada', 3, j ->> 'ini', case when coalesce(j ->> 'ini', '') <> '' then jsonb_build_array(j ->> 'ini') else '[]'::jsonb end,
        'Decisión escalada (' || d || ' d de atraso): ' || coalesce(j ->> 'titulo', ''), 'Superó el plazo de escalamiento (' || esc || ' d). Requiere resolución del rol Administra.',
        jsonb_build_array(jsonb_build_object('t', 'Resolver ahora', 'a', 'resolvedec', 'id', r.id)));
    end if;
  end loop;

  -- ===== Reglas de riesgos =====
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' order by id loop
    j := r.j; continue when j ->> 'estado' = 'Cerrado';
    if M ? (j ->> 'ini') then
      x := M -> (j ->> 'ini'); continue when x ->> 'estado' in ('Finalizado', 'Cancelado', 'Aprobada', 'Rechazada', 'Retirada', 'Stand By'); end if;
    e := coalesce((c -> 'riesgos' -> r.id ->> 'expo')::numeric, 0); ii := j ->> 'ini';
    if coalesce((c -> 'riesgos' -> r.id ->> 'critico')::boolean, false) then
      out := out || public.apih_hf('Riesgos', 'Impacto alto + Probabilidad alta', 3, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Riesgo crítico (' || e::int || '): ' || coalesce(j ->> 'desc', ''), 'Impacto ' || (j ->> 'imp') || '/5 · Probabilidad ' || (j ->> 'prob') || '/5 · ' || coalesce(j ->> 'estado', '') || '. Dueño: ' || coalesce(nullif(j ->> 'dueno', ''), 'sin dueño') || '.',
        jsonb_build_array(jsonb_build_object('t', 'Ver riesgo', 'a', 'fxrisk', 'id', r.id)), r.id);
    elsif public.apih_num(j, 'imp') >= 4 then
      out := out || public.apih_hf('Riesgos', 'Impacto alto', 2, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Impacto alto: ' || coalesce(j ->> 'desc', ''), 'Impacto ' || (j ->> 'imp') || '/5 con probabilidad ' || (j ->> 'prob') || '/5 (exposición ' || e::int || ').',
        jsonb_build_array(jsonb_build_object('t', 'Ver riesgo', 'a', 'fxrisk', 'id', r.id)), r.id);
    elsif public.apih_num(j, 'prob') >= 4 then
      out := out || public.apih_hf('Riesgos', 'Probabilidad alta', 2, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Probabilidad alta: ' || coalesce(j ->> 'desc', ''), 'Probabilidad ' || (j ->> 'prob') || '/5 con impacto ' || (j ->> 'imp') || '/5 (exposición ' || e::int || ').',
        jsonb_build_array(jsonb_build_object('t', 'Ver riesgo', 'a', 'fxrisk', 'id', r.id)), r.id);
    end if;
    if e >= 10 and public.apih_vacio(j, 'mit') then
      out := out || public.apih_hf('Riesgos', 'Sin plan de mitigación', 2, ii, case when M ? ii then jsonb_build_array(ii) else '[]'::jsonb end,
        'Sin mitigación definida: ' || coalesce(j ->> 'desc', ''), 'Exposición ' || e::int || '. Define plan y dueño.',
        jsonb_build_array(jsonb_build_object('t', 'Definir mitigación', 'a', 'fxrisk', 'id', r.id)), r.id);
    end if;
  end loop;
  -- dependencias críticas
  foreach k in array ids loop
    j := M -> k; continue when (j ->> '_prop')::boolean or j ->> 'estado' in ('Finalizado', 'Cancelado', 'Stand By') or jsonb_typeof(j -> 'deps') <> 'array';
    for dep in select jsonb_array_elements_text(j -> 'deps') loop
      continue when not (M ? dep); dj := M -> dep;
      continue when dj ->> 'estado' in (case when (dj ->> '_prop')::boolean then 'Aprobada' else 'Finalizado' end, case when (dj ->> '_prop')::boolean then 'Rechazada' else 'Cancelado' end, 'Retirada', 'Stand By');
      why := '{}';
      if dj ->> 'rag' = 'Rojo' then why := array_append(why, ('RAG Rojo')::text); end if;
      if coalesce((c -> 'ini' -> dep ->> 'atrasado')::boolean, false) then why := array_append(why, (('atrasada +' || coalesce(c -> 'ini' -> dep ->> 'desv', '0') || ' d'))::text); end if;
      select count(*) into rc from jsonb_array_elements(coalesce(rm -> dep, '[]'::jsonb)) ze where coalesce((c -> 'riesgos' -> (ze ->> 'id') ->> 'critico')::boolean, false);
      if rc > 0 then why := array_append(why, ((rc || ' riesgo(s) crítico(s)'))::text); end if;
      if coalesce(array_length(why, 1), 0) > 0 then
        out := out || public.apih_hf('Riesgos', 'Dependencias críticas', case when array_length(why, 1) > 1 then 3 else 2 end, k, jsonb_build_array(k),
          (j ->> 'titulo') || ' depende de ' || (dj ->> 'titulo') || ' (' || array_to_string(why, ', ') || ')',
          'Fin proyectado de la predecesora: ' || public.apih_fd(nullif(c -> 'ini' -> dep ->> 'forecast', '')::date) || '. Un retraso se propaga a ' || (j ->> 'titulo') || '.',
          jsonb_build_array(jsonb_build_object('t', 'Registrar riesgo de dependencia', 'a', 'fxdeprisk', 'id', k, 'dep', dep)));
      end if;
    end loop;
  end loop;

  -- ===== Reglas de roadmap =====
  for r in select key l, value a from jsonb_each(carga) order by key loop
    if jsonb_array_length(r.a) > cap then
      out := out || public.apih_hf('Roadmap', 'Sobrecarga de líder', 2, null, r.a, r.l || ' lidera ' || jsonb_array_length(r.a) || ' proyectos activos (capacidad ' || cap || ')',
        (select string_agg(M -> t ->> 'titulo', ' · ') from jsonb_array_elements_text(r.a) t), jsonb_build_array(jsonb_build_object('t', 'Priorizar cierres', 'a', 'go', 'v', 'portfolio')));
    end if;
  end loop;
  foreach k in array ids loop
    j := M -> k; continue when (j ->> '_prop')::boolean or j ->> 'estado' in ('Finalizado', 'Cancelado', 'Stand By'); ci := c -> 'ini' -> k;
    if jsonb_typeof(j -> 'deps') = 'array' and not public.apih_vacio(j, 'inicioPlan') then
      for dep in select jsonb_array_elements_text(j -> 'deps') loop
        continue when not (M ? dep); dj := M -> dep;
        continue when dj ->> 'estado' in ('Finalizado', 'Cancelado', 'Aprobada', 'Rechazada', 'Retirada', 'Stand By');
        fe := nullif(c -> 'ini' -> dep ->> 'forecast', '')::date;
        if fe is not null and public.apih_fecha(j, 'inicioPlan') < fe and dj ->> 'fase' <> 'Cierre' and j ->> 'estado' = 'En curso' and (j ->> 'fase' = 'Planificación' or public.apih_fecha(j, 'inicioPlan') > hoy) then
          out := out || public.apih_hf('Roadmap', 'Secuencia de dependencias', 2, k, jsonb_build_array(k),
            (j ->> 'titulo') || ' inicia (' || public.apih_fd(public.apih_fecha(j, 'inicioPlan')) || ') antes de que termine ' || (dj ->> 'titulo') || ' (' || public.apih_fd(fe) || ')',
            'Conflicto de secuencia en el roadmap. Ajusta fechas o rompe la dependencia.', jsonb_build_array(jsonb_build_object('t', 'Editar fechas', 'a', 'edit', 't2', 'ini', 'id', k)));
        end if;
      end loop;
    end if;
    if (j ->> 'fase') = any (array['Planificación', 'Ejecución', 'Transición']) and not public.apih_vacio(j, 'finPlan') and ci is not null then
      fp := public.apih_fecha(j, 'finPlan'); fc := nullif(ci ->> 'forecast', '')::date;
      if fc is not null then
        pq := extract(quarter from fp)::int; fq := extract(quarter from fc)::int; py := extract(year from fp)::int; fy := extract(year from fc)::int;
        if fy * 4 + fq > py * 4 + pq then
          out := out || public.apih_hf('Roadmap', 'Desfase de trimestre', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ' se desplaza de Q' || pq || ' ' || py || ' a Q' || fq || ' ' || fy,
            'Fin plan ' || public.apih_fd(fp) || ' → proyectado ' || public.apih_fd(fc) || '. Comunica el cambio al comité.',
            jsonb_build_array(jsonb_build_object('t', 'Crear decisión', 'a', 'mkdec', 'id', k, 'tp', 'Mantener', 'ti', 'Reprogramar ' || (j ->> 'titulo') || ' a Q' || fq || ' ' || fy, 'rec', 'Pronóstico ' || public.apih_fd(fc) || ' vs línea base ' || public.apih_fd(fp) || '.')));
        end if;
      end if;
    end if;
  end loop;
  -- propuestas: candidatas a iniciar (las 3 de mayor puntaje)
  for cand in select p.k, p.j, coalesce((pun ->> p.k)::int, 0) pt from (select i k, M -> i j from unnest(ids) i) p
               where (p.j ->> '_prop')::boolean and p.j ->> 'estado' = 'Vigente' and (p.j ->> 'fase' = 'Aprobación' or (p.j ->> 'fase' = 'Evaluación' and coalesce((pun ->> p.k)::int, 0) >= 70))
               order by coalesce((pun ->> p.k)::int, 0) desc, p.k limit 3 loop
    nl := jsonb_array_length(coalesce(carga -> (cand.j ->> 'lider'), '[]'::jsonb));
    out := out || public.apih_hf('Roadmap', 'Candidatos a iniciar', 1, cand.k, jsonb_build_array(cand.k), 'Propuesta candidata a iniciar: ' || (cand.j ->> 'titulo') || ' (puntaje ' || cand.pt || ')',
      case when nl < cap then (cand.j ->> 'lider') || ' tiene capacidad disponible (' || nl || '/' || cap || ').' else (cand.j ->> 'lider') || ' está al límite de capacidad: considera reasignar.' end,
      jsonb_build_array(jsonb_build_object('t', 'Proponer “Iniciar”', 'a', 'mkdec', 'id', cand.k, 'tp', 'Iniciar', 'ti', 'Iniciar ' || (cand.j ->> 'titulo'),
        'rec', 'Puntaje de priorización ' || cand.pt || '; ' || case when nl < cap then 'hay capacidad' else 'revisar capacidad' end || '.')));
  end loop;
  foreach k in array ids loop
    j := M -> k; continue when not (j ->> '_prop')::boolean or j ->> 'estado' in ('Aprobada', 'Rechazada', 'Retirada', 'Stand By');
    dias := hoy - coalesce(public.apih_fecha(j, 'faseDesde'), public.apih_fecha(j, 'actualizada'), public.apih_fecha(j, 'creada'), hoy);
    amb := coalesce(nullif(public.apih_umbral(j, 'propDiasAmb'), 0), 30); roj := coalesce(nullif(public.apih_umbral(j, 'propDiasRojo'), 0), 60);
    x := jsonb_build_array(jsonb_build_object('t', 'Abrir propuesta', 'a', 'fxsel', 'id', k));
    semm := semm || jsonb_build_object(k, jsonb_build_object('dias', dias, 'nivel', case when dias > roj then 'rojo' when dias > amb then 'amb' else 'ok' end));
    if j ->> 'estado' = 'Vigente' and dias > amb then
      out := out || public.apih_hf('Roadmap', 'Propuesta estancada', case when dias > roj then 2 else 1 end, k, jsonb_build_array(k), (j ->> 'titulo') || ' lleva ' || dias || ' d en la fase ' || (j ->> 'fase'),
        'Umbral ' || amb::int || ' d (rojo ' || roj::int || ' d). Responsable: ' || coalesce(j ->> 'lider', '') || '. Avanzar, poner en espera o retirar.', x);
    end if;
    if j ->> 'estado' = 'En espera' and not public.apih_vacio(j, 'estadoRev') and public.apih_fecha(j, 'estadoRev') < hoy then
      out := out || public.apih_hf('Roadmap', 'Propuesta estancada', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ': revisión de “En espera” vencida (' || public.apih_fd(public.apih_fecha(j, 'estadoRev')) || ')',
        'Motivo: ' || coalesce(nullif(j ->> 'estadoMotivo', ''), '—') || '. Decidir si se retoma, se rechaza o se retira.', x);
    end if;
    falta := '{}';
    if public.apih_vacio(j, 'sponsor') then falta := array_append(falta, ('sponsor')::text); end if;
    if j ->> 'fase' in ('Caso de Negocio', 'Aprobación') then
      if public.apih_vacio(j, 'bc') then falta := array_append(falta, ('business case')::text); end if;
      if not (public.apih_num(j, 'presupuesto') > 0) then falta := array_append(falta, ('costo estimado')::text); end if;
      if not (public.apih_num(j, 'beneficio') > 0) then falta := array_append(falta, ('beneficio estimado')::text); end if;
    end if;
    if coalesce(array_length(falta, 1), 0) > 0 and j ->> 'estado' = 'Vigente' then
      out := out || public.apih_hf('Roadmap', 'Propuesta incompleta', 1, k, jsonb_build_array(k), (j ->> 'titulo') || ': falta ' || array_to_string(falta, ', '),
        'Completa los datos para poder avanzar a la siguiente fase.', x);
    end if;
  end loop;
  -- proyectos de prioridad baja en Planificación con líder sobrecargado
  foreach k in array ids loop
    j := M -> k; continue when (j ->> '_prop')::boolean or j ->> 'estado' in ('Finalizado', 'Cancelado', 'Stand By');
    if j ->> 'prioridad' = 'Baja' and j ->> 'fase' = 'Planificación' and jsonb_array_length(coalesce(carga -> (j ->> 'lider'), '[]'::jsonb)) > cap then
      out := out || public.apih_hf('Roadmap', 'Sobrecarga de líder', 1, k, jsonb_build_array(k), 'Considera pausar ' || (j ->> 'titulo') || ' (prioridad baja, líder sobrecargado)',
        'Libera capacidad para proyectos de mayor prioridad.', jsonb_build_array(jsonb_build_object('t', 'Proponer “Pausar”', 'a', 'mkdec', 'id', k, 'tp', 'Pausar', 'ti', 'Pausar ' || (j ->> 'titulo'), 'rec', 'Prioridad baja y líder sobre su capacidad.')));
    end if;
  end loop;

  -- cambios que quien llama puede resolver (sponsor de la iniciativa, Responsable o Administra, con permiso sobre su área); no el que los solicitó salvo Administra
  select * into per from public.perfiles where email = public.apih_email() and activo;
  if per.email is not null then
    for r in select q.id, substr(q.datos, 4)::jsonb j, (select i.area from public.registros_v i where i.id = substr(q.datos, 4)::jsonb ->> 'ini' and i.lista in ('APIH_Proyectos', 'APIH_Propuestas') limit 1) area
               from public.registros_v q where q.lista = 'APIH_Cambios' and left(substr(q.datos, 4), 1) = '{' loop
      continue when r.j ->> 'estado' is distinct from 'Solicitado';
      j := coalesce(M -> (r.j ->> 'ini'), '{}'::jsonb);
      camm := camm || jsonb_build_object(r.id, not public.apih_solo_lectura() and public.apih_edita_area(r.area)
        and (per.rol = 'admin' or (per.rol = 'editor' and per.gobierna) or (nullif(j ->> 'sponsor', '') is not null and (j ->> 'sponsor') in (coalesce(per.nombre, ''), per.email)))
        and (per.rol = 'admin' or coalesce(r.j ->> 'solicita', '') is distinct from coalesce(nullif(per.nombre, ''), per.email)));
    end loop;
  end if;

  -- uid por orden de generación y orden por severidad (estable)
  select coalesce(jsonb_agg(f || jsonb_build_object('uid', 'F' || (o - 1)) order by -(f ->> 'sev')::int, o), '[]'::jsonb) into out from jsonb_array_elements(out) with ordinality t(f, o);
  return jsonb_build_object('hallazgos', out, 'puntajes', pun, 'evm', evmm, 'sem', semm, 'cambios', camm);
end $function$;
