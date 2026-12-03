-- Correção: arredondamento de centavos no registro de recebimento.
-- Sintoma: pagamento do saldo exato (ex.: 302,99) com diferença de 0,000001 deixava o título
-- com o valor todo recebido (saldo zero) mas status 'parcialmente pago' e o boleto 'registrado'.
-- Agora os valores são arredondados a centavos antes da comparação com o saldo.
create or replace function public.register_receipt(
  p_receivable uuid, p_amount numeric, p_method text, p_paid_at date default public.today_sp(),
  p_account uuid default null, p_external_ref text default null, p_verified boolean default false,
  p_notes text default null, p_idempotency_key text default null, p_interest numeric default 0, p_fine numeric default 0)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r receivables; pay_id uuid; principal numeric; new_paid numeric; new_status text; acc uuid; existing uuid;
begin
  if not (has_perm('financeiro','create') or has_perm('cobranca','edit')) then
    raise exception 'Permissão negada: registrar recebimento' using errcode = '42501';
  end if;
  -- Valores em centavos exatos (evita que 0,01 de diferença de arredondamento deixe o título 'parcialmente pago').
  p_amount := round(p_amount, 2);
  p_interest := round(coalesce(p_interest, 0), 2);
  p_fine := round(coalesce(p_fine, 0), 2);
  if p_amount <= 0 then raise exception 'Valor deve ser positivo' using errcode = '22023'; end if;
  if p_idempotency_key is not null then
    select id into existing from payments where idempotency_key = p_idempotency_key;
    if existing is not null then return jsonb_build_object('payment_id', existing, 'duplicate', true); end if;
  end if;
  select * into r from receivables where id = p_receivable for update;
  if not found then raise exception 'Título não encontrado'; end if;
  if r.festa_event_id is not null and coalesce(p_idempotency_key, '') not like 'festa-pay:%' then
    raise exception 'Recebimento de festa deve ser registrado na tela Festas' using errcode = 'P0001';
  end if;
  if r.status in ('cancelado','renegociado','pago') then raise exception 'Título % não aceita pagamento', r.status using errcode = 'P0001'; end if;
  principal := round(least(p_amount - p_interest - p_fine, r.amount - r.paid_amount), 2);
  if principal <= 0 then raise exception 'Valor insuficiente para amortizar o principal' using errcode = 'P0001'; end if;
  acc := coalesce(p_account, (select id from financial_accounts where active order by kind = 'banco' desc, name limit 1));

  insert into payments (direction, method, amount, paid_at, account_id, customer_id, external_ref, verified, verified_by, notes, idempotency_key)
  values ('entrada', p_method, p_amount, p_paid_at, acc, r.customer_id, p_external_ref, p_verified, case when p_verified then auth.uid() end, p_notes, p_idempotency_key)
  returning id into pay_id;
  insert into payment_allocations (payment_id, receivable_id, amount, principal, interest, fine)
  values (pay_id, r.id, p_amount, principal, coalesce(p_interest,0), coalesce(p_fine,0));

  new_paid := round(r.paid_amount + principal, 2);
  new_status := case when new_paid >= r.amount then 'pago' else 'parcialmente_pago' end;
  update receivables set paid_amount = new_paid, status = new_status,
         interest_amount = interest_amount + coalesce(p_interest,0), fine_amount = fine_amount + coalesce(p_fine,0),
         paid_at = case when new_status = 'pago' then p_paid_at end,
         payment_method = case when new_status = 'pago' then p_method else payment_method end
   where id = r.id;

  if acc is not null then
    insert into financial_transactions (account_id, kind, amount, occurred_on, description, category_id, payment_id)
    values (acc, 'recebimento', p_amount, p_paid_at, r.description, r.category_id, pay_id);
  end if;

  update pix_charges set status = 'confirmado', payment_id = pay_id where receivable_id = r.id and status in ('gerado','comprovante_recebido') and new_status = 'pago';
  update boletos set status = 'liquidado' where receivable_id = r.id and status = 'registrado' and new_status = 'pago';

  if new_status = 'pago' then
    update message_queue set status = 'cancelada', cancel_reason = 'Título quitado'
     where ref_type = 'receivable' and ref_id = r.id and status in ('gerada','aberta')
       and template_key in ('lembrete_vencimento','boleto_hoje','boleto_vencido','pix_pendente','pagamento_atraso','aviso_protesto');
    if exists (select 1 from protest_records pr where pr.receivable_id = r.id
               and pr.status in ('encaminhado','em_cartorio','protestado','aguardando_anuencia','aguardando_cancelamento','cancelamento_solicitado')) then
      insert into notifications (category, priority, title, body, link, ref_type, ref_id, target_resource, dedup_key)
      values ('financeiro', 'alta', 'Título pago com pendência cartorária',
              format('%s foi quitado (%s), mas segue com pendência em cartório. Providenciar anuência/cancelamento.', r.description, p_method),
              '/financeiro/protestos', 'receivable', r.id, 'cobranca', 'paid_protest:' || r.id)
      on conflict (dedup_key) do nothing;
    end if;
    update protest_records set status = 'nao_encaminhado', notes = 'Pagamento recebido antes do encaminhamento'
     where receivable_id = r.id and status = 'programado';
  end if;
  if r.customer_id is not null then
    insert into customer_interactions (customer_id, kind, summary)
    values (r.customer_id, 'sistema', format('Pagamento de R$ %s via %s registrado (%s).', p_amount, p_method, r.description));
  end if;
  return jsonb_build_object('payment_id', pay_id, 'status', new_status, 'outstanding', r.amount - new_paid);
end $$;
