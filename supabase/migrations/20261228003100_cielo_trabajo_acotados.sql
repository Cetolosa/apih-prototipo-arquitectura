-- =====================================================================================
-- APIH Prototipo · apih_cielo(p_filtros) y apih_trabajo(p_filtros): solo lo pedido y lo propio. Sin exponer.
-- Referencia: api/src/commands/cielo.ts (lectorCielo) y trabajo.ts (lectorDe) del Corporativo: cada dato es igual al del
-- cálculo completo. Las funciones sin argumentos no cambian.
-- La versión acotada es la MISMA función publicada, copiada cambiando de dónde lee (registros_v → solo las filas pedidas):
-- si una migración posterior cambia apih_calculos_base, apih_cielo_de o apih_trabajo_de, hay que volver a ejecutar esta.
-- =====================================================================================

-- las compuertas y ventanas buscan por iniciativa en registros: sin índice, cada iniciativa recorre toda la lista
create index if not exists apih_registros_ini_idx on public.registros (lista, ((substr(datos, 4)::jsonb ->> 'ini')))
  where lista in ('APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones') and left(substr(datos, 4), 1) = '{';

-- Las filas cuyas claves deja el pedido en apih.acotar, con los mismos permisos y montos ocultos que registros_v.
create or replace function apih_idx.vista_acotada() returns table (lista text, id text, datos text, area text, actualizado timestamptz)
language plpgsql stable security definer set search_path = public as
$$ #variable_conflict use_column
declare montos boolean := public.apih_ve_montos();
begin
  if public.apih_rol() is null then return; end if;
  return query
  select r.lista, r.id, case when montos then r.datos else public.apih_datos_sin_montos(r.lista, r.datos) end, r.area, r.actualizado
    from (select distinct k ->> 0 l, k ->> 1 i from jsonb_array_elements(current_setting('apih.acotar')::jsonb) k offset 0) k
    join public.registros r on r.lista = k.l and r.id = k.i
   where public.apih_ve_area(r.area)
   order by r.lista, r.id collate "C";
end $$;

do $$
declare
  d text;
  function_de constant text[] := array['apih_calculos_base()', 'apih_trabajo_de(jsonb)', 'apih_cielo_de(jsonb)'];
  f text;
begin
  foreach f in array function_de loop
    d := pg_get_functiondef(('public.' || f)::regprocedure);
    if position('public.registros_v' in d) = 0 then raise exception 'sin registros_v en %', f; end if;
    d := replace(d, 'public.registros_v', 'apih_idx.vista_acotada()');
    d := replace(d, 'FUNCTION public.' || split_part(f, '(', 1), 'FUNCTION apih_idx.acotado_' || split_part(f, '(', 1));
    if f = 'apih_cielo_de(jsonb)' then
      -- el porcentaje de la cartera sale del resumen de tenedores, y solo hay racha de quien llama y de la persona pedida
      if position('pct := case when on_ + off_ > 0 then round(on_::numeric / (on_ + off_) * 100)::int else 0 end;' in d) = 0
         or position('into lids from unnest(ids) i where coalesce(M -> i ->> ''lider'', '''') <> '''';' in d) = 0 then
        raise exception 'apih_cielo_de cambió: revisar la copia acotada';
      end if;
      d := replace(d, 'pct := case when on_ + off_ > 0 then round(on_::numeric / (on_ + off_) * 100)::int else 0 end;', 'pct := current_setting(''apih.pct'')::int;');
      d := replace(d, 'into lids from unnest(ids) i where coalesce(M -> i ->> ''lider'', '''') <> '''';',
                      'into lids from unnest(ids) i where coalesce(M -> i ->> ''lider'', '''') <> '''' and M -> i ->> ''lider'' in (me, current_setting(''apih.persona''));');
    end if;
    execute d;
  end loop;
end $$;

-- códigos de una lista de textos del pedido: únicos, no vacíos, hasta 100 caracteres y 200 como máximo
create or replace function apih_idx.codigos(j jsonb) returns text[] language sql immutable as
$$ select coalesce(array(select v from (select e #>> '{}' v, min(o) o from jsonb_array_elements(j) with ordinality z(e, o)
                          where jsonb_typeof(e) = 'string' and e #>> '{}' <> '' and length(e #>> '{}') <= 100 group by 1) q order by o limit 200), '{}') $$;

create or replace function apih_idx.quien_llama() returns text language sql stable security definer set search_path = public as
$$ select coalesce((select coalesce(nullif(nombre, ''), email) from public.perfiles where email = public.apih_email()), '') $$;

-- iniciativas que lidera alguno de los nombres
create or replace function apih_idx.lideradas(p_personas text[]) returns text[] language sql stable security definer set search_path = public as
$$ select coalesce(array(select i.id from unnest(p_personas) p join apih_idx.iniciativas i on i.lider_k = left(p, 300) and i.lider = p where p <> ''), '{}') $$;

create or replace function public.apih_cielo(p_filtros jsonb) returns jsonb language plpgsql security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  pedidas text[]; persona text; me text; pct int; inis text[]; claves jsonb; r jsonb;
begin
  if jsonb_typeof(f -> 'inis') is distinct from 'array' then return public.apih_cielo(); end if;
  if public.apih_rol() is null or coalesce(public.apih_cfg() ->> 'cieloOn', 'true') = 'false' then return public.apih_cielo_de('{}'::jsonb); end if;
  pct := (apih_idx.cartera('') ->> 'pct')::int;
  if pct is null then return public.apih_cielo(); end if;   -- sin resumen al día hay que calcular todo: no conviene acotar
  pedidas := apih_idx.codigos(f -> 'inis');
  persona := case when jsonb_typeof(f -> 'persona') = 'string' then left(f ->> 'persona', 200) else '' end;
  me := apih_idx.quien_llama();
  inis := array(select distinct x from unnest(pedidas || apih_idx.lideradas(array[me, persona])) x);
  select coalesce(jsonb_agg(jsonb_build_array(l, i)), '[]') into claves from (
    select l, x i from unnest(inis) x cross join unnest(array['APIH_Proyectos', 'APIH_Propuestas']) l
    union all select h.lista, h.id from apih_idx.tenedores_hijas h where h.ini = any (inis)
    -- lo que cuentan las insignias de quien llama en otras iniciativas
    union all select t.origen, t.reg from apih_idx.tramites t where t.clase = 'cam' and left(t.persona, 300) = left(me, 300) and t.persona = me and me <> ''
    union all select t.origen, t.reg from apih_idx.tramites t where t.clase = 'acu' and t.origen = 'APIH_Compromisos' and left(t.persona, 300) = left(me, 300) and t.persona = me and me <> ''
    union all select h.lista, h.id from apih_idx.tenedores_hijas h where h.autor is not null and left(h.autor, 300) = left(me, 300) and h.autor = me and me <> '') q;
  perform set_config('apih.acotar', claves::text, true), set_config('apih.pct', pct::text, true), set_config('apih.persona', persona, true);
  r := apih_idx.acotado_apih_cielo_de(apih_idx.acotado_apih_calculos_base());
  perform set_config('apih.acotar', '[]', true);
  return r;
end $$;

create or replace function public.apih_trabajo(p_filtros jsonb) returns jsonb language plpgsql security definer set search_path = public as
$$
declare
  f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  pedidas text[]; me text; inis text[]; propias jsonb; claves jsonb; r jsonb;
begin
  if jsonb_typeof(f -> 'senales') is distinct from 'array' then return public.apih_trabajo(); end if;
  if public.apih_rol() is null then return '{"senales":{},"trabajo":[]}'::jsonb; end if;
  pedidas := apih_idx.codigos(f -> 'senales');
  me := apih_idx.quien_llama();
  -- lo que está a nombre de quien llama, y las iniciativas que nombra
  select coalesce(jsonb_agg(jsonb_build_array(l, i)), '[]'), coalesce(array_agg(distinct ini) filter (where ini <> ''), '{}') into propias, inis from (
    select 'APIH_Riesgos' l, h.id i, h.ini from apih_idx.riesgos h where h.dueno = me and me <> ''
    union all select t.origen, t.reg, t.ini from apih_idx.tramites t where t.clase in ('dec', 'acu') and left(t.persona, 300) = left(me, 300) and t.persona = me and me <> '') q;
  inis := array(select distinct x from unnest(inis || pedidas || apih_idx.lideradas(array[me])) x);
  select propias || coalesce(jsonb_agg(jsonb_build_array(l, i)), '[]') into claves from (
    select l, x i from unnest(inis) x cross join unnest(array['APIH_Proyectos', 'APIH_Propuestas']) l
    union all select h.lista, h.id from apih_idx.tenedores_hijas h where h.ini = any (inis) and h.lista in ('APIH_Hitos', 'APIH_Riesgos')) q;
  perform set_config('apih.acotar', claves::text, true);
  r := apih_idx.acotado_apih_trabajo_de(apih_idx.acotado_apih_calculos_base());
  perform set_config('apih.acotar', '[]', true);
  -- las señales, solo de las iniciativas pedidas
  return jsonb_build_object('senales', coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(r -> 'senales') e where e.key = any (pedidas)), '{}'), 'trabajo', r -> 'trabajo');
end $$;

revoke all on all functions in schema apih_idx from public, anon, authenticated;
revoke all on function public.apih_cielo(jsonb), public.apih_trabajo(jsonb) from public, anon, authenticated;
