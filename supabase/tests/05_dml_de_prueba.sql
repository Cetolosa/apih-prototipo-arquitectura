-- Solo pruebas: reabre la escritura directa (cerrada en 20261224000300) para seguir probando RLS y disparadores como segunda barrera.
-- Se carga DESPUÉS de 128_permisos.sql, que verifica los permisos reales.
grant insert, update, delete on public.registros to authenticated;
-- y las compuertas internas, que las pruebas de cálculo y contrato llaman sueltas.
grant execute on function public.apih_g(text, boolean), public.apih_compuertas(text, text), public.apih_compuertas_aprobar(text), public.apih_faltan_aprobar(text), public.apih_faltan_transicion(text, text) to authenticated;
