-- EN04 · Avances de Packing: vista de solo lectura con cada auditoría final por su fecha real (Tendencia del dashboard).
-- 02/12/2026, con el «procede» de Christian. No modifica ni borra nada. Marcha atrás: drop view public.publico_encajado_auditorias;
-- Una fila por auditoría (una de Sistemas con varios PO o colores es UNA fila; po y color van como texto separado por ", ").
create view public.publico_encajado_auditorias as
select a.fila_hoja as id, a.fecha, to_char(a.fecha,'IYYY-IW') as semana_iso,
       upper(btrim(coalesce(a.grupo,''))) as grupo, btrim(coalesce(a.estilo,'')) as estilo,
       btrim(coalesce(a.po,'')) as po, btrim(coalesce(a.color,'')) as color,
       case when upper(btrim(coalesce(a.int_ext,''))) = 'INTERNO' then 'INTERNO'
            when upper(btrim(coalesce(a.int_ext,''))) = 'EXTERNO' or a.tipo_proceso ilike '%taller%' then 'TALLER'
            when a.tipo_proceso ilike '%intern%' then 'INTERNO' else '' end as ambito,
       upper(btrim(a.resultado)) as resultado
from auditorias a
where a.origen = 'VIVO' and btrim(coalesce(a.estado,'')) = 'VIGENTE'
  and position('FINAL' in upper(btrim(coalesce(a.tipo_auditoria,'')))) > 0
  and upper(btrim(coalesce(a.resultado,''))) in ('APROBADO','RECHAZADO')
union all
select 1000000 + s.id_sistemas::integer, s.fecha, to_char(s.fecha,'IYYY-IW'),
       upper(btrim(coalesce(s.grupo,''))), btrim(coalesce(s.estilo,'')), btrim(coalesce(s.po,'')), btrim(coalesce(s.color,'')),
       case when s.proceso ilike '%intern%' then 'INTERNO' when s.proceso ilike '%taller%' then 'TALLER' else '' end,
       upper(btrim(s.estado))
from encajado_aud_sistemas s
where coalesce(s.proceso,'') not ilike 'artes%' and upper(btrim(coalesce(s.estado,''))) in ('APROBADO','RECHAZADO');
revoke all on public.publico_encajado_auditorias from anon, authenticated;
grant select on public.publico_encajado_auditorias to anon, authenticated;
