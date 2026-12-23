-- Hoja de ruta: la línea de tiempo admite el tramo «inicio» (inicio o discovery), con color propio en la lámina.
create or replace function public.apih_ruta_campos(p jsonb, p_origen text) returns jsonb language plpgsql immutable as
$$ declare k text; v jsonb; b jsonb; out jsonb := '{}'::jsonb; bs jsonb;
begin
  if p is null or jsonb_typeof(p) <> 'object' then perform public.apih_err('«' || p_origen || '» debe ser un objeto', p_origen); end if;
  for k, v in select * from jsonb_each(p) loop
    if k in ('nombre', 'desc', 'foco', 'avance', 'hito', 'riesgo') then
      if jsonb_typeof(v) <> 'string' then perform public.apih_err('«' || k || '» debe ser texto', k); end if;
      if length(v #>> '{}') > 300 then perform public.apih_err('«' || k || '» admite hasta 300 caracteres', k); end if;
      out := out || jsonb_build_object(k, btrim(v #>> '{}'));
    elsif k = 'barras' then
      if jsonb_typeof(v) <> 'array' or jsonb_array_length(v) > 6 then perform public.apih_err('la línea de tiempo admite hasta 6 tramos', k); end if;
      bs := '[]'::jsonb;
      for b in select * from jsonb_array_elements(v) loop
        if jsonb_typeof(b) <> 'object' or btrim(coalesce(b ->> 't', '')) = '' or length(b ->> 't') > 80 then perform public.apih_err('cada tramo necesita un texto de hasta 80 caracteres', k); end if;
        if coalesce(b ->> 'de', '') !~ '^\d{4}-(0[1-9]|1[0-2])$' or coalesce(b ->> 'a', '') !~ '^\d{4}-(0[1-9]|1[0-2])$' or (b ->> 'a') < (b ->> 'de') then
          perform public.apih_err('cada tramo necesita meses «de» y «a» (AAAA-MM), en orden', k); end if;
        if coalesce(b ->> 'e', '') not in ('actual', 'siguiente', 'inicio', 'diseno', 'hito') then perform public.apih_err('el tipo de tramo es actual, siguiente, inicio, diseno o hito', k); end if;
        bs := bs || jsonb_build_array(jsonb_build_object('t', btrim(b ->> 't'), 'de', b ->> 'de', 'a', b ->> 'a', 'e', b ->> 'e'));
      end loop;
      out := out || jsonb_build_object(k, bs);
    end if;
  end loop;
  return out;
end $$;
