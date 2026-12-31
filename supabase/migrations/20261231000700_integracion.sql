-- Integración: 20261231000500 volvió a crear apih_solicitar_cambio sin la moneda que agregó 20261231000200.
do $mig$
begin
  if position($t$'moneda'$t$ in pg_get_functiondef('public.apih_solicitar_cambio(text,text,text,text,text,date,numeric)'::regprocedure)) = 0 then
    perform apih_idx.parchar('public.apih_solicitar_cambio(text,text,text,text,text,date,numeric)', $v$'pNue', coalesce(p_pnue, 0), $v$,
      $n$'pNue', coalesce(p_pnue, 0), 'moneda', coalesce(i ->> 'moneda', 'CLP'), $n$);
  end if;
  -- al editar una solicitud y cambiarla de iniciativa, pasa a la moneda de la nueva
  if position($t$'moneda'$t$ in pg_get_functiondef('public.apih_guardar_cambio(text,jsonb,jsonb)'::regprocedure)) = 0 then
    perform apih_idx.parchar('public.apih_guardar_cambio(text,jsonb,jsonb)', $v$if otra_fecha then c := $v$,
      $n$if otra_ini then c := c || jsonb_build_object('moneda', coalesce(i ->> 'moneda', 'CLP')); end if;
  if otra_fecha then c := $n$);
  end if;
end $mig$;
