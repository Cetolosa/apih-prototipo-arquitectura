-- =====================================================================================
-- APIH Prototipo · Lectura por pantalla: apih_responsables (nombres del filtro «Responsable»). Sin exponer.
-- Referencia: api/src/commands/contadores.ts (responsables) del Corporativo: quienes responden un hito, son dueños de un riesgo
-- o solicitan una decisión (no las de iniciativas en Stand By), sobre lo que la persona ve.
-- Se mantiene un conteo por persona, iniciativa y alcance: la lectura no recorre los hitos, riesgos ni decisiones.
-- =====================================================================================
drop function if exists apih_idx.fila_persona(text, text, jsonb);
drop table if exists apih_idx.personas;

create table apih_idx.personas (
  persona   text collate "C" not null,
  ini       text collate "C" not null,
  lista     text not null,
  area      text not null,               -- alcance de las filas ('' = sin área)
  toks      text[] not null,
  comun     boolean not null,
  con_ficha boolean not null,
  n         bigint not null,
  primary key (persona, ini, lista, area)
);
alter table apih_idx.personas enable row level security;

-- la persona que responde una fila según su lista, y su iniciativa; nada si falta alguna
create or replace function apih_idx.fila_persona(p_lista text, p_area text, j jsonb) returns setof apih_idx.personas language sql immutable as
$$ select left(v.persona, 300), left(j ->> 'ini', 300), p_lista, coalesce(p_area, ''), t,
          (not exists (select 1 from unnest(t) x where x not like '@%') or 'Transversal' = any(t)) and not '@__huerfano' = any(t),
          exists (select 1 from unnest(t) x where x like '@%'), 1::bigint
     from (select j ->> case p_lista when 'APIH_Hitos' then 'resp' when 'APIH_Riesgos' then 'dueno' when 'APIH_Decisiones' then 'solicita' end persona) v,
          (select public.apih_areas(p_area) t) a
    where v.persona <> '' and j ->> 'ini' <> '' $$;

create or replace function apih_idx.sumar_persona(p_signo int, p_lista text, p_area text, p_datos text) returns void language plpgsql security definer set search_path = public as
$$ declare f apih_idx.personas;
begin
  select * into f from apih_idx.fila_persona(p_lista, p_area, apih_idx.json_de(p_datos));
  if not found then return; end if;
  f.n := p_signo;
  insert into apih_idx.personas as t select (f).* on conflict (persona, ini, lista, area) do update set n = t.n + excluded.n;
  if p_signo < 0 then
    delete from apih_idx.personas t where t.persona = f.persona and t.ini = f.ini and t.lista = f.lista and t.area = f.area and t.n = 0;
  end if;
end $$;

create or replace function apih_idx.al_escribir_persona() returns trigger language plpgsql security definer set search_path = public as
$$ begin
  if tg_op = 'UPDATE' and (new.lista, new.id, new.datos) is not distinct from (old.lista, old.id, old.datos) and new.area is not distinct from old.area then return null; end if;
  if tg_op <> 'INSERT' and old.lista in ('APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones') then perform apih_idx.sumar_persona(-1, old.lista, old.area, old.datos); end if;
  if tg_op <> 'DELETE' and new.lista in ('APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones') then perform apih_idx.sumar_persona(1, new.lista, new.area, new.datos); end if;
  return null;
end $$;

create or replace function apih_idx.vaciar_personas() returns trigger language plpgsql security definer set search_path = public as
$$ begin truncate apih_idx.personas; return null; end $$;

create or replace function apih_idx.reconstruir_personas() returns void language plpgsql security definer set search_path = public as
$$ begin
  lock table public.registros in share row exclusive mode;
  truncate apih_idx.personas;
  insert into apih_idx.personas
  select f.persona, f.ini, f.lista, f.area, f.toks, f.comun, f.con_ficha, count(*)
    from (select lista, area, apih_idx.json_de(datos) j from public.registros where lista in ('APIH_Hitos', 'APIH_Riesgos', 'APIH_Decisiones') offset 0) q
   cross join lateral apih_idx.fila_persona(q.lista, q.area, q.j) f
   group by 1, 2, 3, 4, 5, 6, 7;
  analyze apih_idx.personas;
end $$;

drop trigger if exists apih_idx_personas on public.registros;
create trigger apih_idx_personas after insert or update or delete on public.registros for each row execute function apih_idx.al_escribir_persona();
drop trigger if exists apih_idx_personas_vaciar on public.registros;
create trigger apih_idx_personas_vaciar after truncate on public.registros for each statement execute function apih_idx.vaciar_personas();

revoke all on all tables in schema apih_idx from public, anon, authenticated;
revoke all on all functions in schema apih_idx from public, anon, authenticated;
select apih_idx.reconstruir_personas();

-- condición sobre apih_idx.personas h: lo que ve la persona ($1 sus fichas, $2 sus áreas), sin las decisiones de iniciativas en Stand By que ve
create or replace function apih_idx.ve_personas(p public.perfiles) returns text language sql immutable as
$$ select case when public.apih_restringido(p) then '(h.toks && $1 or not h.con_ficha)'
               when p.rol = 'admin' or p.app_rol = 'Responsable' or p.ve_todo then 'true'
               else '(h.comun or h.toks && $2)' end
          || ' and not (h.lista = ''APIH_Decisiones'' and exists (select 1 from apih_idx.iniciativas i where i.id = h.ini and i.estado = ''Stand By'' and '
          || case when public.apih_restringido(p) then '(i.toks && $1 or not i.con_ficha)'
                  when p.rol = 'admin' or p.app_rol = 'Responsable' or p.ve_todo then 'true'
                  else '(i.comun or i.toks && $2)' end || '))' $$;
revoke all on function apih_idx.ve_personas(public.perfiles) from public, anon, authenticated;

create or replace function public.apih_responsables() returns jsonb language plpgsql stable security definer set search_path = public as
$$
declare p public.perfiles; r jsonb;
begin
  select * into p from public.perfiles x where x.email = public.apih_email() and x.activo;
  if p.email is null then return '[]'::jsonb; end if;
  -- salta de un nombre al siguiente por el índice y, en cada uno, basta una fila visible
  execute 'with recursive s(persona) as (
             (select persona from apih_idx.personas order by persona limit 1)
             union all
             select (select x.persona from apih_idx.personas x where x.persona > s.persona order by x.persona limit 1) from s where s.persona is not null)
           select coalesce(jsonb_agg(s.persona order by s.persona), ''[]'') from s
            where s.persona is not null and exists (select 1 from apih_idx.personas h where h.persona = s.persona and ' || apih_idx.ve_personas(p) || ')'
    into r using public.apih_tok(p.proyectos), p.areas;
  return r;
end $$;
revoke all on function public.apih_responsables() from public, anon, authenticated;
