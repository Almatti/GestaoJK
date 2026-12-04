-- Pedido é apenas vínculo: cancelar o pedido NÃO altera títulos nem boletos.
-- A cobrança sempre lê o boleto/recebível; o pedido só informa a qual pedido o boleto pertence.
-- Cancelar boleto/título continua sendo feito no financeiro, com auditoria.
create or replace function public.cancel_order(p_order uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare o orders;
begin
  perform require_perm('pedidos', 'cancel');
  select * into o from orders where id = p_order for update;
  if o.status in ('finalizado','cancelado') then raise exception 'Pedido já encerrado' using errcode = 'P0001'; end if;
  if o.status in ('entregue','aguardando_recolhimento') then raise exception 'Pedido entregue não pode ser cancelado; registre devolução' using errcode = 'P0001'; end if;
  if exists (select 1 from receivables where order_id = o.id and paid_amount > 0 and status <> 'cancelado') then
    raise exception 'Há pagamentos registrados; estorne-os antes de cancelar' using errcode = 'P0001';
  end if;
  perform set_config('app.audit_reason', p_reason, true);
  update stock_reservations set status = 'liberada', released_at = now() where order_id = o.id and status = 'ativa';
  update equipment set status = 'disponivel' where id in (select equipment_id from equipment_reservations where order_id = o.id and status = 'ativa') and status = 'reservado';
  update equipment_reservations set status = 'cancelada' where order_id = o.id and status = 'ativa';
  update deliveries set status = 'cancelada' where order_id = o.id and status = 'programada';
  update calendar_events set status = 'cancelado' where ref_type = 'order_delivery' and ref_id = o.id;
  update message_queue set status = 'cancelada', cancel_reason = 'Pedido cancelado' where ref_type = 'order' and ref_id = o.id and status in ('gerada','aberta');
  update orders set status = 'cancelado', cancelled_at = now(), cancel_reason = p_reason where id = o.id;
  insert into order_status_history (order_id, from_status, to_status, notes) values (o.id, o.status, 'cancelado', p_reason);
end $$;
