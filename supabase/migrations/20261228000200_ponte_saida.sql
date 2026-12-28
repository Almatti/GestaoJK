-- Ponte financeira: geração de eventos de saída (outbox) a partir das mudanças financeiras.
-- Regras: título é do dono (este sistema para títulos locais); espelhos de outros sistemas não ecoam;
-- durante a aplicação de um evento recebido (app.jkponte_apply = 'on') nenhum evento de saída é gerado,
-- exceto a resposta explícita do dono (titulo.upsert) feita pela própria função de aplicação.
-- Ids de evento são determinísticos (cliente por atualização, título por versão, pagamento por alocação):
-- reenviar o mesmo fato não duplica nada no outro sistema.

-- Intervalo entre tentativas de envio: 1 min, 5 min, 30 min, 2 h, depois a cada 6 h.
create or replace function public.jkponte_intervalo(p_tentativas int) returns interval
language sql immutable as $$
  select case
    when p_tentativas <= 1 then interval '1 minute'
    when p_tentativas = 2 then interval '5 minutes'
    when p_tentativas = 3 then interval '30 minutes'
    when p_tentativas = 4 then interval '2 hours'
    else interval '6 hours'
  end
$$;

-- Forma de pagamento do contrato a partir do método interno.
create or replace function public.jkponte_forma(p_method text) returns text
language sql immutable as $$
  select case
    when p_method = 'pix' then 'pix'
    when p_method = 'boleto' then 'boleto'
    when p_method = 'dinheiro' then 'dinheiro'
    when p_method in ('cartao_credito', 'cartao_debito') then 'cartao'
    when p_method = 'transferencia' then 'transferencia'
    else 'outro'
  end
$$;

-- Chave do título local: pedido, OS ou (sem pedido) a própria parcela. Renegociação herda a chave do título original.
create or replace function public.jkponte_chave_titulo(p_receivable uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare r receivables;
begin
  select * into r from receivables where id = p_receivable;
  if not found then return p_receivable; end if;
  if r.order_id is not null then return r.order_id; end if;
  if r.service_order_id is not null then return r.service_order_id; end if;
  if r.renegotiated_from is not null then return public.jkponte_chave_titulo(r.renegotiated_from); end if;
  return r.id;
end $$;

-- Ref do título ao qual a parcela pertence (espelho usa a ref do dono; local usa a chave).
create or replace function public.jkponte_ref_titulo_parcela(p_receivable uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare r receivables;
begin
  select * into r from receivables where id = p_receivable;
  if not found then return null; end if;
  return coalesce(r.ponte_titulo_ref, 'jkgestao:tit:' || public.jkponte_chave_titulo(r.id)::text);
end $$;

-- Parcelas locais de um título (exclui espelhos de outros sistemas).
create or replace function public.jkponte_parcelas_locais(p_chave uuid) returns setof receivables
language sql stable security definer set search_path = public as $$
  select x.* from receivables x
  where x.ponte_origem is null and (
    x.order_id = p_chave or x.service_order_id = p_chave or x.id = p_chave
    or x.renegotiated_from = p_chave
    or x.renegotiated_from in (select y.id from receivables y where y.renegotiated_from = p_chave)
  )
$$;

-- Incrementa a versão do título local (cria a linha na primeira vez).
create or replace function public.jkponte_bump_titulo(p_chave uuid) returns int
language plpgsql security definer set search_path = public as $$
declare v int;
begin
  insert into jkponte_titulo (ref, origem, versao, chave_local, atualizado_em)
  values ('jkgestao:tit:' || p_chave::text, 'jkgestao', 1, p_chave, now())
  on conflict (ref) do update set versao = jkponte_titulo.versao + 1, atualizado_em = now()
  returning versao into v;
  return v;
end $$;

-- Grava um evento na caixa de saída, uma linha por peer ativo (mesmo id de evento para todos).
-- Com id determinístico, repetir o mesmo fato não cria segunda linha.
create or replace function public.jkponte_enfileirar(p_tipo text, p_dados jsonb, p_evento text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_evento text := coalesce(p_evento, 'jkgestao:evt:' || gen_random_uuid()::text); v_corpo jsonb;
begin
  v_corpo := jsonb_build_object(
    'id', v_evento, 'tipo', p_tipo, 'origem', 'jkgestao',
    'ocorrido_em', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'dados', p_dados);
  insert into jkponte_saida (evento_id, destino, tipo, corpo)
  select v_evento, sigla, p_tipo, v_corpo from jkponte_conexao where ativo
  on conflict (evento_id, destino) do nothing;
end $$;

-- Monta o estado completo de um título local (contrato titulo.upsert).
create or replace function public.jkponte_montar_titulo(p_chave uuid, p_versao int) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  r record; b record; v_ativos int := 0; v_total bigint := 0; v_pago bigint := 0; v_vencido boolean := false;
  v_parcelas jsonb := '[]'::jsonb; v_venc date; v_venc_max date; v_emissao date; v_desc text;
  v_cliente uuid; v_doc text; v_emp_doc text; v_emp_nome text; v_situacao text;
  v_bol_id text; v_bol_linha text; v_bol_prazo int;
  v_payload jsonb; v_amt bigint; v_paid bigint; v_forma text; v_numero text; v_aberto bigint;
begin
  -- Cliente vem de qualquer parcela (mesmo se todas estiverem canceladas).
  select x.customer_id into v_cliente from jkponte_parcelas_locais(p_chave) x order by x.created_at limit 1;
  select c.document into v_doc from customers c where c.id = v_cliente;
  select cp.document, cp.legal_name into v_emp_doc, v_emp_nome from company cp where cp.id = 1;

  for r in select * from jkponte_parcelas_locais(p_chave) x
           where x.status not in ('cancelado', 'renegociado')
           order by x.due_date, x.installment_no, x.created_at loop
    v_ativos := v_ativos + 1;
    v_amt := round(r.amount * 100)::bigint;
    v_paid := round(r.paid_amount * 100)::bigint;
    v_total := v_total + v_amt;
    v_pago := v_pago + v_paid;
    v_desc := coalesce(v_desc, r.description);
    v_emissao := least(coalesce(v_emissao, r.issue_date), r.issue_date);
    v_venc_max := greatest(coalesce(v_venc_max, r.due_date), r.due_date);
    if r.status <> 'pago' and r.due_date < public.today_sp() then v_vencido := true; end if;
    select bo.* into b from boletos bo where bo.receivable_id = r.id and bo.status <> 'cancelado'
      order by bo.created_at desc limit 1;
    if r.status <> 'pago' and v_venc is null then
      v_venc := r.due_date;
      v_bol_id := b.id::text;
      v_bol_linha := b.digitable_line;
      v_bol_prazo := case when b.id is not null then b.due_date - b.issue_date end;
    end if;
    v_parcelas := v_parcelas || jsonb_build_object(
      'vencimento', r.due_date, 'valor', v_amt,
      'forma', case when b.id is not null then 'boleto' else 'outro' end,
      'boleto_codigo', b.id::text, 'linha_digitavel', b.digitable_line);
  end loop;

  v_aberto := greatest(v_total - v_pago, 0);
  if v_ativos = 0 then v_situacao := 'cancelado';
  elsif v_aberto <= 0 then v_situacao := 'pago';
  elsif v_vencido then v_situacao := 'vencido';
  elsif v_pago > 0 then v_situacao := 'parcial';
  else v_situacao := 'aberto';
  end if;

  v_numero := 'JK-' || upper(left(replace(p_chave::text, '-', ''), 8));
  v_forma := case when v_bol_id is not null then 'boleto' else 'outro' end;

  v_payload := jsonb_build_object(
    'ref', 'jkgestao:tit:' || p_chave::text,
    'versao', p_versao,
    'empresa', jsonb_build_object('documento', v_emp_doc, 'nome', v_emp_nome),
    'cliente_ref', 'jkgestao:cli:' || coalesce(v_cliente::text, ''),
    'cliente_documento', v_doc,
    'numero', v_numero,
    'descricao', coalesce(v_desc, v_numero),
    'emissao', v_emissao,
    'vencimento', coalesce(v_venc, v_venc_max),
    'valor_total', v_total,
    'valor_pago', v_pago,
    'valor_aberto', v_aberto,
    'situacao', v_situacao,
    'forma_prevista', v_forma,
    'parcelas', v_parcelas,
    'atualizado_em', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'));

  if v_bol_id is not null then
    v_payload := v_payload || jsonb_build_object('boleto', jsonb_strip_nulls(jsonb_build_object(
      'codigo', v_bol_id, 'linha_digitavel', v_bol_linha, 'prazo_dias', v_bol_prazo)));
  end if;
  return v_payload;
end $$;

-- Publica o título local: incrementa a versão e enfileira titulo.upsert (ou titulo.cancelado, se todas as parcelas foram canceladas).
create or replace function public.jkponte_publicar_titulo(p_chave uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v int; p jsonb; v_evento text;
begin
  v := public.jkponte_bump_titulo(p_chave);
  p := public.jkponte_montar_titulo(p_chave, v);
  v_evento := 'jkgestao:evt:tit:' || p_chave::text || ':v' || v::text;
  if p->>'situacao' = 'cancelado' then
    perform public.jkponte_enfileirar('titulo.cancelado', jsonb_build_object(
      'ref', p->>'ref', 'versao', v, 'motivo', 'Cancelado no JK GESTÃO',
      'cancelado_em', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')), v_evento);
  else
    perform public.jkponte_enfileirar('titulo.upsert', p, v_evento);
  end if;
end $$;

-- Gatilho: qualquer mudança em parcela local publica o título inteiro (estado completo).
create or replace function public.jkponte_on_receivable() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if current_setting('app.jkponte_apply', true) = 'on' then return null; end if;
  if NEW.ponte_origem is not null then return null; end if;
  perform public.jkponte_publicar_titulo(public.jkponte_chave_titulo(NEW.id));
  return null;
end $$;
drop trigger if exists trg_jkponte_receivable on public.receivables;
create trigger trg_jkponte_receivable after insert or update on public.receivables
  for each row execute function public.jkponte_on_receivable();

-- Payload do cliente (usado pelo gatilho e pelo histórico).
create or replace function public.jkponte_payload_cliente(c customers) returns jsonb
language sql immutable as $$
  select jsonb_build_object(
    'ref', 'jkgestao:cli:' || c.id::text,
    'documento', c.document,
    'nome', c.name,
    'nome_fantasia', c.trade_name,
    'telefone', coalesce(c.whatsapp, c.phone),
    'email', c.email,
    'tipo', case c.segment when 'evento' then 'eventual' when 'ponto_fixo' then 'ponto_fixo' end,
    'atualizado_em', to_char(c.updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'))
$$;

create or replace function public.jkponte_emitir_cliente(c customers) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.jkponte_enfileirar('cliente.upsert', public.jkponte_payload_cliente(c),
    'jkgestao:evt:cli:' || c.id::text || ':' || extract(epoch from c.updated_at)::bigint::text);
end $$;

-- Gatilho: cliente criado ou alterado vira cliente.upsert.
create or replace function public.jkponte_on_customer() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if current_setting('app.jkponte_apply', true) = 'on' then return null; end if;
  perform public.jkponte_emitir_cliente(NEW);
  return null;
end $$;
drop trigger if exists trg_jkponte_customer on public.customers;
create trigger trg_jkponte_customer after insert or update on public.customers
  for each row execute function public.jkponte_on_customer();

-- Pagamento local (entrada) aplicado a uma parcela vira pagamento.registrado, uma linha por alocação.
create or replace function public.jkponte_emitir_pagamento(p_alloc uuid) returns void
language plpgsql security definer set search_path = public as $$
declare a payment_allocations; p payments; rec receivables;
begin
  select * into a from payment_allocations where id = p_alloc;
  if not found or a.receivable_id is null then return; end if;
  select * into p from payments where id = a.payment_id;
  -- Só pagamento conferido (verified) sai da ponte; quando for conferido depois, o gatilho de verified envia.
  if p.direction <> 'entrada' or not p.verified or coalesce(p.idempotency_key, '') like 'ponte:%' then return; end if;
  select * into rec from receivables where id = a.receivable_id;
  perform public.jkponte_enfileirar('pagamento.registrado', jsonb_build_object(
    'ref', 'jkgestao:pag:' || a.id::text,
    'titulo_ref', public.jkponte_ref_titulo_parcela(rec.id),
    'valor', round(coalesce(nullif(a.principal, 0), a.amount) * 100)::bigint,
    'data', p.paid_at,
    'forma', public.jkponte_forma(p.method),
    'registrado_em', to_char(p.created_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')),
    'jkgestao:evt:pag:' || a.id::text || ':reg');
end $$;

create or replace function public.jkponte_emitir_estorno(p_alloc uuid) returns void
language plpgsql security definer set search_path = public as $$
declare a payment_allocations; p payments;
begin
  select * into a from payment_allocations where id = p_alloc;
  if not found or a.receivable_id is null then return; end if;
  select * into p from payments where id = a.payment_id;
  if p.direction <> 'entrada' or coalesce(p.idempotency_key, '') like 'ponte:%' then return; end if;
  perform public.jkponte_enfileirar('pagamento.estornado', jsonb_build_object(
    'ref', 'jkgestao:pag:' || a.id::text,
    'titulo_ref', public.jkponte_ref_titulo_parcela(a.receivable_id),
    'motivo', coalesce(p.reverse_reason, 'Estorno'),
    'estornado_em', to_char(coalesce(p.reversed_at, now()) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')),
    'jkgestao:evt:pag:' || a.id::text || ':est');
end $$;

create or replace function public.jkponte_on_alocacao() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if current_setting('app.jkponte_apply', true) = 'on' then return null; end if;
  perform public.jkponte_emitir_pagamento(NEW.id);
  return null;
end $$;
drop trigger if exists trg_jkponte_alocacao on public.payment_allocations;
create trigger trg_jkponte_alocacao after insert on public.payment_allocations
  for each row execute function public.jkponte_on_alocacao();

-- Pagamento que passa a ser conferido envia todas as suas alocações (ids determinísticos: sem duplicidade).
create or replace function public.jkponte_on_verificacao() returns trigger
language plpgsql security definer set search_path = public as $$
declare a record;
begin
  if current_setting('app.jkponte_apply', true) = 'on' then return null; end if;
  if NEW.verified and not OLD.verified then
    for a in select al.id from payment_allocations al where al.payment_id = NEW.id and al.receivable_id is not null loop
      perform public.jkponte_emitir_pagamento(a.id);
    end loop;
  end if;
  return null;
end $$;
drop trigger if exists trg_jkponte_verificacao on public.payments;
create trigger trg_jkponte_verificacao after update of verified on public.payments
  for each row execute function public.jkponte_on_verificacao();

-- Estorno de pagamento local vira pagamento.estornado (uma linha por alocação).
create or replace function public.jkponte_on_estorno() returns trigger
language plpgsql security definer set search_path = public as $$
declare a record;
begin
  if current_setting('app.jkponte_apply', true) = 'on' then return null; end if;
  if OLD.reversed_at is null and NEW.reversed_at is not null then
    for a in select al.id from payment_allocations al where al.payment_id = NEW.id and al.receivable_id is not null loop
      perform public.jkponte_emitir_estorno(a.id);
    end loop;
  end if;
  return null;
end $$;
drop trigger if exists trg_jkponte_estorno on public.payments;
create trigger trg_jkponte_estorno after update of reversed_at on public.payments
  for each row execute function public.jkponte_on_estorno();

-- Pagamento recebido de outro sistema só pode ser estornado pelo sistema que o registrou.
create or replace function public.jkponte_guard_estorno() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if current_setting('app.jkponte_apply', true) = 'on' then return NEW; end if;
  if OLD.reversed_at is null and NEW.reversed_at is not null and coalesce(OLD.idempotency_key, '') like 'ponte:%' then
    raise exception 'Pagamento recebido de outro sistema da ponte: estorne no sistema que o registrou' using errcode = 'P0001';
  end if;
  return NEW;
end $$;
drop trigger if exists trg_jkponte_guard_estorno on public.payments;
create trigger trg_jkponte_guard_estorno before update of reversed_at on public.payments
  for each row execute function public.jkponte_guard_estorno();
