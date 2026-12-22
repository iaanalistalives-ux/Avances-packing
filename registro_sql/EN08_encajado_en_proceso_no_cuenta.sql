-- EN08_encajado_en_proceso_no_cuenta  (22/12/2026)  ·  SOLO REGISTRO: ya fue ejecutado por Claude. Guardar sin Run.
-- Decisión de Christian: las auditorías «En proceso» del aplicativo de Sistemas no van en Avances de Packing
-- (ni estatus, ni % auditado, ni tendencia, ni visor, ni Estatus del Cliente), igual que «Artes».
-- No se borra nada: siguen en encajado_aud_sistemas y cuentan en Uso de aplicativos · Auditoras.
-- El cambio agrega un filtro en encajado_aud_vivo, publico_encajado_auditorias y encajado_auditorias_visor.
-- Si las que salen no son exactamente las «En proceso», se cancela solo.
do $mig$
declare v text; a int; b int; esperado int; antes_vivo int; antes_aud int;
begin
  select count(*) into esperado from encajado_aud_sistemas where proceso ilike 'en proceso%' and upper(btrim(coalesce(estado,''))) in ('APROBADO','RECHAZADO');
  select count(distinct fila_hoja) into antes_vivo from encajado_aud_vivo;
  select count(*) into antes_aud from publico_encajado_auditorias;

  v := pg_get_viewdef('public.encajado_aud_vivo'::regclass);
  v := replace(v, '(COALESCE(s.proceso, ''''::text) !~~* ''artes%''::text)', '(COALESCE(s.proceso, ''''::text) !~~* ''artes%''::text) AND (COALESCE(s.proceso, ''''::text) !~~* ''en proceso%''::text)');
  execute 'create or replace view public.encajado_aud_vivo as ' || v;

  v := pg_get_viewdef('public.publico_encajado_auditorias'::regclass);
  v := replace(v, '(COALESCE(s.proceso, ''''::text) !~~* ''artes%''::text)', '(COALESCE(s.proceso, ''''::text) !~~* ''artes%''::text) AND (COALESCE(s.proceso, ''''::text) !~~* ''en proceso%''::text)');
  execute 'create or replace view public.publico_encajado_auditorias as ' || v;

  select pg_get_functiondef(oid) into v from pg_proc where proname = 'encajado_auditorias_visor' and pronamespace = 'public'::regnamespace;
  if position('not ilike ''artes%''' in v) = 0 then raise exception 'No se encontró el filtro en el visor'; end if;
  v := replace(v, 'not ilike ''artes%''', 'not ilike ''artes%'' and coalesce(s.proceso,'''') not ilike ''en proceso%''');
  execute v;

  select count(distinct fila_hoja) into a from encajado_aud_vivo;
  select count(*) into b from publico_encajado_auditorias;
  if antes_vivo - a <> esperado or antes_aud - b <> esperado then
    raise exception 'No cuadra: esperado %, vivo % -> %, tendencia % -> %', esperado, antes_vivo, a, antes_aud, b;
  end if;
end $mig$;
-- Marcha atrás: quitar la condición «en proceso%» de las tres piezas (quedan como en EN03 y EN04).
