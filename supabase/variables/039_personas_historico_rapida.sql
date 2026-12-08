-- ============================================================================
-- Módulo de Variables · 039 · Lista de personas del histórico de Refresh en milisegundos (7-dic-2026)
--  var_personas_historico (la lista de nombres del histórico que usa "Personas del equipo" en Asignación) tardaba ~10,7 s y
--  por la API (tope de 8 s) respondía error. Causa: la versión que quedó en producción con la 030 no tenía el "materialized"
--  que sí está en el archivo del repo, así que el planificador aplicaba var_norm / var_es_excluido a las 182.000 gestiones.
--  Ahora los nombres distintos se sacan saltando por el índice de events_history(agent) (un CTE recursivo: 31 saltos en vez
--  de recorrer toda la tabla). No depende de cómo decida el planificador ni del tamaño de la tabla.
--  Se verifica sola: si la lista nueva no es idéntica a la anterior, se deshace.
-- ============================================================================
do $do$
declare antes jsonb; despues jsonb; t0 timestamptz; ms numeric;
begin
  antes := public.var_personas_historico();

  create or replace function public.var_personas_historico() returns jsonb language sql stable set search_path = public, pg_temp as $fn$
    with recursive ag(nombre) as (   -- nombres distintos de agente, saltando por el índice events_history_agent_idx
      (select e.agent from events_history e where e.agent is not null order by e.agent limit 1)
      union all
      select (select e.agent from events_history e where e.agent > ag.nombre order by e.agent limit 1) from ag where ag.nombre is not null
    ),
    n as (
      select m.name as nombre, m.id as agent_id, 1 as pri from agent_map m where m.name is not null and not var_es_excluido(m.name)
      union all
      select ag.nombre, null, 2 from ag where ag.nombre is not null and not var_es_excluido(ag.nombre)
    ), d as (select distinct on (var_norm(nombre)) var_norm(nombre) norm, nombre, agent_id from n order by var_norm(nombre), pri, nombre)
    select coalesce(jsonb_agg(jsonb_build_object('nombre', d.nombre, 'agent_id', d.agent_id) order by d.nombre), '[]'::jsonb)
    from d where length(d.norm) >= 3 and not exists (select 1 from var_agente_alias al where al.nombre_norm = d.norm);
  $fn$;
  revoke all on function public.var_personas_historico() from public, anon, authenticated;

  t0 := clock_timestamp();
  despues := public.var_personas_historico();
  ms := round(extract(epoch from clock_timestamp() - t0)::numeric * 1000, 1);
  if despues is distinct from antes then raise exception 'La lista de personas del histórico cambió con la migración (% antes, % después): se deshace', jsonb_array_length(antes), jsonb_array_length(despues); end if;
  if ms > 2000 then raise exception 'La función nueva sigue lenta (% ms): se deshace', ms; end if;
  raise notice 'Lista idéntica (% nombres) en % ms', jsonb_array_length(despues), ms;
end $do$;
