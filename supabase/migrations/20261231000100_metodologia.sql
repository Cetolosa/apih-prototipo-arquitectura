-- APIH · Entrega 4.1 · Metodología y catálogos (H33.a/H33.b, I01, I02, I08): paridad con api/src/commands/metodologia.ts
--   · eliminar y restablecer migran subfases, notas, fechas de fase, plantillas y cfg.metodo (antes solo hitos)
--   · renombrar un tipo de iniciativa arrastra «tipoIni» en el servidor (apih_fase_cascada 'renombrar_tipo')
--   · no se quita de un catálogo algo en uso · la importación no recorta textos

create or replace function public.apih_guardar_cfg_int(p_cfg jsonb) returns void language plpgsql security definer set search_path = public as
$$ declare k text := coalesce(current_setting('apih.interno', true), 'off');
begin
  perform set_config('apih.interno', 'on', true);
  perform set_config('apih.cascada', 'on', true);
  delete from public.registros where lista = 'APIH_Config' and left(id, 4) = 'cfg#';
  update public.registros set datos = 'p1.' || p_cfg::text where lista = 'APIH_Config' and id = 'cfg';
  if not found then insert into public.registros(lista, id, datos) values ('APIH_Config', 'cfg', 'p1.' || p_cfg::text); end if;
  perform set_config('apih.cascada', 'off', true);
  perform set_config('apih.interno', k, true);
end $$;

-- todo lo que la iniciativa guarda bajo la fase «de» (subfases, nota, fechas) pasa a «a»; la ventana de «a» absorbe la de «de»
create or replace function public.apih_migrar_fase(j jsonb, de text, a text) returns jsonb language plpgsql security definer set search_path = public as
$$ declare v_txt text; x jsonb; y jsonb; w jsonb;
begin
  if jsonb_typeof(j -> 'subfases') = 'array' and exists (select 1 from jsonb_array_elements(j -> 'subfases') s where s ->> 'fase' = de) then
    j := j || jsonb_build_object('subfases', (select jsonb_agg(case when s ->> 'fase' = de then s || jsonb_build_object('fase', a) else s end order by n) from jsonb_array_elements(j -> 'subfases') with ordinality e(s, n)));
  end if;
  if jsonb_typeof(j -> 'faseNota') = 'object' and (j -> 'faseNota') ? de then
    v_txt := concat_ws(' · ', nullif(j -> 'faseNota' ->> a, ''), nullif(j -> 'faseNota' ->> de, ''));
    if length(v_txt) > 500 then
      perform public.apih_err('en «' || coalesce(nullif(j ->> 'titulo', ''), j ->> 'id') || '» las notas de «' || de || '» y «' || a || '» juntas pasan de 500 caracteres: acórtalas antes de continuar', 'fase'); end if;
    j := j || jsonb_build_object('faseNota', ((j -> 'faseNota') - de) || jsonb_build_object(a, v_txt));
  end if;
  if jsonb_typeof(j -> 'fasesFechas') = 'object' and (j -> 'fasesFechas') ? de then
    x := j -> 'fasesFechas' -> de; y := j -> 'fasesFechas' -> a;
    if coalesce(x ->> 'ini', '') <> '' and coalesce(x ->> 'fin', '') <> '' and coalesce(y ->> 'ini', '') <> '' and coalesce(y ->> 'fin', '') <> '' then
      w := jsonb_build_object('ini', least(x ->> 'ini', y ->> 'ini'), 'fin', greatest(x ->> 'fin', y ->> 'fin'));
    else w := coalesce(y, x); end if;
    j := j || jsonb_build_object('fasesFechas', ((j -> 'fasesFechas') - de) || jsonb_build_object(a, w));
  end if;
  return j;
end $$;

create or replace function public.apih_fase_cascada(p_accion text, p_de text, p_a text default null) returns jsonb language plpgsql security definer set search_path = public as
$$ declare r public.registros; j jsonb; j0 jsonb; prop boolean; f text; d text; ni int := 0; nh int := 0; v jsonb;
  cfg jsonb; m jsonb; m0 jsonb; k text; L jsonb; base jsonb; cambio boolean := false; mapa jsonb; destinos jsonb := '{}'::jsonb; keep text[]; def text; usadas text[]; actual text;
  base_prop text[] := array['Recepción','Evaluación','Caso de Negocio','Aprobación']; base_prj text[] := array['Planificación','Ejecución','Transición','Cierre'];
  bases text[];
begin
  bases := base_prop || base_prj;
  if public.apih_rol() is distinct from 'admin' then raise exception 'APIH: solo Administra cambia la metodología' using errcode = '42501'; end if;
  if coalesce(p_accion, '') not in ('renombrar','eliminar','restablecer','renombrar_tipo') then perform public.apih_err('acción inválida', 'accion'); end if;
  cfg := public.apih_cfg(); m := cfg -> 'metodo'; m0 := m;
  if p_accion = 'renombrar_tipo' then
    if coalesce(p_de, '') = '' or btrim(coalesce(p_a, '')) = '' then perform public.apih_err('indica el nombre actual y el nuevo', 'nombre'); end if;
    p_a := btrim(p_a);
    if exists (select 1 from jsonb_array_elements(coalesce(m -> 'tipos', '[]')) t where t ->> 'nombre' <> p_de and lower(t ->> 'nombre') = lower(p_a)) then
      perform public.apih_err('ya existe un tipo con ese nombre', 'nombre'); end if;
    if exists (select 1 from jsonb_array_elements(coalesce(m -> 'tipos', '[]')) t where t ->> 'nombre' = p_de) then
      perform public.apih_guardar_cfg_int(cfg || jsonb_build_object('metodo', m || jsonb_build_object('tipos',
        (select jsonb_agg(case when t ->> 'nombre' = p_de then t || jsonb_build_object('nombre', p_a) else t end order by n) from jsonb_array_elements(m -> 'tipos') with ordinality e(t, n)))));
    end if;
    for r in select * from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas') and left(substr(datos, 4), 1) = '{' order by lista, id loop
      j := substr(r.datos, 4)::jsonb;
      if j ->> 'tipoIni' = p_de then perform public.apih_escribir_cmd(r.lista, r.id, j || jsonb_build_object('tipoIni', p_a)); ni := ni + 1; end if;
    end loop;
    perform public.apih_bitacora_cmd(null, 'Cambio', 'Metodología: tipo «' || p_de || '» → «' || p_a || '» (' || ni || ' iniciativas)');
    return jsonb_build_object('iniciativas', ni, 'hitos', 0);
  end if;
  if p_accion <> 'restablecer' and (coalesce(p_de, '') = '' or coalesce(p_a, '') = '') then perform public.apih_err('indica la fase actual y la nueva', 'fase'); end if;

  -- primero la configuración, en la misma transacción: así cada escritura se valida contra las fases que van a quedar
  if jsonb_typeof(m) = 'object' then
    foreach k in array array['fasesProp','fasesPrj'] loop
      L := m -> k;
      continue when jsonb_typeof(L) is distinct from 'array';
      base := to_jsonb(case when k = 'fasesProp' then base_prop else base_prj end);
      if p_accion = 'renombrar' then
        continue when not L ? p_de;   -- ya trae el nombre nuevo
        m := m || jsonb_build_object(k, (select jsonb_agg(case when x = p_de then p_a else x end order by n) from jsonb_array_elements_text(L) with ordinality e(x, n))); cambio := true;
      elsif p_accion = 'eliminar' then
        continue when not L ? p_de;
        if p_a = p_de or not L ? p_a then perform public.apih_err('la fase de destino «' || p_a || '» no existe en la metodología', 'fase'); end if;
        m := m || jsonb_build_object(k, L - p_de); cambio := true;
      elsif L <> base then m := m || jsonb_build_object(k, base); cambio := true;
      end if;
    end loop;
  end if;
  if cambio then
    if p_accion = 'renombrar' and exists (select 1 from jsonb_array_elements_text(coalesce(m0 -> 'fasesProp', '[]') || coalesce(m0 -> 'fasesPrj', '[]')) x where x <> p_de and lower(x) = lower(p_a)) then
      perform public.apih_err('ya existe una fase con ese nombre', 'fase'); end if;
    if jsonb_typeof(m -> 'tipos') = 'array' then
      m := m || jsonb_build_object('tipos', (select coalesce(jsonb_agg(case when jsonb_typeof(t -> 'hitos') = 'array' then t || jsonb_build_object('hitos',
          (select coalesce(jsonb_agg(case
              when p_accion <> 'restablecer' and h ->> 'fase' = p_de then h || jsonb_build_object('fase', p_a)
              when p_accion = 'restablecer' and coalesce(h ->> 'fase', '') <> '' and not (h ->> 'fase') = any (bases)
                then h || jsonb_build_object('fase', case when coalesce((m0 -> 'fasesProp') ? (h ->> 'fase'), false) then 'Evaluación' else 'Ejecución' end)
              else h end order by hn), '[]') from jsonb_array_elements(t -> 'hitos') with ordinality eh(h, hn)))
        else t end order by tn), '[]') from jsonb_array_elements(m -> 'tipos') with ordinality et(t, tn)));
    end if;
    if jsonb_typeof(m -> 'faseDesc') = 'object' then
      if p_accion = 'renombrar' then v := public.apih_renombrar_clave(m -> 'faseDesc', p_de, p_a); if v is not null then m := m || jsonb_build_object('faseDesc', v); end if;
      elsif p_accion = 'eliminar' then m := m || jsonb_build_object('faseDesc', (m -> 'faseDesc') - p_de);
      else m := m || jsonb_build_object('faseDesc', (select coalesce(jsonb_object_agg(key, value), '{}') from jsonb_each(m -> 'faseDesc') where key = any (bases)));
      end if;
    end if;
    perform public.apih_guardar_cfg_int(cfg || jsonb_build_object('metodo', m));
  end if;

  for r in select * from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas') and left(substr(datos, 4), 1) = '{' order by lista, id loop
    j := substr(r.datos, 4)::jsonb; j0 := j; prop := r.lista = 'APIH_Propuestas' or j ->> 'tipo' = 'Propuesta';
    if p_accion = 'renombrar' then
      if j ->> 'fase' = p_de then j := j || jsonb_build_object('fase', p_a); end if;
      if jsonb_typeof(j -> 'subfases') = 'array' and exists (select 1 from jsonb_array_elements(j -> 'subfases') s where s ->> 'fase' = p_de) then
        j := j || jsonb_build_object('subfases', (select jsonb_agg(case when s ->> 'fase' = p_de then s || jsonb_build_object('fase', p_a) else s end order by n) from jsonb_array_elements(j -> 'subfases') with ordinality e(s, n)));
      end if;
      v := public.apih_renombrar_clave(j -> 'faseNota', p_de, p_a); if v is not null then j := j || jsonb_build_object('faseNota', v); end if;
      v := public.apih_renombrar_clave(j -> 'fasesFechas', p_de, p_a); if v is not null then j := j || jsonb_build_object('fasesFechas', v); end if;
    elsif p_accion = 'eliminar' then
      if j ->> 'fase' = p_de then perform public.apih_err('hay iniciativas en «' || p_de || '»: muévelas de fase antes de eliminarla', 'fase'); end if;
      j := public.apih_migrar_fase(j, p_de, p_a);
    else
      keep := case when prop then base_prop else base_prj end; def := case when prop then 'Evaluación' else 'Ejecución' end; actual := j ->> 'fase';
      select coalesce(array_agg(u.f order by coalesce(j -> 'fasesFechas' -> u.f ->> 'ini', ''), u.f), '{}') into usadas from (
        select s ->> 'fase' f from jsonb_array_elements(case when jsonb_typeof(j -> 'subfases') = 'array' then j -> 'subfases' else '[]' end) s
        union select jsonb_object_keys(case when jsonb_typeof(j -> 'faseNota') = 'object' then j -> 'faseNota' else '{}' end)
        union select jsonb_object_keys(case when jsonb_typeof(j -> 'fasesFechas') = 'object' then j -> 'fasesFechas' else '{}' end)
        union select substr(h.datos, 4)::jsonb ->> 'fase' from public.registros h where h.lista = 'APIH_Hitos' and left(substr(h.datos, 4), 1) = '{' and substr(h.datos, 4)::jsonb ->> 'ini' = r.id
        union select actual where not actual = any (keep)
      ) u where u.f is not null and u.f <> '' and (not u.f = any (bases) or (u.f = actual and not actual = any (keep)));
      mapa := '{}';
      foreach f in array usadas loop
        -- fase base que absorbe a la retirada: la anterior en el calendario, si no la siguiente, si no la de por defecto
        d := null;
        if coalesce(j -> 'fasesFechas' -> f ->> 'ini', '') <> '' and coalesce(j -> 'fasesFechas' -> f ->> 'fin', '') <> '' then
          select key into d from jsonb_each(j -> 'fasesFechas') where key = any (bases) and value ->> 'fin' < (j -> 'fasesFechas' -> f ->> 'ini') order by value ->> 'fin' desc limit 1;
          if d is null then select key into d from jsonb_each(j -> 'fasesFechas') where key = any (bases) and value ->> 'ini' > (j -> 'fasesFechas' -> f ->> 'fin') order by value ->> 'ini' limit 1; end if;
        end if;
        d := coalesce(d, def);
        mapa := mapa || jsonb_build_object(f, d); j := public.apih_migrar_fase(j, f, d);
      end loop;
      if actual is not null and not actual = any (keep) then
        j := j || jsonb_build_object('fase', case when (mapa ->> actual) = any (keep) then mapa ->> actual else def end);
      end if;
      destinos := destinos || jsonb_build_object(r.id, mapa);
    end if;
    if j is distinct from j0 then perform public.apih_escribir_cmd(r.lista, r.id, j); ni := ni + 1; end if;
  end loop;
  for r in select * from public.registros where lista = 'APIH_Hitos' and left(substr(datos, 4), 1) = '{' order by id loop
    j := substr(r.datos, 4)::jsonb; f := j ->> 'fase'; d := null;
    if p_accion <> 'restablecer' then if f = p_de then d := p_a; end if;
    elsif coalesce(f, '') <> '' and not f = any (bases) then d := coalesce(destinos -> (j ->> 'ini') ->> f, '');
    end if;
    if d is not null then perform public.apih_escribir_cmd('APIH_Hitos', r.id, j || jsonb_build_object('fase', d)); nh := nh + 1; end if;
  end loop;
  if ni + nh > 0 then perform public.apih_bitacora_cmd(null, 'Cambio', 'Metodología: ' || p_accion || case when coalesce(p_de, '') <> '' then ' «' || p_de || '»' else '' end
      || case when coalesce(p_a, '') <> '' then ' → «' || p_a || '»' else '' end || ' (' || ni || ' iniciativas, ' || nh || ' hitos)'); end if;
  return jsonb_build_object('iniciativas', ni, 'hitos', nh);
end $$;

-- ---------- al guardar la configuración no se quita de un catálogo algo que está en uso ----------
create or replace function public.apih_cfg_en_uso() returns trigger language plpgsql security definer set search_path = public as
$$ declare a jsonb; b jsonb; q record; n int;
begin
  -- solo peticiones de una persona; la cascada de metodología migra los registros ella misma
  if coalesce(current_setting('request.jwt.claims', true), '') = '' or coalesce(current_setting('apih.cascada', true), 'off') = 'on' then return new; end if;
  if left(old.datos, 4) <> 'p1.{' or left(new.datos, 4) <> 'p1.{' then return new; end if;
  a := substr(old.datos, 4)::jsonb; b := substr(new.datos, 4)::jsonb;
  for q in
    with cat(k, que, campo, x, y) as (values
      ('area', 'el área', 'cfg.areas', a -> 'areas', b -> 'areas'),
      ('categoria', 'la categoría', 'cfg.categorias', a -> 'categorias', b -> 'categorias'),
      ('atencion', 'el nivel de atención', 'cfg.atencion', a -> 'atencion', b -> 'atencion'),
      ('cat', 'la categoría de hito', 'cfg.hitoCats', a -> 'hitoCats', b -> 'hitoCats'),
      ('fase', 'la fase', 'fase', case when jsonb_typeof(a #> '{metodo,fasesProp}') = 'array' and jsonb_typeof(a #> '{metodo,fasesPrj}') = 'array' then (a #> '{metodo,fasesProp}') || (a #> '{metodo,fasesPrj}') end,
                                 case when jsonb_typeof(b #> '{metodo,fasesProp}') = 'array' and jsonb_typeof(b #> '{metodo,fasesPrj}') = 'array' then (b #> '{metodo,fasesProp}') || (b #> '{metodo,fasesPrj}') end))
    select c.k, c.que, c.campo, coalesce(e ->> 'n', e #>> '{}') v
      from cat c, jsonb_array_elements(case when jsonb_typeof(c.x) = 'array' and jsonb_typeof(c.y) = 'array' then c.x else '[]' end) e
     where not exists (select 1 from jsonb_array_elements(case when jsonb_typeof(c.y) = 'array' then c.y else '[]' end) f where coalesce(f ->> 'n', f #>> '{}') = coalesce(e ->> 'n', e #>> '{}'))
  loop
    select count(*) into n from (select substr(datos, 4)::jsonb j, lista from public.registros where lista in ('APIH_Proyectos','APIH_Propuestas','APIH_Hitos') and left(substr(datos, 4), 1) = '{') r
     where case
       when q.k = 'cat' then r.lista = 'APIH_Hitos' and r.j ->> 'cat' = q.v
       when q.k = 'fase' then r.j ->> 'fase' = q.v or coalesce((r.j -> 'faseNota') ? q.v, false) or coalesce((r.j -> 'fasesFechas') ? q.v, false)
            or exists (select 1 from jsonb_array_elements(case when jsonb_typeof(r.j -> 'subfases') = 'array' then r.j -> 'subfases' else '[]' end) s where s ->> 'fase' = q.v)
       else r.lista <> 'APIH_Hitos' and r.j ->> q.k = q.v end;
    if n > 0 then
      perform public.apih_err('no se puede quitar ' || q.que || ' «' || q.v || '»: la usan ' || n || ' registro(s); ' || case when q.k = 'fase' then 'usa «Eliminar fase» en Metodología' else 'cámbialos antes' end, q.campo);
    end if;
  end loop;
  return new;
end $$;
drop trigger if exists cfg_en_uso on public.registros;
create trigger cfg_en_uso before update on public.registros for each row when (new.lista = 'APIH_Config' and new.id = 'cfg') execute function public.apih_cfg_en_uso();

-- ---------- importar iniciativas: un texto que no cabe no se recorta ----------
create or replace function public.apih_imp_cabe(v jsonb, mx int, que text) returns void language plpgsql immutable as
$$ begin
  if jsonb_typeof(v) = 'string' and length(btrim(v #>> '{}')) > mx then
    raise exception 'APIH: % tiene % caracteres y admite %: acórtalo y vuelve a importar', que, length(btrim(v #>> '{}')), mx using errcode = '22023'; end if;
end $$;
create or replace function public.apih_imp_limites(x jsonb) returns void language plpgsql immutable as
$$ declare k text; e jsonb;
  arreglo constant jsonb := '[]';
begin
  perform public.apih_imp_cabe(x -> 'titulo', 200, 'el título');
  foreach k in array array['desc','logros','proximos','bc','resumen','issue','riesgoTxt'] loop perform public.apih_imp_cabe(x -> k, 500, '«' || k || '»'); end loop;
  for e in select value from jsonb_array_elements(case when jsonb_typeof(x -> 'tags') = 'array' then x -> 'tags' else arreglo end) loop perform public.apih_imp_cabe(e, 40, 'una etiqueta'); end loop;
  for e in select value from jsonb_each(case when jsonb_typeof(x -> 'faseNota') = 'object' then x -> 'faseNota' else '{}' end) loop perform public.apih_imp_cabe(e, 500, 'una nota de fase'); end loop;
  for e in select value from jsonb_array_elements(case when jsonb_typeof(x -> 'hitos') = 'array' then x -> 'hitos' else arreglo end) loop
    perform public.apih_imp_cabe(e -> 'nombre', 200, 'el nombre de un hito'); perform public.apih_imp_cabe(e -> 'desc', 500, 'la descripción de un hito'); end loop;
  for e in select value from jsonb_array_elements(case when jsonb_typeof(x -> 'subfases') = 'array' then x -> 'subfases' else arreglo end) loop
    perform public.apih_imp_cabe(e -> 'nombre', 120, 'el nombre de una subfase'); perform public.apih_imp_cabe(e -> 'desc', 500, 'la descripción de una subfase'); end loop;
  for e in select value from jsonb_array_elements(case when jsonb_typeof(x -> 'riesgos') = 'array' then x -> 'riesgos' else arreglo end) loop
    perform public.apih_imp_cabe(e -> 'desc', 500, 'la descripción de un riesgo'); perform public.apih_imp_cabe(e -> 'mit', 500, 'la mitigación de un riesgo'); end loop;
end $$;
-- se inserta la llamada dentro del bloque por iniciativa (sin copiar la función entera); falla si el ancla cambió
do $do$
declare f text := pg_get_functiondef('public.apih_importar_iniciativas(jsonb)'::regprocedure); ancla constant text := 'fs := public.apih_fases(pr);';
begin
  if position('apih_imp_limites' in f) = 0 then
    if position(ancla in f) = 0 then raise exception 'APIH: cambió apih_importar_iniciativas; revisar el control de textos'; end if;
    execute replace(replace(f, ancla, ancla || ' perform public.apih_imp_limites(x);'), 'm = '''' or length(s ->> ''nombre'') > 120 + 400 then', 'm = '''' then');
  end if;
end $do$;

revoke all on function public.apih_guardar_cfg_int(jsonb), public.apih_migrar_fase(jsonb, text, text), public.apih_cfg_en_uso(), public.apih_imp_cabe(jsonb, int, text), public.apih_imp_limites(jsonb) from public, anon, authenticated;
