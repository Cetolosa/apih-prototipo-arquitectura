-- Volumen: la vista evaluaba los permisos fila por fila. Ahora evalúa cada área (y cada par lista + área) una sola vez,
-- con las MISMAS funciones de permisos (la regla sigue en un solo lugar). Mismas columnas, filas y valores.
-- apih_escribe no usa el id; apih_lee_config y apih_es_dueno solo restringen filas de APIH_Config.
create or replace view public.registros_v as
select r.lista, r.id, r.actualizado, r.modificado_por, r.area,
       case when (select public.apih_ve_montos()) then r.datos
            else public.apih_datos_sin_montos(r.lista, r.datos) end as datos,
       (case when r.area is null then
               case when r.lista = 'APIH_Config' then false else public.apih_escribe(r.lista, r.id, r.area) end
             else (r.lista, r.area) in (select d.lista, d.area from (select distinct x.lista, x.area from public.registros x where x.area is not null offset 0) d
                                         where public.apih_escribe(d.lista, '', d.area)) end
        and (r.lista <> 'APIH_Config' or public.apih_es_dueno(r.lista, r.id, r.propietario))) as puede_editar
from public.registros r
where (select public.apih_rol()) is not null
  and (case when r.area is null then (select public.apih_ve_area(null))
            else r.area in (select d.area from (select distinct y.area from public.registros y offset 0) d where d.area is not null and public.apih_ve_area(d.area)) end)
  and r.lista <> 'APIH_Claves'
  and (r.lista <> 'APIH_Config' or (public.apih_lee_config(r.lista, r.id) and public.apih_es_dueno(r.lista, r.id, r.propietario)));
revoke all on public.registros_v from public, anon, authenticated;
grant select on public.registros_v to authenticated;
