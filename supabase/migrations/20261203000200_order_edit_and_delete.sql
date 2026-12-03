-- Edição e exclusão de pedidos.
-- 1) Itens de pedido confirmado só mudam pela função save_confirmed_order (com justificativa auditada).
-- 2) Pedido confirmado: campos de entrega/observações e itens/preços podem ser editados (auditado).
--    Forma de pagamento, parcelas, vencimento, desconto e frete continuam fixos: já geram títulos.
-- 3) Exclusão: pedido confirmado precisa ser cancelado antes (libera estoque). Excluir só é possível
--    quando não houver títulos, entregas, movimentos de equipamento ou lançamentos de parceiro.
--    Pedido com histórico financeiro é preservado (regra do sistema: sem exclusão de histórico).

create or replace function public.order_items_changed() returns trigger language plpgsql security definer set search_path = public as $$
declare v_status text;
begin
  select status into v_status from orders where id = coalesce(new.order_id, old.order_id);
  if v_status not in ('orcamento','aguardando_confirmacao')
     and coalesce(current_setting('app.order_unlock', true), '') <> 'on' then
    raise exception 'Itens só podem ser alterados antes da confirmação do pedido (use Editar pedido confirmado, com justificativa)' using errcode = 'P0001';
  end if;
  perform recalc_order_totals(coalesce(new.order_id, old.order_id));
  return coalesce(new, old);
end $$;

create or replace function public.save_confirmed_order(p_order uuid, p_header jsonb, p_items jsonb, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare o orders; it jsonb; v_keep uuid[]; v_count int := 0; v_has_rec boolean;
begin
  if not has_perm('pedidos', 'edit') then raise exception 'Permissão negada: editar pedido' using errcode = '42501'; end if;
  if length(trim(coalesce(p_reason, ''))) < 10 then
    raise exception 'Informe a justificativa da alteração (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Pedido não encontrado' using errcode = 'P0002'; end if;
  if o.status = 'cancelado' then raise exception 'Pedido cancelado não pode ser alterado' using errcode = 'P0001'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'O pedido precisa de pelo menos um produto' using errcode = '22023';
  end if;

  perform set_config('app.audit_reason', 'Edição de pedido: ' || trim(p_reason), true);

  update orders set
    delivery_date = nullif(p_header->>'delivery_date', '')::date,
    delivery_time = nullif(p_header->>'delivery_time', '')::time,
    pickup_date = nullif(p_header->>'pickup_date', '')::date,
    delivery_address = nullif(trim(p_header->>'delivery_address'), ''),
    notes = nullif(trim(p_header->>'notes'), '')
  where id = p_order;

  perform set_config('app.order_unlock', 'on', true);
  v_keep := array(select (value->>'id')::uuid from jsonb_array_elements(p_items) value where nullif(value->>'id', '') is not null);
  delete from order_items where order_id = p_order and id <> all(v_keep);
  for it in select value from jsonb_array_elements(p_items) value loop
    if nullif(it->>'id', '') is not null then
      update order_items set
        product_id = (it->>'product_id')::uuid,
        keg_size_id = nullif(it->>'keg_size_id', '')::uuid,
        quantity = (it->>'quantity')::numeric,
        liters_per_unit = coalesce(nullif(it->>'liters_per_unit', '')::numeric, 1),
        unit_price = (it->>'unit_price')::numeric,
        price_per_liter = nullif(it->>'price_per_liter', '')::numeric,
        price_source = coalesce(nullif(it->>'price_source', ''), 'manual'),
        unit_cost = coalesce(nullif(it->>'unit_cost', '')::numeric, 0),
        discount = coalesce(nullif(it->>'discount', '')::numeric, 0)
      where id = (it->>'id')::uuid and order_id = p_order;
    else
      insert into order_items (order_id, product_id, keg_size_id, quantity, liters_per_unit, unit_price, price_per_liter, price_source, unit_cost, discount)
      values (p_order, (it->>'product_id')::uuid, nullif(it->>'keg_size_id', '')::uuid, (it->>'quantity')::numeric,
              coalesce(nullif(it->>'liters_per_unit', '')::numeric, 1), (it->>'unit_price')::numeric,
              nullif(it->>'price_per_liter', '')::numeric, coalesce(nullif(it->>'price_source', ''), 'manual'),
              coalesce(nullif(it->>'unit_cost', '')::numeric, 0), coalesce(nullif(it->>'discount', '')::numeric, 0));
    end if;
    v_count := v_count + 1;
  end loop;
  perform set_config('app.order_unlock', 'off', true);
  perform recalc_order_totals(p_order);

  -- Títulos já emitidos não são recalculados automaticamente: a tela avisa quando isso ocorre.
  select exists (select 1 from receivables where order_id = p_order and status <> 'cancelado') into v_has_rec;
  return jsonb_build_object('items', v_count, 'has_receivable', v_has_rec);
end $$;
revoke execute on function public.save_confirmed_order(uuid, jsonb, jsonb, text) from anon, public;
grant execute on function public.save_confirmed_order(uuid, jsonb, jsonb, text) to authenticated;

create or replace function public.delete_cancelled_order(p_order uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare o orders;
begin
  if not has_perm('pedidos', 'cancel') then raise exception 'Permissão negada: excluir pedido' using errcode = '42501'; end if;
  if length(trim(coalesce(p_reason, ''))) < 10 then
    raise exception 'Informe o motivo da exclusão (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Pedido não encontrado' using errcode = 'P0002'; end if;
  if o.status <> 'cancelado' then
    raise exception 'Cancele o pedido antes de excluir (o cancelamento libera estoque e equipamentos)' using errcode = 'P0001';
  end if;
  if exists (select 1 from receivables where order_id = o.id)
     or exists (select 1 from deliveries where order_id = o.id)
     or exists (select 1 from equipment_movements where order_id = o.id)
     or exists (select 1 from partner_ledger where order_id = o.id)
     or exists (select 1 from orders where source_order_id = o.id) then
    raise exception 'Pedido com títulos, entregas ou lançamentos financeiros é preservado para auditoria e não pode ser excluído' using errcode = 'P0001';
  end if;
  perform set_config('app.audit_reason', 'Exclusão de pedido cancelado: ' || trim(p_reason), true);
  delete from stock_reservations where order_id = o.id;
  delete from equipment_reservations where order_id = o.id;
  perform set_config('app.order_unlock', 'on', true);
  delete from order_items where order_id = o.id;
  perform set_config('app.order_unlock', 'off', true);
  delete from order_status_history where order_id = o.id;
  delete from orders where id = o.id;
end $$;
revoke execute on function public.delete_cancelled_order(uuid, text) from anon, public;
grant execute on function public.delete_cancelled_order(uuid, text) to authenticated;
