-- Guardado: una operación no se aplica dos veces; sin cabecera o sin sesión no hace nada; la tabla no se lee desde fuera
begin;
do $$
declare yo text; n int;
begin
  select email into yo from public.perfiles where rol = 'admin' and coalesce(activo, true) limit 1;
  perform set_config('request.headers', '', true); perform public.apih_antes();
  perform set_config('request.jwt.claims', json_build_object('email', yo, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim', current_setting('request.jwt.claims'), true);
  perform set_config('request.headers', '{"x-apih-op":"op-1"}', true);
  perform public.apih_antes();
  begin
    perform public.apih_antes(); raise exception 'FALLA guardado: la operación se aplicó dos veces';
  exception when unique_violation then null; end;
  perform set_config('request.headers', '{"x-apih-op":"op-2"}', true); perform public.apih_antes();
  select count(*) into n from public.apih_operaciones where email = yo;
  if n <> 2 then raise exception 'FALLA guardado: se esperaban 2 operaciones, hay %', n; end if;
  if has_table_privilege('authenticated', 'public.apih_operaciones', 'select') then raise exception 'FALLA guardado: apih_operaciones es legible'; end if;
  raise notice 'ok  guardado: la misma operación no se aplica dos veces';
end $$;
rollback;
