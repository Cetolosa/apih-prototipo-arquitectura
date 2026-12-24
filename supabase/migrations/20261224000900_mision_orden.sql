-- Misión: ante la misma fecha se conserva el orden de lectura (en datos reales, la agrupación cambiaba ese orden).
CREATE OR REPLACE FUNCTION public.apih_mision(c jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ with hoy as materialized (select public.apih_hoy()::text d),
 reg as materialized (select row_number() over () n, r.lista, r.id, substr(r.datos, 4)::jsonb j from public.registros_v r
                       where r.lista in ('APIH_Hitos', 'APIH_Riesgos', 'APIH_Compromisos') and left(substr(r.datos, 4), 1) = '{'),
 hv as (select j ->> 'ini' ini, jsonb_build_object('id', id, 'nombre', j ->> 'nombre', 'fecha', j ->> 'fecha') x, j ->> 'fecha' f, n
          from reg, hoy where lista = 'APIH_Hitos' and coalesce(j ->> 'fecha', '') <> '' and j ->> 'fecha' < hoy.d
           and not (coalesce((j ->> 'completado')::boolean, false) and coalesce(j ->> 'fechaReal', '') <= hoy.d)),
 cv as (select j ->> 'ini' ini, jsonb_build_object('id', id, 'texto', j ->> 'texto', 'resp', j ->> 'resp', 'limite', j ->> 'limite') x, j ->> 'limite' f, n
          from reg, hoy where lista = 'APIH_Compromisos' and coalesce(j ->> 'estado', '') not in ('Cancelado', 'Cumplido')
           and coalesce(j ->> 'limite', '') <> '' and j ->> 'limite' < hoy.d),
 rv as (select j ->> 'ini' ini, jsonb_build_object('id', id, 'desc', j ->> 'desc', 'fRev', j ->> 'fRev', 'expo', c -> 'riesgos' -> id -> 'expo',
                 'por', case when coalesce(j ->> 'fRev', '') <> '' and j ->> 'fRev' < hoy.d then 'rev' else 'crit' end) x, id f, n
          from reg, hoy where lista = 'APIH_Riesgos' and coalesce(j ->> 'estado', '') <> 'Cerrado'
           and ((coalesce(j ->> 'fRev', '') <> '' and j ->> 'fRev' < hoy.d)
                or (coalesce((c -> 'riesgos' -> id ->> 'critico')::boolean, false) and trim(coalesce(j ->> 'mit', '')) = ''))),
 -- cada lista se agrupa una vez por iniciativa (antes se recorría entera por cada iniciativa: costo al cuadrado)
 ha as (select ini, jsonb_agg(x order by f, n) a from hv group by ini), ca as (select ini, jsonb_agg(x order by f, n) a from cv group by ini), ra as (select ini, jsonb_agg(x order by f, n) a from rv group by ini)
 select coalesce(jsonb_object_agg(k, jsonb_build_object('hit', coalesce(ha.a, '[]'::jsonb), 'cmp', coalesce(ca.a, '[]'::jsonb), 'rsk', coalesce(ra.a, '[]'::jsonb))), '{}'::jsonb)
   from jsonb_object_keys(coalesce(c -> 'ini', '{}'::jsonb)) k left join ha on ha.ini = k left join ca on ca.ini = k left join ra on ra.ini = k $function$;
