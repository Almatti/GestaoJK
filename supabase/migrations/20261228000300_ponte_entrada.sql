-- Ponte financeira: aplicação de eventos recebidos, conferência, envio e ações da tela administrativa.
-- Erros de negócio são lançados com prefixo 'PONTE: ' (a mensagem chega ao outro sistema sem dados pessoais).
-- Qualquer outro erro vira 'evento rejeitado', para não vazar dados de cliente em mensagem ou log.

create or replace function public.jkponte_cliente_local(p_origem text, p_ref text, p_doc text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if p_ref is not null then
    select id_local into v from jkponte_vinculo where sigla = p_origem and tipo = 'cliente' and ref_externa = p_ref;
  end if;
  if v is null and p_doc is not null then
    select id into v from customers where document = p_doc;
    if v is not null and p_ref is not null then
      insert into jkponte_vinculo (sigla, tipo, ref_externa, id_local, documento) values (p_origem, 'cliente', p_ref, v, p_doc)
      on conflict (sigla, tipo, ref_externa) do update set id_local = excluded.id_local, documento = excluded.documento;
    end if;
  end if;
  if v is null then raise exception 'PONTE: cliente sem vínculo' using errcode = 'P0001'; end if;
  return v;
end $$;

-- cliente.upsert: casa pelo documento; sem documento vai para a lista de vínculo manual.
create or replace function public.jkponte_aplicar_cliente(p_origem text, d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_ref text := d->>'ref'; v_doc text := nullif(regexp_replace(coalesce(d->>'documento', ''), '\D', '', 'g'), ''); v_cust uuid;
begin
  if v_ref is null then raise exception 'PONTE: cliente sem referência' using errcode = '22023'; end if;
  if exists (select 1 from jkponte_vinculo where sigla = p_origem and tipo = 'cliente' and ref_externa = v_ref and id_local is not null) then
    return jsonb_build_object('resultado', 'ok', 'mensagem', 'cliente já vinculado');
  end if;
  if v_doc is null then
    insert into jkponte_vinculo (sigla, tipo, ref_externa, documento) values (p_origem, 'cliente', v_ref, null)
    on conflict (sigla, tipo, ref_externa) do nothing;
    return jsonb_build_object('resultado', 'ok', 'mensagem', 'cliente sem documento: aguarda vínculo manual');
  end if;
  select id into v_cust from customers where document = v_doc;
  if v_cust is null then
    insert into customers (person_type, name, trade_name, document, phone, email, segment, status)
    values (case when length(v_doc) = 11 then 'PF' else 'PJ' end,
            coalesce(nullif(d->>'nome', ''), 'Cliente ' || p_origem), nullif(d->>'nome_fantasia', ''), v_doc,
            nullif(d->>'telefone', ''), nullif(d->>'email', ''),
            case when d->>'tipo' = 'eventual' then 'evento' else 'ponto_fixo' end, 'ativo')
    returning id into v_cust;
  end if;
  insert into jkponte_vinculo (sigla, tipo, ref_externa, id_local, documento) values (p_origem, 'cliente', v_ref, v_cust, v_doc)
  on conflict (sigla, tipo, ref_externa) do update set id_local = excluded.id_local, documento = excluded.documento;
  return jsonb_build_object('resultado', 'ok', 'mensagem', 'cliente vinculado');
end $$;

-- titulo.upsert: espelho de título de outro sistema. Versão antiga é ignorada. Valor pago é distribuído pelas parcelas em ordem.
create or replace function public.jkponte_aplicar_titulo(p_origem text, d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_ref text := d->>'ref'; v_ve int := (d->>'versao')::int; v_atual jkponte_titulo; v_cust uuid;
  v_doc text := nullif(regexp_replace(coalesce(d->>'cliente_documento', ''), '\D', '', 'g'), '');
  v_emissao date := coalesce((d->>'emissao')::date, public.today_sp());
  v_parcelas jsonb; v_n int; i int; p jsonb; v_valor bigint; v_pagar bigint; v_rest bigint;
  v_st text; v_rec receivables; v_desc text := coalesce(nullif(d->>'descricao', ''), d->>'numero', 'Título ' || p_origem);
begin
  if v_ref is null or v_ve is null then raise exception 'PONTE: título sem referência ou versão' using errcode = '22023'; end if;
  if v_ref like 'jkgestao:%' then return jsonb_build_object('resultado', 'ignorado', 'mensagem', 'título deste sistema'); end if;
  select * into v_atual from jkponte_titulo where ref = v_ref for update;
  if found then
    if v_atual.origem <> p_origem then raise exception 'PONTE: título pertence a outro sistema' using errcode = 'P0001'; end if;
    if v_atual.versao >= v_ve then return jsonb_build_object('resultado', 'ignorado', 'mensagem', 'versão antiga'); end if;
  end if;
  -- Título cancelado no dono chega sem parcelas: só cancela o espelho (sem criar parcela de valor zero).
  if d->>'situacao' = 'cancelado' and (jsonb_typeof(d->'parcelas') is distinct from 'array' or jsonb_array_length(d->'parcelas') = 0) then
    update receivables set status = 'cancelado' where ponte_titulo_ref = v_ref and status <> 'cancelado';
    insert into jkponte_titulo (ref, origem, versao, atualizado_em) values (v_ref, p_origem, v_ve, now())
    on conflict (ref) do update set versao = excluded.versao, atualizado_em = now();
    return jsonb_build_object('resultado', 'ok', 'mensagem', 'título cancelado');
  end if;

  v_cust := public.jkponte_cliente_local(p_origem, d->>'cliente_ref', v_doc);
  if jsonb_typeof(d->'parcelas') = 'array' and jsonb_array_length(d->'parcelas') > 0 then
    v_parcelas := d->'parcelas';
  else
    v_parcelas := jsonb_build_array(jsonb_build_object(
      'vencimento', coalesce(d->>'vencimento', v_emissao::text), 'valor', d->'valor_total'));
  end if;
  v_n := jsonb_array_length(v_parcelas);
  v_rest := coalesce((d->>'valor_pago')::bigint, 0);
  if v_rest > coalesce((d->>'valor_total')::bigint, 0) then
    raise exception 'PONTE: valor pago maior que o total' using errcode = '22023';
  end if;

  for i in 0 .. v_n - 1 loop
    p := v_parcelas -> i;
    v_valor := (p->>'valor')::bigint;
    v_pagar := least(v_rest, v_valor);
    v_rest := v_rest - v_pagar;
    v_st := case when d->>'situacao' = 'cancelado' then 'cancelado'
                 when v_pagar >= v_valor then 'pago'
                 when v_pagar > 0 then 'parcialmente_pago' else 'em_aberto' end;
    select * into v_rec from receivables where ponte_titulo_ref = v_ref and ponte_parcela = i;
    if found then
      update receivables set customer_id = v_cust, description = v_desc, due_date = (p->>'vencimento')::date,
             issue_date = v_emissao, competence_date = v_emissao, installment_no = i + 1, installment_count = v_n,
             amount = round(v_valor / 100.0, 2), paid_amount = round(v_pagar / 100.0, 2), status = v_st,
             paid_at = case when v_st = 'pago' then public.today_sp() end,
             ponte_origem = p_origem, ponte_boleto_codigo = p->>'boleto_codigo', ponte_linha_digitavel = p->>'linha_digitavel'
       where id = v_rec.id;
    else
      insert into receivables (customer_id, description, due_date, issue_date, competence_date, installment_no, installment_count,
                               amount, paid_amount, status, paid_at, ponte_origem, ponte_titulo_ref, ponte_parcela,
                               ponte_boleto_codigo, ponte_linha_digitavel)
      values (v_cust, v_desc, (p->>'vencimento')::date, v_emissao, v_emissao, i + 1, v_n,
              round(v_valor / 100.0, 2), round(v_pagar / 100.0, 2), v_st,
              case when v_st = 'pago' then public.today_sp() end, p_origem, v_ref, i,
              p->>'boleto_codigo', p->>'linha_digitavel');
    end if;
  end loop;
  -- Parcelas que sumiram do título (ex.: renegociação no dono) ficam canceladas, com histórico preservado.
  update receivables set status = 'cancelado'
   where ponte_titulo_ref = v_ref and ponte_parcela >= v_n and status <> 'cancelado';

  insert into jkponte_titulo (ref, origem, versao, atualizado_em) values (v_ref, p_origem, v_ve, now())
  on conflict (ref) do update set versao = excluded.versao, atualizado_em = now();
  return jsonb_build_object('resultado', 'ok', 'mensagem', 'título atualizado');
end $$;

-- pagamento.registrado: lança o pagamento num título local, baixa as parcelas em ordem e pede ao dono a resposta (titulo.upsert).
create or replace function public.jkponte_aplicar_pagamento(p_origem text, d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_ref text := d->>'ref'; v_tref text := d->>'titulo_ref';
  v_valor numeric := round(((d->>'valor')::bigint) / 100.0, 2); v_rest numeric := v_valor; v_take numeric;
  v_tit jkponte_titulo; v_rec receivables; v_pay uuid; v_acc uuid; v_cust uuid; v_paid_at date := (d->>'data')::date;
  v_metodo text; v_new_paid numeric; v_new_status text;
begin
  if v_ref is null or v_tref is null or v_valor is null or v_paid_at is null then
    raise exception 'PONTE: pagamento incompleto' using errcode = '22023';
  end if;
  if v_valor <= 0 then raise exception 'PONTE: valor deve ser positivo' using errcode = '22023'; end if;
  select * into v_tit from jkponte_titulo where ref = v_tref;
  if not found then raise exception 'PONTE: título não encontrado' using errcode = 'P0001'; end if;
  if v_tit.origem <> 'jkgestao' then
    return jsonb_build_object('resultado', 'ignorado', 'mensagem', 'título de outro dono: não se aplica a este sistema');
  end if;
  v_metodo := case d->>'forma' when 'pix' then 'pix' when 'boleto' then 'boleto' when 'dinheiro' then 'dinheiro'
                  when 'cartao' then 'cartao_credito' when 'transferencia' then 'transferencia' else 'outro' end;
  v_acc := (select id from financial_accounts where active order by kind = 'banco' desc, name limit 1);
  select x.customer_id into v_cust from jkponte_parcelas_locais(v_tit.chave_local) x order by x.created_at limit 1;

  insert into payments (direction, method, amount, paid_at, account_id, customer_id, external_ref, verified, notes, idempotency_key)
  values ('entrada', v_metodo, v_valor, v_paid_at, v_acc, v_cust, v_ref, false,
          'Registrado pela ponte (' || p_origem || ')', 'ponte:' || v_ref)
  returning id into v_pay;

  for v_rec in select x.* from jkponte_parcelas_locais(v_tit.chave_local) x
               where x.status not in ('cancelado', 'renegociado', 'pago') and x.amount > x.paid_amount
               order by x.due_date, x.installment_no, x.created_at loop
    exit when v_rest <= 0;
    v_take := least(v_rest, round(v_rec.amount - v_rec.paid_amount, 2));
    insert into payment_allocations (payment_id, receivable_id, amount, principal) values (v_pay, v_rec.id, v_take, v_take);
    v_new_paid := round(v_rec.paid_amount + v_take, 2);
    v_new_status := case when v_new_paid >= v_rec.amount then 'pago' else 'parcialmente_pago' end;
    update receivables set paid_amount = v_new_paid, status = v_new_status,
           paid_at = case when v_new_status = 'pago' then v_paid_at end,
           payment_method = case when v_new_status = 'pago' then v_metodo else payment_method end
     where id = v_rec.id;
    if v_new_status = 'pago' then
      update boletos set status = 'liquidado' where receivable_id = v_rec.id and status = 'registrado';
    end if;
    v_rest := v_rest - v_take;
  end loop;
  if v_rest > 0 then raise exception 'PONTE: valor maior que o saldo em aberto' using errcode = 'P0001'; end if;

  if v_acc is not null then
    insert into financial_transactions (account_id, kind, amount, occurred_on, description, payment_id)
    values (v_acc, 'recebimento', v_valor, v_paid_at, 'Recebimento pela ponte (' || p_origem || ')', v_pay);
  end if;
  return jsonb_build_object('resultado', 'ok', 'mensagem', 'pagamento lançado', 'responder', v_tit.chave_local::text);
end $$;

-- pagamento.estornado: só o sistema que registrou o pagamento pode estorná-lo.
create or replace function public.jkponte_aplicar_estorno(p_origem text, d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_ref text := d->>'ref'; p payments; a payment_allocations; v_chave uuid;
begin
  select * into p from payments where idempotency_key = 'ponte:' || v_ref;
  if not found then return jsonb_build_object('resultado', 'ignorado', 'mensagem', 'pagamento não encontrado aqui'); end if;
  if p.reversed_at is not null then return jsonb_build_object('resultado', 'ok', 'mensagem', 'já estornado'); end if;

  select jkponte_chave_titulo(al.receivable_id) into v_chave
    from payment_allocations al join receivables r on r.id = al.receivable_id
   where al.payment_id = p.id and r.ponte_origem is null limit 1;

  for a in select * from payment_allocations where payment_id = p.id and not reversed loop
    if a.receivable_id is not null then
      update receivables set paid_amount = round(paid_amount - a.principal, 2),
             status = case when round(paid_amount - a.principal, 2) <= 0 then 'em_aberto' else 'parcialmente_pago' end,
             paid_at = null
       where id = a.receivable_id;
    end if;
    update payment_allocations set reversed = true where id = a.id;
  end loop;
  update payments set reversed_at = now(), reverse_reason = coalesce(nullif(d->>'motivo', ''), 'Estorno pela ponte') where id = p.id;
  insert into financial_transactions (account_id, kind, amount, occurred_on, description, payment_id)
  select account_id, 'estorno', -amount, public.today_sp(), 'Estorno pela ponte', payment_id
    from financial_transactions where payment_id = p.id and kind in ('recebimento', 'pagamento');
  return jsonb_build_object('resultado', 'ok', 'mensagem', 'pagamento estornado', 'responder', v_chave::text);
end $$;

-- titulo.cancelado: só o dono cancela o próprio título.
create or replace function public.jkponte_aplicar_cancelamento(p_origem text, d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_ref text := d->>'ref'; v_ve int := (d->>'versao')::int; v_atual jkponte_titulo;
begin
  select * into v_atual from jkponte_titulo where ref = v_ref for update;
  if not found then return jsonb_build_object('resultado', 'ignorado', 'mensagem', 'título desconhecido aqui'); end if;
  if v_atual.origem = 'jkgestao' then
    raise exception 'PONTE: título deste sistema não pode ser cancelado por outro' using errcode = 'P0001';
  end if;
  if v_atual.origem <> p_origem then raise exception 'PONTE: título pertence a outro sistema' using errcode = 'P0001'; end if;
  if v_atual.versao >= v_ve then return jsonb_build_object('resultado', 'ignorado', 'mensagem', 'versão antiga'); end if;
  update receivables set status = 'cancelado' where ponte_titulo_ref = v_ref and status <> 'cancelado';
  update jkponte_titulo set versao = v_ve, atualizado_em = now() where ref = v_ref;
  return jsonb_build_object('resultado', 'ok', 'mensagem', 'título cancelado');
end $$;

create or replace function public.jkponte_processar(p_origem text, p_evento jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare d jsonb := coalesce(p_evento->'dados', '{}'::jsonb); t text := p_evento->>'tipo';
begin
  case t
    when 'cliente.upsert' then return public.jkponte_aplicar_cliente(p_origem, d);
    when 'titulo.upsert' then return public.jkponte_aplicar_titulo(p_origem, d);
    when 'pagamento.registrado' then return public.jkponte_aplicar_pagamento(p_origem, d);
    when 'pagamento.estornado' then return public.jkponte_aplicar_estorno(p_origem, d);
    when 'titulo.cancelado' then return public.jkponte_aplicar_cancelamento(p_origem, d);
    else return jsonb_build_object('resultado', 'ignorado', 'mensagem', 'tipo não suportado');
  end case;
end $$;

-- Entrada de um evento (dedupe pelo id). Chamada só pelo servidor (service_role).
create or replace function public.jkponte_aplicar_evento(p_origem text, p_evento jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id text := p_evento->>'id'; v_tipo text := p_evento->>'tipo'; v_res jsonb; v_n int; v_responder text;
begin
  if not exists (select 1 from jkponte_conexao where sigla = p_origem and ativo) then
    raise exception 'PONTE: origem desconhecida ou inativa' using errcode = '22023';
  end if;
  if v_id is null or v_tipo is null or coalesce(p_evento->>'origem', '') <> p_origem then
    raise exception 'PONTE: evento inválido' using errcode = '22023';
  end if;
  insert into jkponte_entrada (id, origem, tipo, resultado) values (v_id, p_origem, v_tipo, 'ok')
  on conflict (id) do nothing;
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return jsonb_build_object('id', v_id, 'resultado', 'ok', 'mensagem', 'já processado');
  end if;

  begin
    perform set_config('app.jkponte_apply', 'on', true);
    v_res := public.jkponte_processar(p_origem, p_evento);
  exception when others then
    v_res := jsonb_build_object('resultado', 'erro',
      'mensagem', case when sqlerrm like 'PONTE: %' then substr(sqlerrm, 8) else 'evento rejeitado' end);
  end;
  perform set_config('app.jkponte_apply', 'off', true);

  if v_res->>'resultado' = 'erro' then
    insert into jkponte_log (sigla, nivel, tipo, referencia, mensagem) values (p_origem, 'erro', v_tipo, v_id, v_res->>'mensagem');
  end if;
  update jkponte_entrada set resultado = v_res->>'resultado', mensagem = v_res->>'mensagem' where id = v_id;

  -- Dono do título responde com o estado completo depois de aplicar um pagamento ou estorno.
  v_responder := v_res->>'responder';
  if v_responder is not null and v_res->>'resultado' = 'ok' then
    perform public.jkponte_publicar_titulo(v_responder::uuid);
  end if;
  return jsonb_build_object('id', v_id, 'resultado', v_res->>'resultado', 'mensagem', v_res->>'mensagem');
end $$;

-- Conferência: título de outro sistema que mostra um dos nossos é comparado com o nosso estado (só registra divergência).
create or replace function public.jkponte_conferir_local(p_origem text, d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_ref text := d->>'ref'; t jkponte_titulo; loc jsonb;
begin
  select * into t from jkponte_titulo where ref = v_ref;
  if not found or t.origem <> 'jkgestao' then
    return jsonb_build_object('resultado', 'ignorado', 'mensagem', 'título não é deste sistema');
  end if;
  loc := public.jkponte_montar_titulo(t.chave_local, t.versao);
  if (loc->>'valor_total')::bigint is distinct from (d->>'valor_total')::bigint
     or (loc->>'valor_pago')::bigint is distinct from (d->>'valor_pago')::bigint
     or loc->>'situacao' is distinct from d->>'situacao' then
    insert into jkponte_log (sigla, nivel, tipo, referencia, mensagem)
    values (p_origem, 'divergencia', 'titulo', v_ref, 'Valores ou situação diferentes do que este sistema tem');
    return jsonb_build_object('resultado', 'ok', 'mensagem', 'divergência registrada');
  end if;
  return jsonb_build_object('resultado', 'ok', 'mensagem', 'conferido');
end $$;

-- Lista títulos locais alterados desde a data, em páginas (cursor = último ts + ref).
create or replace function public.jkponte_titulos_para(p_desde timestamptz, p_apos timestamptz, p_apos_ref text, p_limite int default 100)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t record; v_lista jsonb := '[]'::jsonb; v_n int := 0; v_prox jsonb := null; v_ts timestamptz; v_ref text;
begin
  for t in select pt.ref, pt.chave_local, pt.versao, pt.atualizado_em from jkponte_titulo pt
           where pt.origem = 'jkgestao' and pt.atualizado_em >= p_desde
             and (p_apos is null or (pt.atualizado_em, pt.ref) > (p_apos, p_apos_ref))
           order by pt.atualizado_em, pt.ref limit p_limite + 1 loop
    v_n := v_n + 1;
    if v_n > p_limite then
      v_prox := jsonb_build_object('ts', v_ts, 'ref', v_ref);
      exit;
    end if;
    v_lista := v_lista || public.jkponte_montar_titulo(t.chave_local, t.versao);
    v_ts := t.atualizado_em;
    v_ref := t.ref;
  end loop;
  return jsonb_build_object('titulos', v_lista, 'proximo', v_prox);
end $$;

-- Resultado do envio: aplica respostas do destino ou reagenda por falha de transporte (sem loop infinito: 'erro' não é reenviado).
create or replace function public.jkponte_registrar_envio(p_destino text, p_resultados jsonb, p_ids uuid[], p_falha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r jsonb; v_st text; v_n int := 0; v_ok int := 0;
begin
  if p_falha is not null then
    update jkponte_saida set tentativas = tentativas + 1, proxima_tentativa = now() + public.jkponte_intervalo(tentativas + 1),
           resultado_mensagem = left(p_falha, 200)
     where id = any(p_ids) and status = 'pendente';
    get diagnostics v_n = row_count;
    update jkponte_conexao set ultimo_erro_em = now(), ultimo_erro = left(p_falha, 200) where sigla = p_destino;
    return jsonb_build_object('reagendados', v_n);
  end if;

  for r in select * from jsonb_array_elements(coalesce(p_resultados, '[]'::jsonb)) loop
    v_st := case r->>'resultado' when 'ok' then 'enviado' when 'ignorado' then 'ignorado' else 'erro' end;
    update jkponte_saida set status = v_st, tentativas = tentativas + 1, resultado_mensagem = left(r->>'mensagem', 200),
           enviado_em = case when v_st = 'enviado' then now() end
     where evento_id = r->>'id' and destino = p_destino and status = 'pendente';
    if v_st = 'enviado' then v_ok := v_ok + 1; end if;
    if v_st = 'erro' then
      insert into jkponte_log (sigla, nivel, tipo, referencia, mensagem)
      select p_destino, 'erro', tipo, r->>'id', left(coalesce(r->>'mensagem', ''), 200)
        from jkponte_saida where evento_id = r->>'id' and destino = p_destino;
    end if;
  end loop;

  -- Eventos enviados que o destino não respondeu voltam para a fila.
  update jkponte_saida set tentativas = tentativas + 1, proxima_tentativa = now() + public.jkponte_intervalo(tentativas + 1),
         resultado_mensagem = 'sem resposta do destino'
   where id = any(p_ids) and status = 'pendente';
  if v_ok > 0 then update jkponte_conexao set ultimo_envio_ok_em = now() where sigla = p_destino; end if;
  return jsonb_build_object('enviados', v_ok);
end $$;

-- Ativa ou desativa um peer. Só ativa depois que o servidor confirmou as variáveis (configurado = true).
create or replace function public.jkponte_ativar(p_sigla text, p_ativo boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform require_perm('admin', 'edit');
  if p_ativo and not exists (select 1 from jkponte_conexao where sigla = p_sigla and configurado) then
    raise exception 'Configure as variáveis do sistema antes de ativar' using errcode = 'P0001';
  end if;
  update jkponte_conexao set ativo = p_ativo, atualizado_em = now() where sigla = p_sigla;
end $$;

-- Histórico completo: enfileira clientes, títulos e pagamentos que já existem (primeira ligação e reenvio).
-- Ids determinísticos: reenviar não duplica pagamento no outro sistema.
create or replace function public.jkponte_enviar_historico_interno() returns int
language plpgsql security definer set search_path = public as $$
declare c customers; k uuid; a record; n int := 0;
begin
  for c in select * from customers loop
    perform public.jkponte_emitir_cliente(c);
    n := n + 1;
  end loop;
  for k in select distinct public.jkponte_chave_titulo(r.id) from receivables r where r.ponte_origem is null loop
    perform public.jkponte_publicar_titulo(k);
    n := n + 1;
  end loop;
  for a in select al.id, p.reversed_at from payment_allocations al join payments p on p.id = al.payment_id
           where al.receivable_id is not null loop
    perform public.jkponte_emitir_pagamento(a.id);
    if a.reversed_at is not null then perform public.jkponte_emitir_estorno(a.id); end if;
  end loop;
  return n;
end $$;

-- Ação da tela: só administrador, e só com algum sistema ativo.
create or replace function public.jkponte_enviar_historico() returns int
language plpgsql security definer set search_path = public as $$
begin
  perform require_perm('admin', 'edit');
  if not exists (select 1 from jkponte_conexao where ativo) then
    raise exception 'Nenhum sistema ativo para receber o histórico' using errcode = 'P0001';
  end if;
  return public.jkponte_enviar_historico_interno();
end $$;

-- Ações da tela administrativa.
create or replace function public.jkponte_reenviar(p_saida uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform require_perm('admin', 'edit');
  update jkponte_saida set status = 'pendente', proxima_tentativa = now()
   where id = p_saida and status in ('pendente', 'erro');
  if not found then raise exception 'Evento não pode ser reenviado' using errcode = 'P0001'; end if;
end $$;

create or replace function public.jkponte_vincular_cliente(p_vinculo uuid, p_customer uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform require_perm('admin', 'edit');
  update jkponte_vinculo set id_local = p_customer where id = p_vinculo and id_local is null;
  if not found then raise exception 'Vínculo não encontrado ou já vinculado' using errcode = 'P0001'; end if;
end $$;

-- Permissões: funções internas e de servidor não são chamáveis pelo navegador.
revoke all on function public.jkponte_aplicar_evento(text, jsonb), public.jkponte_titulos_para(timestamptz, timestamptz, text, int),
  public.jkponte_registrar_envio(text, jsonb, uuid[], text), public.jkponte_conferir_local(text, jsonb)
  from public, anon, authenticated;
grant execute on function public.jkponte_aplicar_evento(text, jsonb), public.jkponte_titulos_para(timestamptz, timestamptz, text, int),
  public.jkponte_registrar_envio(text, jsonb, uuid[], text), public.jkponte_conferir_local(text, jsonb)
  to service_role;

revoke all on function public.jkponte_reenviar(uuid), public.jkponte_vincular_cliente(uuid, uuid), public.jkponte_ativar(text, boolean), public.jkponte_enviar_historico() from public, anon;
grant execute on function public.jkponte_reenviar(uuid), public.jkponte_vincular_cliente(uuid, uuid), public.jkponte_ativar(text, boolean), public.jkponte_enviar_historico() to authenticated;

revoke all on function public.jkponte_cliente_local(text, text, text), public.jkponte_aplicar_cliente(text, jsonb),
  public.jkponte_aplicar_titulo(text, jsonb), public.jkponte_aplicar_pagamento(text, jsonb), public.jkponte_aplicar_estorno(text, jsonb),
  public.jkponte_aplicar_cancelamento(text, jsonb), public.jkponte_processar(text, jsonb),
  public.jkponte_intervalo(int), public.jkponte_forma(text), public.jkponte_chave_titulo(uuid), public.jkponte_parcelas_locais(uuid),
  public.jkponte_bump_titulo(uuid), public.jkponte_enfileirar(text, jsonb, text), public.jkponte_montar_titulo(uuid, int),
  public.jkponte_publicar_titulo(uuid), public.jkponte_on_receivable(), public.jkponte_on_customer(), public.jkponte_on_alocacao(),
  public.jkponte_on_estorno(), public.jkponte_guard_estorno(),
  public.jkponte_ref_titulo_parcela(uuid), public.jkponte_payload_cliente(customers), public.jkponte_emitir_cliente(customers),
  public.jkponte_emitir_pagamento(uuid), public.jkponte_emitir_estorno(uuid), public.jkponte_enviar_historico_interno()
  from public, anon, authenticated;
