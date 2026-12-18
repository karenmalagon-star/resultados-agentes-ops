-- ============================================================================
-- 041 · Resumen guardado: el cálculo del mes se hace cuando llega información
--       o cuando alguien guarda un cambio, y las pantallas leen lo guardado.
-- Incidente 16–18 dic-2026 (D-045) · diseño de Daniel (input 41, 18-dic-2026)
--
-- Antes: cada pestaña abierta en Resumen pedía var_resumen_mes + var_novedades_mes
-- cada minuto (unas 264 veces por hora). Esos dos cálculos eran el 76 % de todo
-- el trabajo de la base desde el 10-nov.
--
-- Ahora:
--   · var_cambios        contador que sube con cualquier cambio en las tablas var_*
--                        (asignaciones, llegadas tarde, auditoría, metas, personas…).
--   · var_resumen_guardado  el último resultado del mes en curso (una fila por mes).
--   · var_resumen_recalcular()  calcula y guarda. La llama el cron a los minutos
--                        6,16,…,56 (después de sync-sgn :02 y events-history-append :05/:35)
--                        entre las 06:00 y las 22:59 de Colombia.
--   · var_resumen_leer(mes)  lo que llama la Edge: devuelve lo guardado si está al día
--                        (mismo contador, mismo día y menos de 12 minutos); si no,
--                        recalcula en ese momento. Los meses que no son el actual se
--                        calculan al pedirlos, como antes.
-- No cambia ningún cálculo: var_resumen_mes y var_novedades_mes quedan intactas.
-- ============================================================================

create table if not exists public.var_cambios (
  id boolean primary key default true check (id),
  seq bigint not null default 0,
  cambiado_en timestamptz not null default now()
);
insert into public.var_cambios (id) values (true) on conflict (id) do nothing;
alter table public.var_cambios enable row level security;
revoke all on public.var_cambios from public, anon, authenticated;

create table if not exists public.var_resumen_guardado (
  mes date primary key,
  resumen jsonb not null,
  novedades jsonb,
  novedades_error boolean not null default false,
  seq bigint not null,
  hoy date not null,
  calculado_en timestamptz not null default now(),
  ms integer,
  origen text
);
alter table public.var_resumen_guardado enable row level security;
revoke all on public.var_resumen_guardado from public, anon, authenticated;

-- Cualquier escritura en una tabla var_* sube el contador (una vez por sentencia).
create or replace function public.var_cambio_tg() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $fn$
begin
  update public.var_cambios set seq = seq + 1, cambiado_en = now() where id;
  return null;
end $fn$;
revoke all on function public.var_cambio_tg() from public, anon, authenticated;

do $do$
declare t text;
begin
  for t in select c.relname from pg_class c
            where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname like 'var\_%'
              and c.relname not in ('var_cambios', 'var_resumen_guardado')
            order by 1
  loop
    execute format('drop trigger if exists trg_var_cambio on public.%I', t);
    execute format('create trigger trg_var_cambio after insert or update or delete on public.%I for each statement execute function public.var_cambio_tg()', t);
  end loop;
end $do$;

-- Calcula y guarda el mes. p_origen: 'cron' (siempre calcula; si otro cálculo está en curso, no hace nada)
-- o 'lectura' (espera al cálculo en curso y, si lo guardado ya quedó al día, no repite).
create or replace function public.var_resumen_recalcular(p_mes date default null, p_origen text default 'cron') returns boolean
language plpgsql security definer set search_path = public, pg_temp as $fn$
declare
  hoy date := var_hoy_col();
  m date := coalesce(p_mes, date_trunc('month', hoy)::date);
  s0 bigint; t0 timestamptz := clock_timestamp();
  g record; r jsonb; n jsonb; nerr boolean := false;
begin
  if p_origen = 'lectura' then
    perform pg_advisory_xact_lock(41001, (m - date '2000-01-01'));
  elsif not pg_try_advisory_xact_lock(41001, (m - date '2000-01-01')) then
    return false;
  end if;
  select seq into s0 from var_cambios where id;
  if p_origen = 'lectura' then
    select x.seq, x.hoy, x.calculado_en into g from var_resumen_guardado x where x.mes = m;
    if found and g.seq = s0 and g.hoy = hoy and g.calculado_en > clock_timestamp() - interval '12 minutes' then return true; end if;
  end if;
  r := var_resumen_mes(m, null, null, null);
  begin
    n := var_novedades_mes(m, null, null, null);
  exception when query_canceled then raise;
            when others then nerr := true; n := null; raise warning 'var_resumen_recalcular: novedades falló: %', sqlerrm;
  end;
  insert into var_resumen_guardado as x (mes, resumen, novedades, novedades_error, seq, hoy, calculado_en, ms, origen)
  values (m, r, n, nerr, s0, hoy, clock_timestamp(), (extract(epoch from clock_timestamp() - t0) * 1000)::int, p_origen)
  on conflict (mes) do update set resumen = excluded.resumen, novedades = excluded.novedades, novedades_error = excluded.novedades_error,
    seq = excluded.seq, hoy = excluded.hoy, calculado_en = excluded.calculado_en, ms = excluded.ms, origen = excluded.origen;
  return true;
end $fn$;
revoke all on function public.var_resumen_recalcular(date, text) from public, anon, authenticated;

-- Lo que llama la Edge para la vista normal del Resumen (mes, sin día ni rango).
create or replace function public.var_resumen_leer(p_mes date) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $fn$
declare
  hoy date := var_hoy_col();
  actual date := date_trunc('month', hoy)::date;
  s bigint; g var_resumen_guardado; n jsonb; nerr boolean := false; al_dia boolean;
begin
  if extract(day from p_mes) <> 1 then raise exception 'El mes debe ser el día 1' using errcode = 'P0010'; end if;
  if p_mes <> actual then   -- otros meses: al pedirlos, como antes
    begin
      n := var_novedades_mes(p_mes, null, null, null);
    exception when query_canceled then raise;
              when others then nerr := true; n := null;
    end;
    return jsonb_build_object('resumen', var_resumen_mes(p_mes, null, null, null), 'novedades', n, 'novedades_error', nerr, 'calculado_en', clock_timestamp(), 'guardado', false);
  end if;
  select seq into s from var_cambios where id;
  select * into g from var_resumen_guardado where mes = p_mes;
  al_dia := found and g.seq = s and g.hoy = hoy and g.calculado_en > clock_timestamp() - interval '12 minutes';
  if not al_dia then
    perform var_resumen_recalcular(p_mes, 'lectura');
    select * into g from var_resumen_guardado where mes = p_mes;
  end if;
  return jsonb_build_object('resumen', g.resumen, 'novedades', g.novedades, 'novedades_error', g.novedades_error, 'calculado_en', g.calculado_en, 'guardado', true);
end $fn$;
alter function public.var_resumen_leer(date) set statement_timeout = '30s';
revoke all on function public.var_resumen_leer(date) from public, anon, authenticated;
grant execute on function public.var_resumen_leer(date), public.var_resumen_recalcular(date, text) to service_role;

-- Cron: después de cada llegada de información (06:00–22:59 Col = 11:00–03:59 UTC).
select cron.unschedule(jobid) from cron.job where jobname = 'var-resumen-10m';
select cron.schedule('var-resumen-10m', '6,16,26,36,46,56 0-3,11-23 * * *', $cmd$select public.var_resumen_recalcular(null, 'cron')$cmd$);

-- ---------- verificación (paso b, aparte: no hace cambios de estructura, así las tablas no quedan bloqueadas mientras calcula) ----------
-- Si algo no cuadra lanza un error; en ese caso se deshace la 041 con: drop de los triggers trg_var_cambio, de las tres funciones,
-- de las dos tablas y cron.unschedule('var-resumen-10m').

do $do$
declare m date := date_trunc('month', var_hoy_col())::date; s1 bigint; s2 bigint; g var_resumen_guardado; l jsonb; r jsonb; n jsonb; nt int;
begin
  select count(*) into nt from pg_trigger where tgname = 'trg_var_cambio' and not tgisinternal;
  if nt < 15 then raise exception '041: solo % tablas quedaron con trg_var_cambio', nt; end if;
  -- el contador sube con una escritura (aunque no toque filas)
  select seq into s1 from var_cambios where id;
  update var_medio_gestion set nombre = nombre where false;
  select seq into s2 from var_cambios where id;
  if s2 <> s1 + 1 then raise exception '041: el contador no subió (% → %)', s1, s2; end if;
  -- leer calcula, guarda y devuelve lo mismo que el cálculo directo (misma transacción = misma hora)
  l := var_resumen_leer(m);
  r := var_resumen_mes(m, null, null, null);
  n := var_novedades_mes(m, null, null, null);
  if l->'resumen' is distinct from r then raise exception '041: el Resumen guardado no es igual al calculado'; end if;
  if l->'novedades' is distinct from n then raise exception '041: Novedades guardado no es igual al calculado'; end if;
  select * into g from var_resumen_guardado where mes = m;
  if g.seq <> s2 or g.origen <> 'lectura' then raise exception '041: lo guardado quedó con contador % (esperado %) y origen %', g.seq, s2, g.origen; end if;
  -- segunda lectura: no recalcula (misma marca de tiempo)
  l := var_resumen_leer(m);
  if (l->>'calculado_en')::timestamptz <> g.calculado_en then raise exception '041: la segunda lectura recalculó'; end if;
  -- tras un cambio, la lectura recalcula
  update var_medio_gestion set nombre = nombre where false;
  l := var_resumen_leer(m);
  if (l->>'calculado_en')::timestamptz = g.calculado_en then raise exception '041: tras un cambio no recalculó'; end if;
  raise notice '041 verificada: % tablas con contador; guardado = calculado; relectura sin recalcular; recalcula tras un cambio', nt;
end $do$;
