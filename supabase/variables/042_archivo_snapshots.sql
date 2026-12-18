-- ============================================================================
-- 042 · Archivo de las copias viejas de Refresh (tabla `snapshot`)
-- Pedido de Daniel (input 41, 18-dic-2026): «Armemos un cron que guarde la
-- información de más de tres meses atrás. Es decir, en diciembre, se guardaría
-- todo lo de septiembre hacia atrás.»
--
-- · Bucket privado `snapshot-archivo` (almacenamiento de archivos, aparte de la base).
-- · Cron `archivar-snapshots-noche`: cada 10 minutos de 01:00 a 04:50 Col (06–09 UTC)
--   llama a la Edge `archivar-snapshots`, que archiva hasta 3 días por corrida
--   (un archivo .ndjson.gz por día, verificado tras subirlo).
-- · La Edge NO borra nada de la base mientras no exista en app_config la clave
--   `snapshot_archivo_borrar` = 'si'. Ese paso se enciende aparte, con el visto bueno
--   de Karen (la tabla es del tablero principal).
-- Todo el sistema lee solo la copia más reciente de `snapshot`; las viejas son archivo.
-- ============================================================================
insert into storage.buckets (id, name, public, file_size_limit)
  values ('snapshot-archivo', 'snapshot-archivo', false, 52428800)
  on conflict (id) do nothing;

select cron.unschedule(jobid) from cron.job where jobname = 'archivar-snapshots-noche';
select cron.schedule('archivar-snapshots-noche', '*/10 6-9 * * *', $cmd$
  insert into public.cron_calls(req_id, fn)
  select net.http_post(
    url := 'https://sbiyedqpqtiqvlgentci.supabase.co/functions/v1/archivar-snapshots',
    headers := jsonb_build_object('Content-Type','application/json',
               'x-write-key', (select value from app_config where key='write_key')),
    body := '{}'::jsonb, timeout_milliseconds := 60000), 'archivar-snapshots';
$cmd$);
