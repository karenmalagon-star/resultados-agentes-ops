-- Tareas programadas (pg_cron + pg_net) del dashboard "Resultados Agentes Ops".
-- Patron (desde 2026-08-26):
--   * cada llamada HTTP queda registrada en public.cron_calls con el nombre de su
--     funcion, para que las alertas puedan decir QUE fallo (net._http_response no
--     guarda la URL);
--   * la write_key se lee de app_config EN TIEMPO DE EJECUCION (subselect), de modo
--     que NO queda embebida en texto plano dentro de cron.job.
-- Los dos crons de SQL puro (events-history-append, cohort-history-append) no cambian.

-- 18-dic-2026 (pedido de Daniel): Refresh se trae cada 10 minutos (antes :00 y :30). El trabajo conserva su nombre
-- ('sync-refresh-30m') para no romper lo que lo referencia. Cada corrida tarda ~55 s; la función sigue saltándose las
-- horas fuera de 6:00–22:00 de Colombia.
select cron.schedule('sync-refresh-30m', '*/10 * * * *', $cmd$
  insert into public.cron_calls(req_id, fn)
  select net.http_post(
    url := 'https://sbiyedqpqtiqvlgentci.supabase.co/functions/v1/sync-refresh',
    headers := jsonb_build_object('Content-Type','application/json',
               'x-write-key', (select value from app_config where key='write_key')),
    body := '{}'::jsonb, timeout_milliseconds := 120000), 'sync-refresh';
$cmd$);

select cron.schedule('sync-panels-hourly', '10 * * * *', $cmd$
  insert into public.cron_calls(req_id, fn)
  select net.http_post(
    url := 'https://sbiyedqpqtiqvlgentci.supabase.co/functions/v1/sync-panels',
    headers := jsonb_build_object('Content-Type','application/json',
               'x-write-key', (select value from app_config where key='write_key')),
    body := '{}'::jsonb, timeout_milliseconds := 120000), 'sync-panels';
$cmd$);

select cron.schedule('sync-cohort-daily', '0 12 * * *', $cmd$
  insert into public.cron_calls(req_id, fn)
  select net.http_post(
    url := 'https://sbiyedqpqtiqvlgentci.supabase.co/functions/v1/sync-cohort',
    headers := jsonb_build_object('Content-Type','application/json',
               'x-write-key', (select value from app_config where key='write_key')),
    body := '{}'::jsonb, timeout_milliseconds := 150000), 'sync-cohort';
$cmd$);

select cron.schedule('sync-capacity-daily', '0 13 * * *', $cmd$
  insert into public.cron_calls(req_id, fn)
  select net.http_post(
    url := 'https://sbiyedqpqtiqvlgentci.supabase.co/functions/v1/sync-capacity',
    headers := jsonb_build_object('Content-Type','application/json',
               'x-write-key', (select value from app_config where key='write_key')),
    body := '{}'::jsonb, timeout_milliseconds := 120000), 'sync-capacity';
$cmd$);

select cron.schedule('build-history-hourly', '10,40 * * * *', $cmd$
  insert into public.cron_calls(req_id, fn)
  select net.http_post(
    url := 'https://sbiyedqpqtiqvlgentci.supabase.co/functions/v1/build-history',
    headers := jsonb_build_object('Content-Type','application/json',
               'x-write-key', (select value from app_config where key='write_key')),
    body := '{}'::jsonb, timeout_milliseconds := 120000), 'build-history';
$cmd$);

select cron.schedule('monitor-salud-30m', '15,45 * * * *', $cmd$
  delete from public.cron_calls where at < now() - interval '7 days';
  insert into public.cron_calls(req_id, fn)
  select net.http_post(
    url := 'https://sbiyedqpqtiqvlgentci.supabase.co/functions/v1/monitor-salud',
    headers := jsonb_build_object('Content-Type','application/json',
               'x-write-key', (select value from app_config where key='write_key')),
    body := '{}'::jsonb, timeout_milliseconds := 60000), 'monitor-salud';
$cmd$);

-- Crons de SQL puro:
--   cohort-history-append  '30 12 * * *'   -> inserta en cohort_history (sin cambios; lo mantiene el proyecto original)
--   events-history-append: pasa al histórico permanente los eventos de la copia más reciente de Refresh.
--     18-dic-2026: cada 10 minutos (minutos 4, 14, …, 54; antes :05 y :35), cuatro minutos después de cada traída,
--     y dos antes del cálculo del Resumen (var-resumen-10m, minutos 6, 16, …). Además lee la copia una sola vez:
--     antes la descomprimía de nuevo por cada evento (~9 s por corrida, 12.400 s acumulados); ahora tarda milisegundos.
--     Comprobado el 18-dic: las dos consultas devuelven exactamente las mismas 4.046 filas.
select cron.schedule('events-history-append', '4-54/10 * * * *', $cmd$
with s as materialized (
  select z.data->'agents' ag, z.data->'stores' st, z.data->'countries' co, z.data->'dates' dt, z.data->'reasons' re, z.data->'events' ev
  from (select data from public.snapshot order by created_at desc limit 1) z)
insert into public.events_history(order_id, type, agent, store, country, ev_date, halfhour, reason)
select (e->>7)::bigint,(e->>5)::smallint,
 (s.ag->>((e->>0)::int)),(s.st->>((e->>1)::int)),(s.co->>((e->>2)::int)),
 ((s.dt->>((e->>3)::int)))::date,(e->>4)::smallint,
 case when (e->>6)::int>=0 then (s.re->>((e->>6)::int)) else null end
from s, jsonb_array_elements(s.ev) e
where (e->>7) is not null
on conflict (order_id,type,ev_date,halfhour) do nothing;
$cmd$);

-- Muestreo de presencia de agentes cada 5 min (gate horario 6:00-22:00 dentro de la funcion)
select cron.schedule('sync-presence-5m', '*/5 * * * *', $cmd$
  insert into public.cron_calls(req_id, fn)
  select net.http_post(
    url := 'https://sbiyedqpqtiqvlgentci.supabase.co/functions/v1/sync-presence',
    headers := jsonb_build_object('Content-Type','application/json',
               'x-write-key', (select value from app_config where key='write_key')),
    body := '{}'::jsonb, timeout_milliseconds := 90000), 'sync-presence';
$cmd$);
