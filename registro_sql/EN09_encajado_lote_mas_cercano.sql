-- EN09_encajado_lote_mas_cercano  (22/12/2026)  ·  SOLO REGISTRO: ya fue ejecutado por Claude. Guardar sin Run.
-- Decisión de Christian: en Packing los lotes de las auditorías NO se suman. Cuenta un solo lote por PO y color:
-- el más cercano al pedido (el lote suele ser el pedido más o menos 10 %).
--   · Empate: el más reciente.  · Sin pedido: el más cercano a la cantidad lista.  · Sin ninguno: el más reciente.
-- Cambia solo el «% Auditado» (publico_encajado_dashboard y encajado_auditorias_de). El historial no cambia.
-- La clave «sumaLotes» conserva su nombre para no tocar las pantallas; ahora trae ese único lote.
-- Si cambia cualquier otro dato, se cancela solo.
do $mig$
declare v text; w text; n int;
begin
  create temp table en09_antes on commit drop as select * from publico_encajado_dashboard;

  insert into portal_respaldo_funciones(proname, def, motivo)
  select 'publico_encajado_dashboard',
         'create or replace view public.publico_encajado_dashboard as ' || pg_get_viewdef('public.publico_encajado_dashboard'::regclass),
         'EN09 antes: el % auditado sumaba los lotes';
  insert into portal_respaldo_funciones(proname, def, motivo)
  select proname, pg_get_functiondef(oid),
         'EN09 antes: sumaLotes sumaba los lotes'
    from pg_proc where proname = 'encajado_auditorias_de' and pronamespace = 'public'::regnamespace;

  create view public.encajado_lote_cercano as
  with p as (
    select enc_clave(grupo, estilo, po, color) as clave,
           coalesce(nullif(greatest(sum(cantidad_pedido), 0), 0), nullif(greatest(sum(cantidad_lista), 0), 0)) as meta
      from encajado_avances group by 1
  )
  select distinct on (a.clave) a.clave, a.lote
    from encajado_aud_vivo a left join p on p.clave = a.clave
   where a.es_final and a.lote > 0
   order by a.clave, abs(a.lote - p.meta), a.fecha desc nulls last, a.fila_hoja desc;
  revoke all on public.encajado_lote_cercano from anon, authenticated;

  v := rtrim(btrim(pg_get_viewdef('public.publico_encajado_dashboard'::regclass)), ';');
  w := replace(v, 'COALESCE(g.suma_lotes, (0)::numeric)', 'COALESCE(lc.lote, (0)::numeric)');
  if w = v then raise exception 'No se encontró el %% auditado en la vista'; end if;
  v := w;
  w := replace(v, 'LEFT JOIN agg g ON ((g.clave = enc_clave(v.grupo, v.estilo, v.po, v.color)))',
                  'LEFT JOIN agg g ON ((g.clave = enc_clave(v.grupo, v.estilo, v.po, v.color))) LEFT JOIN public.encajado_lote_cercano lc ON ((lc.clave = enc_clave(v.grupo, v.estilo, v.po, v.color)))');
  if w = v then raise exception 'No se encontró la unión en la vista'; end if;
  execute 'create or replace view public.publico_encajado_dashboard as ' || w;

  select pg_get_functiondef(oid) into v from pg_proc where proname = 'encajado_auditorias_de' and pronamespace = 'public'::regnamespace;
  w := replace(v, '(select sum(lote) from j where es_final)',
                  '(select lc.lote from encajado_lote_cercano lc where lc.clave = enc_clave(p_grupo, p_estilo, p_po, p_color))');
  if w = v then raise exception 'No se encontró sumaLotes en la función'; end if;
  execute w;

  select count(*) into n from (
    (select to_jsonb(a) - 'pct_auditado' from en09_antes a except all select to_jsonb(d) - 'pct_auditado' from publico_encajado_dashboard d)
    union all
    (select to_jsonb(d) - 'pct_auditado' from publico_encajado_dashboard d except all select to_jsonb(a) - 'pct_auditado' from en09_antes a)) x;
  if n <> 0 then raise exception 'Cambió algo más que el %% auditado: % filas', n; end if;
end $mig$;
-- Marcha atrás: ejecutar las dos definiciones «EN09 antes» de portal_respaldo_funciones y luego
-- drop view public.encajado_lote_cercano;
