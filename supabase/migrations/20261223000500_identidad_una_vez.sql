-- Rendimiento, sin cambiar resultados ni permisos (no toca la vista registros_v):
--  1) en las funciones de permiso, quién llama se resuelve una vez por consulta, no una vez por cada perfil recorrido;
--  2) apih_calculos_base arma hitos, iniciativas y riesgos de una vez;
--  3) apih_mantener calcula solo la base, que es lo único que usa.
create or replace function public.apih_perfil() returns public.perfiles language sql stable security definer set search_path = public as
$$ select p from public.perfiles p where p.email = (select public.apih_email()) and p.activo $$;

create or replace function public.apih_rol() returns text language plpgsql stable security definer set search_path = public as
$$ begin return (
     select rol from public.perfiles where email = (select public.apih_email()) and activo
   ); end $$;

create or replace function public.apih_ve_montos() returns boolean language sql stable security definer set search_path = public as
$$ select coalesce((select rol = 'admin' or ve_montos from public.perfiles where email = (select public.apih_email()) and activo), false) $$;

create or replace function public.apih_ve_area(a text) returns boolean language plpgsql stable security definer set search_path = public as
$$ begin return (
     select coalesce((select case
                       when p.rol = 'admin' then true
                       when public.apih_restringido(p) then public.apih_areas(a) && public.apih_tok(p.proyectos)
                            or not exists (select 1 from unnest(public.apih_areas(a)) x where x like '@%')
                       else p.app_rol = 'Responsable' or p.ve_todo or cardinality(public.apih_areas(public.apih_area_vis(a))) = 0
                            or 'Transversal' = any(public.apih_areas(a)) or public.apih_areas(a) && p.areas end
                      from public.perfiles p where p.email = (select public.apih_email()) and p.activo), false)
   ); end $$;

create or replace function public.apih_edita_area(a text) returns boolean language sql stable security definer set search_path = public as
$$ select coalesce((select case
                       when public.apih_impersonando() or public.apih_congelado() then false
                       when p.rol = 'admin' then true
                       when p.rol = 'lector' then false
                       when public.apih_restringido(p) then public.apih_areas(a) && public.apih_tok(p.proyectos)
                       else cardinality(public.apih_areas(public.apih_area_vis(a))) = 0 or 'Transversal' = any(public.apih_areas(a)) or public.apih_areas(a) && p.areas end
                      from public.perfiles p where p.email = (select public.apih_email()) and p.activo), false) $$;

create or replace function public.apih_escribe(p_lista text, p_id text, p_area text) returns boolean
language sql stable security definer set search_path = public as
$$ select coalesce((
     select case
       when p_lista = 'APIH_Config' then false
       when public.apih_impersonando() then false
       when public.apih_congelado() then false
       when p.rol = 'admin' then true
       when p_lista in ('APIH_Roles','APIH_Claves') then false
       when p_lista = 'APIH_Comites' then (p.rol = 'editor' and public.apih_gobierna())
       when p.rol = 'editor' and public.apih_restringido(p) then public.apih_areas(p_area) && public.apih_tok(p.proyectos) or not exists (select 1 from unnest(public.apih_areas(p_area)) x where x like '@%')
       when p.rol = 'editor' then (cardinality(public.apih_areas(public.apih_area_vis(p_area))) = 0 or 'Transversal' = any(public.apih_areas(p_area)) or public.apih_areas(p_area) && p.areas)
       else false end
     from public.perfiles p where p.email = (select public.apih_email()) and p.activo), false) $$;

create or replace function public.apih_solo_lectura() returns boolean language sql stable security definer set search_path = public as
$$ select public.apih_impersonando() or public.apih_congelado()
          or coalesce((select p.rol = 'lector' from public.perfiles p where p.email = (select public.apih_email()) and p.activo), true) $$;

create or replace function public.apih_gobierna() returns boolean language sql stable security definer set search_path = public as
$$ select coalesce((select p.rol = 'admin' or p.app_rol = 'Responsable' or p.gobierna from public.perfiles p where p.email = (select public.apih_email()) and p.activo), false) $$;

create or replace function public.apih_puede_config(p_id text) returns boolean language sql stable security definer set search_path = public as
$$ select coalesce((
     select case
       when public.apih_impersonando() then false
       when public.apih_congelado() and not (p.rol = 'admin' and p_id = 'cfg') then false
       when p.rol = 'admin' then true
       when p_id like 'cfgU:%' then p_id = 'cfgU:' || p.email
       when p_id in ('cfg', 'ptema') then (p.rol = 'editor' and public.apih_gobierna())
       else p.rol = 'editor' end
     from public.perfiles p where p.email = (select public.apih_email()) and p.activo), false) $$;

create or replace function public.apih_contexto() returns jsonb language plpgsql stable security definer set search_path = public as
$$ declare p public.perfiles; ve_todo boolean; restr boolean; cfg jsonb := public.apih_cfg(); todas jsonb;
begin
  select * into p from public.perfiles where email = (select public.apih_email()) and activo;
  if not found then return null; end if;
  restr := p.rol <> 'admin' and cardinality(p.proyectos) > 0;
  ve_todo := not restr and (p.rol = 'admin' or p.app_rol = 'Responsable' or p.ve_todo);
  -- catálogo de áreas: el de la configuración; si aún no existe, las que aparecen en perfiles y registros
  todas := case when jsonb_typeof(cfg -> 'areas') = 'array' and jsonb_array_length(cfg -> 'areas') > 0 then cfg -> 'areas'
                else coalesce((select jsonb_agg(a order by a) from (
                       select unnest(areas) a from public.perfiles union
                       select btrim(x) from public.registros r, unnest(string_to_array(coalesce(r.area, ''), ',')) x where btrim(x) <> '' and btrim(x) not like '@%') q
                       where a <> ''), '[]'::jsonb) end;
  return jsonb_build_object(
    'email', p.email, 'nombre', coalesce(nullif(p.nombre, ''), p.email), 'cargo', p.cargo, 'rol', p.rol, 'appRol', p.app_rol,
    'areas', to_jsonb(p.areas), 'proyectos', to_jsonb(p.proyectos), 'veTodo', ve_todo, 'veMontos', p.rol = 'admin' or p.ve_montos,
    'gobierna', public.apih_gobierna(), 'esAdmin', p.rol = 'admin', 'puedeVerAnalisis', p.rol = 'admin',
    'editaTodo', p.rol = 'admin' and not public.apih_solo_lectura(),
    'soloLectura', public.apih_solo_lectura(), 'congelado', public.apih_congelado(),
    'comoDe', case when public.apih_impersonando() then public.apih_email_real() end,
    -- áreas que el perfil puede ver / en las que puede crear y editar (la SPA solo las muestra)
    'restringido', restr,
    'areasVisibles', case when restr then '[]'::jsonb when ve_todo then todas else coalesce((select jsonb_agg(a) from jsonb_array_elements_text(todas) a where a = 'Transversal' or a = any(p.areas)), '[]'::jsonb) end,
    'areasEditables', case when restr or public.apih_solo_lectura() or p.rol = 'lector' then '[]'::jsonb
                           when p.rol = 'admin' then todas
                           else coalesce((select jsonb_agg(a) from jsonb_array_elements_text(todas) a where a = 'Transversal' or a = any(p.areas)), '[]'::jsonb) end);
end $$;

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
  ini_k text[] := '{}'; ini_v jsonb[] := '{}'; rsk_k text[] := '{}'; rsk_v jsonb[] := '{}';
begin
  -- 1) hitos (por iniciativa) y su estado: se arman de una vez (agregar de a uno crece con el cuadrado de la cantidad)
  select coalesce(jsonb_object_agg(zid, public.apih_estado_hito(zv, hoy)), '{}'::jsonb) into hit
    from (select id zid, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') zq;
  select coalesce(jsonb_object_agg(zk, za), '{}'::jsonb) into hitos from (select coalesce(zv ->> 'ini', '') zk, jsonb_agg(zv order by zn) za from (select row_number() over () zn, substr(datos, 4)::jsonb zv from public.registros_v where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{') zq group by 1) zt;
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
    ini_k := array_append(ini_k, i.id); ini_v := array_append(ini_v, jsonb_build_object('sig', sig, 'avance', ef2, 'avanceCalc', cc2, 'avanceManual', m2,
      'fasesFechas', j -> 'fasesFechas', 'inicioPlan', j -> 'inicioPlan', 'finPlan', j -> 'finPlan',
      'ventanas', case when es_prop then public.apih_ventanas(j, i.id, true) else public.apih_ventanas(j, i.id, false) end,
      'forecast', fc, 'desv', ds, 'atrasado', (vivo and (j ->> 'fase') = any (fases) and ds > tol), 'esperado', esp,
      'roi', case when public.apih_num(j, 'presupuesto') > 0 then ((public.apih_num(j, 'beneficio') - public.apih_num(j, 'presupuesto')) / public.apih_num(j, 'presupuesto')) * 100 end,
      'rag', jsonb_build_object('rag', rag, 'why', why), 'crit', crit, 'dsu', dsu, 'hv', hv, 'umbral', umb, 'tol', tol,
      'compl', public.apih_completitud(j, jsonb_array_length(hs) > 0)));
  end loop;
  select coalesce(jsonb_object_agg(zk, zv), '{}'::jsonb) into ini from unnest(ini_k, ini_v) zt(zk, zv);
  -- 4) riesgos con su exposición y nivel (umbral de la iniciativa; si no existe, el de la organización)
  for r in select id, substr(datos, 4)::jsonb j from public.registros_v where lista = 'APIH_Riesgos' and left(substr(datos, 4), 1) = '{' loop
    umb := coalesce((ini -> (r.j ->> 'ini') ->> 'umbral')::numeric, public.apih_num(public.apih_cfg(), 'umbralCritico'));
    exp_ := public.apih_num(r.j, 'prob') * public.apih_num(r.j, 'imp');
    rsk_k := array_append(rsk_k, r.id); rsk_v := array_append(rsk_v, jsonb_build_object('expo', exp_, 'nivel', public.apih_nivel_riesgo(exp_, umb),
                                      'critico', (r.j ->> 'estado' is distinct from 'Cerrado' and exp_ >= umb)));
  end loop;
  select coalesce(jsonb_object_agg(zk, zv), '{}'::jsonb) into rsk from unnest(rsk_k, rsk_v) zt(zk, zv);
  return jsonb_build_object('hoy', hoy, 'ini', ini, 'hitos', hit, 'riesgos', rsk);
end $function$;

create or replace function public.apih_mantener() returns jsonb
language plpgsql security definer set search_path = public as
$$
declare hoy date := public.apih_hoy(); per public.perfiles; cfg jsonb := public.apih_cfg(); esc int := coalesce(nullif(cfg ->> 'decEscalaDias', '')::int, 7);
  r record; j jsonb; calc jsonb; want int; have int; k int; nesc int := 0; est jsonb := '[]'::jsonb;
  tips text[] := array['Completa a tiempo la primera fase del proyecto (o su primer hito, si no usa fases).',
                       'Sostén el ritmo hasta la mitad del plan: todos los hitos de la primera mitad cerrados a tiempo.',
                       'Cierra el proyecto a tiempo, con todos los hitos completados, dentro del presupuesto y con resultado registrado (beneficio real o resultado alcanzado).'];
begin
  select * into per from public.perfiles where email = public.apih_email() and activo;
  if per.email is null or public.apih_solo_lectura() then return jsonb_build_object('escaladas', 0, 'estrellas', '[]'::jsonb); end if;
  perform set_config('apih.interno', 'on', true);
  -- decisiones pendientes que superan el plazo de escalamiento: se marcan una vez (lo hace el administrador)
  if per.rol = 'admin' then
    for r in select id, substr(datos, 4)::jsonb j from public.registros where lista = 'APIH_Decisiones' and left(substr(datos, 4), 1) = '{' loop
      j := r.j;
      if j ->> 'estado' = 'Pendiente' and not public.apih_vacio(j, 'limite') and (hoy - public.apih_fecha(j, 'limite')) > esc and public.apih_vacio(j, 'escalada') then
        update public.registros set datos = 'p1.' || (j || jsonb_build_object('escalada', hoy::text))::text where lista = 'APIH_Decisiones' and id = r.id;
        perform public.apih_bitacora(j ->> 'ini', 'Decisión', 'Decisión escalada a Administra: ' || (hoy - public.apih_fecha(j, 'limite')) || ' d de atraso · ' || coalesce(j ->> 'titulo', ''));
        nesc := nesc + 1;
      end if; end loop;
  end if;
  -- estrellas Michelin: se otorgan las nuevas en los proyectos que la persona puede editar; nunca se quitan
  if coalesce(cfg ->> 'cieloOn', 'true') <> 'false' then
    calc := public.apih_calculos_base() -> 'ini';
    for r in select id, area, substr(datos, 4)::jsonb j from public.registros where lista = 'APIH_Proyectos' and left(substr(datos, 4), 1) = '{' loop
      j := r.j;
      continue when coalesce(j ->> 'estado', '') = 'Stand By' or coalesce(j ->> 'tipo', '') = 'Propuesta' or not public.apih_edita_area(r.area);
      want := public.apih_michelin_n(j, r.id, hoy, coalesce((calc -> r.id ->> 'desv')::int, 0));
      have := case when jsonb_typeof(j -> 'michelin') = 'array' then jsonb_array_length(j -> 'michelin') else 0 end;
      continue when want <= have;
      for k in have + 1 .. want loop j := j || jsonb_build_object('michelin', coalesce(case when jsonb_typeof(j -> 'michelin') = 'array' then j -> 'michelin' end, '[]'::jsonb) || jsonb_build_array(jsonb_build_object('n', k, 'f', hoy::text))); end loop;
      update public.registros set datos = 'p1.' || j::text where lista = 'APIH_Proyectos' and id = r.id;
      perform public.apih_bitacora(r.id, 'Comentario', 'Estrella Michelin ' || want || ' de 3 obtenida: ' || tips[want]);
      est := est || jsonb_build_array(jsonb_build_object('id', r.id, 'titulo', j ->> 'titulo', 'n', want));
    end loop;
  end if;
  perform set_config('apih.interno', 'off', true);
  return jsonb_build_object('escaladas', nesc, 'estrellas', est);
end $$;
