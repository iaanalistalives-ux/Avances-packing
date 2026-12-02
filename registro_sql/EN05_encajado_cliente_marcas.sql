-- EN05 · Avances de Packing: vista de solo lectura con cada marca del cliente (Estatus del Cliente), no solo la última.
-- 02/12/2026, con el «procede» de Christian. No modifica ni borra nada. Marcha atrás: drop view public.publico_encajado_cliente_marcas;
-- Reglas: dos marcas iguales seguidas cuentan una; «Estatus quitado» anula la marca anterior; lo anterior al historial (25/09/2026) entra con su
-- estatus actual; las marcas de líneas que ya no están en encajado_avances no cuentan.
create view public.publico_encajado_cliente_marcas as
with h as (
  select id, fecha, enc_clave(grupo,estilo,po,color) as k,
         case when detalle like 'APROBADO_CLIENTE%' then 'APROBADO_CLIENTE'
              when detalle like 'RECHAZADO_CLIENTE%' then 'RECHAZADO_CLIENTE' else 'QUITADO' end as e
  from encajado_historial where accion = 'ESTATUS_CLIENTE'),
d as (select * from (select h.*, lag(e) over (partition by k order by id) as ant from h) x where ant is distinct from e),
n as (select * from (select d.*, lead(e) over (partition by k order by id) as sig from d) x where e <> 'QUITADO' and sig is distinct from 'QUITADO'),
av as (select distinct on (enc_clave(grupo,estilo,po,color)) id, enc_clave(grupo,estilo,po,color) as k
       from encajado_avances order by 2, (coalesce(estatus_cliente,'') <> '') desc, id)
select n.id::bigint as id, av.id as avance_id, n.e as estatus,
       (n.fecha at time zone 'America/Lima')::date as fecha, to_char(n.fecha at time zone 'America/Lima','IYYY-IW') as semana_iso
from n join av using (k)
union all
select 1000000000::bigint + a.id, a.id, a.estatus_cliente,
       (a.fecha_cliente_ts at time zone 'America/Lima')::date, to_char(a.fecha_cliente_ts at time zone 'America/Lima','IYYY-IW')
from encajado_avances a
where a.estatus_cliente in ('APROBADO_CLIENTE','RECHAZADO_CLIENTE')
  and (a.fecha_cliente_ts is null or a.fecha_cliente_ts < (select min(fecha) from h)
       or not exists (select 1 from h where h.k = enc_clave(a.grupo,a.estilo,a.po,a.color)));
revoke all on public.publico_encajado_cliente_marcas from anon, authenticated;
grant select on public.publico_encajado_cliente_marcas to anon, authenticated;
