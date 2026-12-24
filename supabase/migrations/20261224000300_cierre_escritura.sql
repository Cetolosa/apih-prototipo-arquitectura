-- Cierre de puertas de escritura y lectura, y campo «inPres» de los formularios.

-- 1. La escritura entra solo por las funciones apih_* (todas SECURITY DEFINER). La vista y la tabla quedan de solo lectura.
revoke all on public.registros_v from public, anon, authenticated;
grant select on public.registros_v to authenticated;
revoke insert, update, delete, truncate, references, trigger on public.registros from anon, authenticated;

-- 2. Los movimientos de una iniciativa solo se entregan a quien puede verla.
CREATE OR REPLACE FUNCTION public.apih_etapas(p_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r public.registros; j jsonb; es_prop boolean; fs text[]; idx int; ult text; out jsonb := '[]'::jsonb; f text; k int := 0; e text; est text[]; etiqueta text;
begin
  select * into r from public.registros where lista in ('APIH_Proyectos', 'APIH_Propuestas') and id = p_id and left(substr(datos, 4), 1) = '{'
    and public.apih_rol() is not null and public.apih_ve_area(area)   /* misma regla que la lectura: lo que no se ve, «no existe» */;
  if not found then raise exception 'APIH: la iniciativa % no existe', p_id using errcode = 'P0002'; end if;
  j := substr(r.datos, 4)::jsonb; es_prop := r.lista = 'APIH_Propuestas'; fs := public.apih_fases(es_prop); idx := array_position(fs, j ->> 'fase'); ult := fs[cardinality(fs)];
  if j ->> 'estado' = any (case when es_prop then array['Aprobada','Rechazada','Retirada'] else array['Finalizado','Cancelado'] end) then return out; end if;
  if j ->> 'estado' <> 'Stand By' then
    foreach f in array fs loop
      k := k + 1;
      if k <> idx then out := out || jsonb_build_object('id', 'f:' || f, 'g', 'Mover de fase', 't', (case when k > idx then 'Avanzar a ' else 'Volver a ' end) || f, 'kind', 'fase', 'to', f, 'gates', public.apih_compuertas(p_id, f)); end if;
    end loop;
    if es_prop and j ->> 'fase' = ult then out := out || jsonb_build_object('id', 'aprobar', 'g', 'Mover de fase', 't', 'Aprobar y crear proyecto', 'kind', 'aprobar', 'gates', public.apih_compuertas_aprobar(p_id)); end if;
    if not es_prop and j ->> 'fase' = ult then out := out || jsonb_build_object('id', 'e:Finalizado', 'g', 'Mover de fase', 't', 'Finalizar proyecto', 'kind', 'estado', 'estado', 'Finalizado', 'gates', public.apih_compuertas(p_id, 'Cierre'), 'motivo', false, 'rev', false); end if;
  end if;
  est := case when es_prop then array['Vigente','En espera','Stand By','Rechazada','Retirada'] else array['En curso','Pausado','Stand By','Cancelado'] end;
  foreach e in array est loop
    if e = j ->> 'estado' then continue; end if;
    etiqueta := case e when 'Pausado' then 'Pausar' when 'En espera' then 'Poner en espera' when 'Stand By' then 'Dejar en Stand By' when 'Cancelado' then 'Cancelar proyecto'
                       when 'Rechazada' then 'Rechazar propuesta' when 'Retirada' then 'Retirar propuesta' when 'En curso' then 'Reactivar proyecto' when 'Vigente' then 'Reactivar propuesta' else e end;
    out := out || jsonb_build_object('id', 'e:' || e, 'g', 'Cambiar estado', 't', etiqueta, 'kind', 'estado', 'estado', e, 'gates', '[]'::jsonb,
             'motivo', e = any (array['En espera','Pausado','Stand By','Rechazada','Retirada','Cancelado']), 'rev', e = any (array['En espera','Pausado']));
  end loop;
  return out;
end $function$;

-- Uso interno (las llaman funciones del servidor, no la aplicación).
revoke execute on function public.apih_g(text, boolean), public.apih_compuertas(text, text), public.apih_compuertas_aprobar(text),
  public.apih_faltan_aprobar(text), public.apih_faltan_transicion(text, text) from public, anon, authenticated;

-- 3. Sin sesión no se ejecuta ninguna función de APIH (authenticated conserva exactamente las que ya tenía).
do $$ declare f record; begin
  for f in select p.oid::regprocedure as firma, has_function_privilege('authenticated', p.oid, 'execute') as usa
             from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname like 'apih\_%' loop
    if f.usa then execute format('grant execute on function %s to authenticated', f.firma); end if;
    execute format('revoke execute on function %s from public, anon', f.firma);
  end loop;
end $$;

-- 4. Los formularios envían «inPres» (Incluir en presentación): faltaba en el catálogo y el guardado se rechazaba.
insert into public.apih_campos (lista, campo) values
  ('APIH_Proyectos', 'inPres'), ('APIH_Propuestas', 'inPres'), ('APIH_Riesgos', 'inPres'), ('APIH_Decisiones', 'inPres')
on conflict do nothing;
