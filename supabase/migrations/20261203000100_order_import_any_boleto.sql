-- Vínculo de boleto ao importar pedido: também aceita boletos já pagos, liquidados, cancelados ou baixados
-- (para registro no pedido). Boleto em aberto continua exigindo pedido + taxa.
-- Taxa do boleto: o valor cobrado no boleto = valor do pedido + taxa configurável (ex.: 300,00 + 2,99 = 302,99).
insert into public.settings (key, value, description) values
  ('boletos.fee_amount', '0', 'Taxa cobrada por boleto (R$), somada ao valor do pedido no boleto')
on conflict (key) do nothing;

create or replace function public.import_order_pdf(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  o orders; it jsonb; v_total numeric; v_items int := 0; v_boleto boletos; v_rec receivables; v_customer customers;
  v_ref text := nullif(trim(p->>'external_ref'), ''); v_fee numeric; v_expected numeric;
begin
  if not has_perm('pedidos', 'create') then raise exception 'Permissão negada: importar pedido' using errcode = '42501'; end if;
  if v_ref is null then raise exception 'Número do pedido do PDF não identificado' using errcode = '22023'; end if;
  if exists (select 1 from orders where external_ref = v_ref) then
    raise exception 'Este pedido (%) já foi importado', v_ref using errcode = 'P0001';
  end if;

  select * into v_customer from customers where id = nullif(p->>'customer_id', '')::uuid;
  if not found then raise exception 'Selecione ou cadastre o cliente antes de importar' using errcode = '22023'; end if;
  if v_customer.status <> 'ativo' then raise exception 'Cliente inativo' using errcode = 'P0001'; end if;
  if jsonb_typeof(p->'items') <> 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'O pedido precisa de pelo menos um produto' using errcode = '22023';
  end if;

  insert into orders (kind, customer_id, status, order_date, delivery_date, delivery_time, delivery_address,
                      payment_method, installments, notes, external_ref)
  values ('avulso', v_customer.id, 'orcamento', coalesce(nullif(p->>'order_date', '')::date, public.today_sp()),
          nullif(p->>'delivery_date', '')::date, nullif(p->>'delivery_time', '')::time, nullif(trim(p->>'delivery_address'), ''),
          nullif(p->>'payment_method', ''), 1, nullif(trim(p->>'notes'), ''), v_ref)
  returning * into o;

  for it in select value from jsonb_array_elements(p->'items') value loop
    insert into order_items (order_id, product_id, keg_size_id, quantity, liters_per_unit, unit_price, price_source, unit_cost)
    values (o.id, (it->>'product_id')::uuid, nullif(it->>'keg_size_id', '')::uuid, (it->>'quantity')::numeric,
            coalesce(nullif(it->>'liters_per_unit', '')::numeric, 1), (it->>'unit_price')::numeric,
            'importado do PDF do pedido', 0);
    v_items := v_items + 1;
  end loop;

  select total into v_total from orders where id = o.id;

  -- Boleto já gerado: vira o título do pedido (sem duplicar). Valor do boleto = pedido + taxa do boleto.
  if nullif(p->>'boleto_id', '') is not null then
    if not (has_perm('cobranca', 'view') or has_perm('financeiro', 'view')) then
      raise exception 'Permissão negada: vincular boleto' using errcode = '42501';
    end if;
    select * into v_boleto from boletos where id = (p->>'boleto_id')::uuid;
    if not found then raise exception 'Boleto não encontrado' using errcode = 'P0002'; end if;
    select * into v_rec from receivables where id = v_boleto.receivable_id for update;
    if v_rec.customer_id is distinct from v_customer.id then
      raise exception 'O boleto escolhido pertence a outro cliente' using errcode = 'P0001';
    end if;
    if v_rec.order_id is not null then raise exception 'O boleto escolhido já está ligado a outro pedido' using errcode = 'P0001'; end if;
    if v_boleto.status = 'registrado' then
      -- Boleto em aberto: precisa estar em aberto e valer pedido + taxa.
      if v_rec.status not in ('em_aberto','parcialmente_pago') or v_rec.paid_amount > 0 then
        raise exception 'O título do boleto não está em aberto para receber este pedido' using errcode = 'P0001';
      end if;
      v_fee := coalesce((select (value #>> '{}')::numeric from settings where key = 'boletos.fee_amount'), 0);
      v_expected := v_total + v_fee;
      if abs(v_rec.amount - v_expected) > 0.01 then
        raise exception 'O valor do boleto (R$ %) não confere com o pedido (R$ %) mais a taxa de boleto (R$ %): esperado R$ %',
          v_rec.amount, v_total, v_fee, v_expected using errcode = 'P0001';
      end if;
    elsif v_boleto.status not in ('liquidado','cancelado','baixado') then
      raise exception 'Situação do boleto não permite vínculo (%)', v_boleto.status using errcode = 'P0001';
    end if;
    -- Pago, cancelado ou baixado: vínculo como registro (histórico), sem conferir valor.
    update receivables set order_id = o.id, installment_no = 1, installment_count = 1,
           description = format('Pedido nº %s (%s)', o.number, v_ref)
     where id = v_rec.id;
  end if;

  return jsonb_build_object('order_id', o.id, 'number', o.number, 'total', v_total, 'items', v_items,
                            'boleto_linked', nullif(p->>'boleto_id', '') is not null, 'status', o.status);
end $$;
