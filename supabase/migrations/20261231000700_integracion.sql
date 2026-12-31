-- Integración: 20261231000500 volvió a crear apih_solicitar_cambio sin la moneda que agregó 20261231000200.
do $mig$
begin
  if position($t$'moneda'$t$ in pg_get_functiondef('public.apih_solicitar_cambio(text,text,text,text,text,date,numeric)'::regprocedure)) = 0 then
    perform apih_idx.parchar('public.apih_solicitar_cambio(text,text,text,text,text,date,numeric)', $v$'pNue', coalesce(p_pnue, 0), $v$,
      $n$'pNue', coalesce(p_pnue, 0), 'moneda', coalesce(i ->> 'moneda', 'CLP'), $n$);
  end if;
  -- al editar una solicitud: el monto queda en la moneda en que se escribió; nunca se reetiqueta un número de otra moneda
  if position($t$'moneda'$t$ in pg_get_functiondef('public.apih_guardar_cambio(text,jsonb,jsonb)'::regprocedure)) = 0 then
    perform apih_idx.parchar('public.apih_guardar_cambio(text,jsonb,jsonb)', $v$if otra_fecha then c := $v$,
      $n$if otra_ini and pnue > 0 and pnue = coalesce(nullif(c0 ->> 'pNue', '')::numeric, 0)
     and coalesce(c0 ->> 'moneda', (select coalesce(substr(o.datos, 4)::jsonb ->> 'moneda', 'CLP') from public.registros o where o.id = c0 ->> 'ini' and o.lista in ('APIH_Proyectos', 'APIH_Propuestas')), coalesce(i ->> 'moneda', 'CLP')) <> coalesce(i ->> 'moneda', 'CLP') then
    raise exception 'APIH: el presupuesto se pidió en otra moneda y esa iniciativa está en %: ingresa el monto en %', coalesce(i ->> 'moneda', 'CLP'), coalesce(i ->> 'moneda', 'CLP') using errcode = '22023', hint = 'pNue'; end if;
  if otro_monto then c := c || jsonb_build_object('moneda', coalesce(i ->> 'moneda', 'CLP')); end if;
  if otra_fecha then c := $n$);
  end if;
  -- sin gasto registrado, la ejecución de una iniciativa es «no disponible» (igual que la ficha y la API corporativa)
  if position('t.hg' in pg_get_functiondef('public.apih_finanzas(text[],text)'::regprocedure)) = 0 then
    perform apih_idx.parchar('public.apih_finanzas(text[],text)', $v$v.presupuesto pr, v.gastado ga,$v$, $n$v.presupuesto pr, v.gastado ga, coalesce(substr(x.datos, 4)::jsonb ->> 'gastado', '') <> '' hg,$n$);
    perform apih_idx.parchar('public.apih_finanzas(text[],text)', $v$public.apih_indicador(t.pr, t.ga, t.be,$v$, $n$public.apih_indicador(t.pr, case when t.hg then t.ga end, t.be,$n$);
  end if;
end $mig$;
