-- Ponte financeira (contrato v1): eventos de saída, entrada, dedupe, versões, pagamentos, estornos, vínculos e envio.
\set QUIET on

create or replace function public.t_ponte_evt(p_origem text, p_tipo text, p_id text, p_dados jsonb) returns jsonb
language sql as $$
  select jsonb_build_object('id', p_id, 'tipo', p_tipo, 'origem', p_origem,
                            'ocorrido_em', '2026-12-28T12:00:00Z', 'dados', p_dados)
$$;

create or replace function public.t_ev_res(p_origem text, p_evt jsonb) returns text
language sql as $$ select (jkponte_aplicar_evento(p_origem, p_evt))->>'resultado' $$;
create or replace function public.t_ev_msg(p_origem text, p_evt jsonb) returns text
language sql as $$ select (jkponte_aplicar_evento(p_origem, p_evt))->>'mensagem' $$;

update jkponte_conexao set ativo = true;
create temp table pctx(k text primary key, v text);
create temp table pout(n int);
insert into pout select count(*) from jkponte_saida;

-- Intervalos de nova tentativa do contrato: 1 min, 5 min, 30 min, 2 h, depois a cada 6 h.
select t_assert(jkponte_intervalo(1) = interval '1 minute' and jkponte_intervalo(4) = interval '2 hours' and jkponte_intervalo(9) = interval '6 hours', 'intervalos de nova tentativa seguem o contrato');
select t_assert(jkponte_forma('cartao_debito') = 'cartao' and jkponte_forma('xyz') = 'outro', 'forma de pagamento mapeada para o contrato');

-- 1) Cliente local novo gera cliente.upsert para cada peer (um evento por destino, mesmo id).
insert into customers (person_type, name, document, status) values ('PJ', 'Cliente Ponte Local', '33000167000101', 'ativo');
select t_assert((select count(*) from jkponte_saida where tipo = 'cliente.upsert' and corpo->'dados'->>'documento' = '33000167000101') = 2,
  'cliente local gera cliente.upsert para cada peer');
select t_assert((select count(distinct evento_id) from jkponte_saida where tipo = 'cliente.upsert' and corpo->'dados'->>'documento' = '33000167000101') = 1,
  'mesmo cliente tem o mesmo id de evento nos dois peers');

-- 2) Título local avulso: titulo.upsert versão 1 com valores em centavos.
insert into receivables (customer_id, description, due_date, amount)
  values ((select id from customers where document = '33000167000101'), 'Venda avulsa ponte', current_date + 30, 100);
insert into pctx select 'local', id::text from receivables where description = 'Venda avulsa ponte';
select t_assert((select corpo->'dados'->>'versao' from jkponte_saida where tipo = 'titulo.upsert' and corpo->'dados'->>'ref' = 'jkgestao:tit:' || (select v from pctx where k = 'local') order by criado_em desc limit 1) = '1',
  'título local começa na versão 1');
select t_assert((select (corpo->'dados'->>'valor_total')::bigint from jkponte_saida where tipo = 'titulo.upsert' and corpo->'dados'->>'ref' = 'jkgestao:tit:' || (select v from pctx where k = 'local') order by criado_em desc limit 1) = 10000,
  'título local leva valor total em centavos');

-- 3) Pagamento local (entrada) sai como pagamento.registrado e o título atualizado como titulo.upsert.
insert into payments (direction, method, amount, paid_at, verified)
  values ('entrada', 'pix', 40, current_date, true);
insert into pctx select 'pay1', id::text from payments where direction = 'entrada' and method = 'pix' and amount = 40
  order by created_at desc limit 1;
insert into payment_allocations (payment_id, receivable_id, amount, principal)
  values ((select v::uuid from pctx where k = 'pay1'), (select v::uuid from pctx where k = 'local'), 40, 40);
update receivables set paid_amount = 40, status = 'parcialmente_pago' where id = (select v::uuid from pctx where k = 'local');
select t_assert((select count(*) from jkponte_saida where tipo = 'pagamento.registrado' and corpo->'dados'->>'valor' = '4000' and corpo->'dados'->>'forma' = 'pix') = 2,
  'pagamento local vira pagamento.registrado para cada peer');

-- 4) Título de outro sistema (DISK CHOPP): cliente casado pelo documento, espelho em 2 parcelas, valor pago 200,00.
select t_assert((select t_ev_res('diskchopp', t_ponte_evt('diskchopp', 'cliente.upsert', 'diskchopp:evt:c1',
  '{"ref":"diskchopp:cli:1","documento":"52998224725","nome":"Cliente Espelho","tipo":"eventual"}'::jsonb))) = 'ok',
  'cliente.upsert de outro sistema é aceito');
select t_assert((select count(*) from jkponte_vinculo where sigla = 'diskchopp' and ref_externa = 'diskchopp:cli:1' and id_local is not null) = 1,
  'cliente casado pelo documento fica vinculado');
select t_assert((select segment from customers where document = '52998224725') = 'evento', 'tipo eventual vira segmento evento');

create temp table pout_antes as select count(*) as n from jkponte_saida;
select t_assert((select t_ev_res('diskchopp', t_ponte_evt('diskchopp', 'titulo.upsert', 'diskchopp:evt:t1',
  jsonb_build_object('ref', 'diskchopp:tit:T1', 'versao', 1, 'cliente_ref', 'diskchopp:cli:1', 'cliente_documento', '52998224725',
    'numero', 'PED-1', 'descricao', 'Pedido 1', 'emissao', '2026-12-22', 'valor_total', 60000, 'valor_pago', 20000, 'valor_aberto', 40000,
    'situacao', 'parcial', 'forma_prevista', 'boleto',
    'parcelas', jsonb_build_array(
      jsonb_build_object('vencimento', '2027-01-21', 'valor', 30000, 'forma', 'boleto', 'boleto_codigo', 'B1', 'linha_digitavel', null),
      jsonb_build_object('vencimento', '2027-02-20', 'valor', 30000, 'forma', 'boleto', 'boleto_codigo', 'B2', 'linha_digitavel', null)))))) = 'ok',
  'titulo.upsert de outro sistema é aplicado');
select t_assert((select count(*) from receivables where ponte_titulo_ref = 'diskchopp:tit:T1') = 2, 'título espelho vira uma parcela por item do contrato');
select t_assert((select paid_amount from receivables where ponte_titulo_ref = 'diskchopp:tit:T1' and ponte_parcela = 0) = 200
  and (select paid_amount from receivables where ponte_titulo_ref = 'diskchopp:tit:T1' and ponte_parcela = 1) = 0,
  'valor pago é distribuído pelas parcelas em ordem');
select t_assert((select status from receivables where ponte_titulo_ref = 'diskchopp:tit:T1' and ponte_parcela = 0) = 'parcialmente_pago', 'parcela paga parcialmente tem status correto');
select t_assert((select count(*) from jkponte_saida) = (select n from pout_antes), 'título espelho não ecoa evento de volta (sem eco)');

-- 5) Evento repetido não processa de novo.
select t_assert((select t_ev_msg('diskchopp', t_ponte_evt('diskchopp', 'titulo.upsert', 'diskchopp:evt:t1',
  '{}'::jsonb))) = 'já processado', 'evento repetido responde já processado');

-- 6) Versão antiga é ignorada; versão nova atualiza.
select t_assert((select t_ev_res('diskchopp', t_ponte_evt('diskchopp', 'titulo.upsert', 'diskchopp:evt:t0',
  jsonb_build_object('ref', 'diskchopp:tit:T1', 'versao', 1, 'cliente_ref', 'diskchopp:cli:1', 'valor_total', 60000, 'valor_pago', 0,
    'parcelas', jsonb_build_array(jsonb_build_object('vencimento', '2027-01-21', 'valor', 60000)))))) = 'ignorado',
  'título com versão antiga é ignorado');
select t_assert((select t_ev_res('diskchopp', t_ponte_evt('diskchopp', 'titulo.upsert', 'diskchopp:evt:t2',
  jsonb_build_object('ref', 'diskchopp:tit:T1', 'versao', 2, 'cliente_ref', 'diskchopp:cli:1', 'valor_total', 60000, 'valor_pago', 30000,
    'parcelas', jsonb_build_array(
      jsonb_build_object('vencimento', '2027-01-21', 'valor', 30000),
      jsonb_build_object('vencimento', '2027-02-20', 'valor', 30000)))))) = 'ok',
  'título com versão nova é aplicado');
select t_assert((select status from receivables where ponte_titulo_ref = 'diskchopp:tit:T1' and ponte_parcela = 0) = 'pago', 'nova versão quita a primeira parcela');

-- 7) Pagamento de outro sistema num título nosso: baixa, jkponte_pagamento com idempotência e resposta do dono.
create temp table pout_pag as select count(*) as n from jkponte_saida;
select t_assert((select t_ev_res('multiempresas', t_ponte_evt('multiempresas', 'pagamento.registrado', 'multiempresas:evt:p1',
  jsonb_build_object('ref', 'multiempresas:pag:P1', 'titulo_ref', 'jkgestao:tit:' || (select v from pctx where k = 'local'),
    'valor', 2000, 'data', current_date, 'forma', 'pix')))) = 'ok', 'pagamento de outro sistema é lançado no título local');
select t_assert((select paid_amount from receivables where id = (select v::uuid from pctx where k = 'local')) = 60,
  'pagamento recebido baixa o título local');
select t_assert((select count(*) from payments where idempotency_key = 'ponte:multiempresas:pag:P1') = 1, 'pagamento recebido fica com chave de idempotência');
select t_assert((select (corpo->'dados'->>'valor_pago')::bigint from jkponte_saida where tipo = 'titulo.upsert' and corpo->'dados'->>'ref' = 'jkgestao:tit:' || (select v from pctx where k = 'local') order by criado_em desc limit 1) = 6000,
  'dono responde com titulo.upsert atualizado após o pagamento');
select t_assert((select count(*) from jkponte_saida where tipo = 'pagamento.registrado' and corpo->'dados'->>'ref' = 'multiempresas:pag:P1') = 0,
  'pagamento recebido não ecoa de volta');

-- 8) Pagamento num título espelho de outro dono é ignorado (não se aplica aqui).
select t_assert((select t_ev_res('multiempresas', t_ponte_evt('multiempresas', 'pagamento.registrado', 'multiempresas:evt:p2',
  jsonb_build_object('ref', 'multiempresas:pag:P2', 'titulo_ref', 'diskchopp:tit:T1', 'valor', 1000, 'data', current_date, 'forma', 'pix')))) = 'ignorado',
  'pagamento em título de outro dono é ignorado');

-- 9) Pagamento recebido não pode ser estornado localmente; só pelo sistema que registrou.
do $$ begin
  begin
    update payments set reversed_at = now() where idempotency_key = 'ponte:multiempresas:pag:P1';
    perform t_assert(false, 'pagamento de outro sistema não pode ser estornado aqui');
  exception when others then
    perform t_assert(sqlerrm like 'Pagamento recebido de outro sistema%', 'pagamento de outro sistema não pode ser estornado aqui');
  end;
end $$;

-- 10) Estorno pelo sistema que registrou: volta o saldo e o dono responde.
select t_assert((select t_ev_res('multiempresas', t_ponte_evt('multiempresas', 'pagamento.estornado', 'multiempresas:evt:e1',
  jsonb_build_object('ref', 'multiempresas:pag:P1', 'titulo_ref', 'jkgestao:tit:' || (select v from pctx where k = 'local'),
    'motivo', 'Lançado por engano', 'estornado_em', '2026-12-28T13:00:00Z')))) = 'ok', 'estorno pelo sistema que registrou é aplicado');
select t_assert((select paid_amount from receivables where id = (select v::uuid from pctx where k = 'local')) = 40, 'estorno devolve o saldo ao título');
select t_assert((select reversed_at is not null from payments where idempotency_key = 'ponte:multiempresas:pag:P1'), 'pagamento fica estornado (sem apagar histórico)');

-- 11) Cliente sem documento vai para a lista manual; título dele dá erro sem loop e aparece no log.
select t_assert((select t_ev_res('multiempresas', t_ponte_evt('multiempresas', 'cliente.upsert', 'multiempresas:evt:c9',
  '{"ref":"multiempresas:cli:9","documento":null,"nome":"Sem Documento"}'::jsonb))) = 'ok', 'cliente sem documento é aceito');
select t_assert((select count(*) from jkponte_vinculo where sigla = 'multiempresas' and ref_externa = 'multiempresas:cli:9' and id_local is null) = 1,
  'cliente sem documento fica na lista de vínculo manual');
select t_assert((select t_ev_res('multiempresas', t_ponte_evt('multiempresas', 'titulo.upsert', 'multiempresas:evt:t9',
  jsonb_build_object('ref', 'multiempresas:tit:9', 'versao', 1, 'cliente_ref', 'multiempresas:cli:9', 'valor_total', 1000, 'valor_pago', 0,
    'parcelas', jsonb_build_array(jsonb_build_object('vencimento', '2027-01-21', 'valor', 1000)))))) = 'erro',
  'título de cliente sem vínculo responde erro');
select t_assert((select count(*) from jkponte_log where sigla = 'multiempresas' and nivel = 'erro' and referencia = 'multiempresas:evt:t9') = 1,
  'erro fica registrado no log da ponte');
-- Admin vincula o cliente (simulado como dono do banco) e o título é reenviado pelo peer.
update jkponte_vinculo set id_local = (select id from customers where document = '33000167000101')
 where sigla = 'multiempresas' and ref_externa = 'multiempresas:cli:9';
select t_assert((select t_ev_res('multiempresas', t_ponte_evt('multiempresas', 'titulo.upsert', 'multiempresas:evt:t10',
  jsonb_build_object('ref', 'multiempresas:tit:9', 'versao', 1, 'cliente_ref', 'multiempresas:cli:9', 'valor_total', 1000, 'valor_pago', 0,
    'parcelas', jsonb_build_array(jsonb_build_object('vencimento', '2027-01-21', 'valor', 1000)))))) = 'ok',
  'após vínculo manual, o título é aceito no reenvio');

-- 12) Cancelamento: o dono cancela o próprio título e o espelho fica cancelado.
select t_assert((select t_ev_res('diskchopp', t_ponte_evt('diskchopp', 'titulo.cancelado', 'diskchopp:evt:x1',
  '{"ref":"diskchopp:tit:T1","versao":3,"motivo":"Pedido cancelado","cancelado_em":"2026-12-28T14:00:00Z"}'::jsonb))) = 'ok', 'dono cancela título espelhado');
select t_assert((select count(*) from receivables where ponte_titulo_ref = 'diskchopp:tit:T1' and status = 'cancelado') = 2, 'cancelamento do dono cancela todas as parcelas espelhadas');
select t_assert((select t_ev_res('multiempresas', t_ponte_evt('multiempresas', 'titulo.cancelado', 'multiempresas:evt:x2',
  '{"ref":"jkgestao:tit:00000000-0000-0000-0000-000000000000","versao":9}'::jsonb))) = 'ignorado', 'cancelamento de título desconhecido é ignorado');
-- Cancelar a venda avulsa local publica titulo.cancelado.
update receivables set status = 'cancelado' where id = (select v::uuid from pctx where k = 'local');
select t_assert((select count(*) from jkponte_saida where tipo = 'titulo.cancelado' and corpo->'dados'->>'ref' = 'jkgestao:tit:' || (select v from pctx where k = 'local')) = 2,
  'cancelar o título local publica titulo.cancelado para os peers');

-- 13) Envio: sucesso, erro do destino (não reenvia) e falha de transporte (agenda nova tentativa).
create temp table pend as select id, destino, evento_id from jkponte_saida where status = 'pendente' order by criado_em;
select t_assert((select count(*) from pend) > 3, 'há eventos pendentes para envio');
select t_assert((select jkponte_registrar_envio('diskchopp', jsonb_build_array(jsonb_build_object('id', (select evento_id from pend where destino = 'diskchopp' limit 1), 'resultado', 'ok')),
  array[(select id from pend where destino = 'diskchopp' limit 1)], null)->>'enviados') = '1', 'resposta ok marca como enviado');
select t_assert((select status from jkponte_saida where id = (select id from pend where destino = 'diskchopp' limit 1)) = 'enviado', 'evento enviado sai da fila');
select t_assert((select jkponte_registrar_envio('multiempresas', jsonb_build_array(jsonb_build_object('id', (select evento_id from pend where destino = 'multiempresas' limit 1), 'resultado', 'erro', 'mensagem', 'Dados rejeitados')),
  array[(select id from pend where destino = 'multiempresas' limit 1)], null)) is not null, 'resposta de erro é registrada');
select t_assert((select status from jkponte_saida where id = (select id from pend where destino = 'multiempresas' limit 1)) = 'erro', 'erro do destino não volta para a fila');
select t_assert((select count(*) from jkponte_log where nivel = 'erro' and referencia = (select evento_id from pend where destino = 'multiempresas' limit 1)) = 1,
  'erro do destino aparece no log');
select t_assert((select jkponte_registrar_envio('diskchopp', '[]'::jsonb, array[(select id from pend where destino = 'diskchopp' offset 1 limit 1)], 'HTTP 503')->>'reagendados') = '1',
  'falha de transporte reagenda o evento');
select t_assert((select proxima_tentativa > now() + interval '30 seconds' and proxima_tentativa < now() + interval '90 seconds' and tentativas = 1
  from jkponte_saida where id = (select id from pend where destino = 'diskchopp' offset 1 limit 1)),
  'primeira nova tentativa em cerca de 1 minuto');

-- 14) Títulos para conferência (paginados) e conferência de divergência.
select t_assert((select jsonb_array_length(jkponte_titulos_para(now() - interval '1 day', null, null, 100)->'titulos') >= 1), 'listagem de títulos do JK GESTÃO funciona');
select t_assert((select jkponte_titulos_para(now() - interval '1 day', null, null, 100)->'proximo') = 'null'::jsonb, 'listagem sem próxima página quando cabe no lote');
select t_assert((select jkponte_conferir_local('diskchopp', jsonb_build_object('ref', 'jkgestao:tit:' || (select v from pctx where k = 'local'),
  'valor_total', 10000, 'valor_pago', 1, 'situacao', 'aberto'))->>'mensagem') = 'divergência registrada', 'conferência registra divergência de valores');
select t_assert((select count(*) from jkponte_log where nivel = 'divergencia') >= 1, 'divergência fica no log');

-- 15) Evento recebido com origem trocada ou de peer inativo é recusado.
do $$ begin
  begin
    perform jkponte_aplicar_evento('diskchopp', t_ponte_evt('multiempresas', 'cliente.upsert', 'x', '{}'::jsonb));
    perform t_assert(false, 'origem do evento deve bater com o remetente');
  exception when others then
    perform t_assert(sqlerrm = 'PONTE: evento inválido', 'origem do evento deve bater com o remetente');
  end;
end $$;

-- 16) Título cancelado chegando como titulo.upsert sem parcelas não cria parcela de valor zero.
select t_assert((select t_ev_res('diskchopp', t_ponte_evt('diskchopp', 'titulo.upsert', 'diskchopp:evt:x3',
  jsonb_build_object('ref', 'diskchopp:tit:T2', 'versao', 1, 'situacao', 'cancelado', 'cliente_ref', 'diskchopp:cli:1',
    'valor_total', 0, 'valor_pago', 0, 'parcelas', '[]'::jsonb)))) = 'ok', 'cancelado sem parcelas é aceito');
select t_assert((select count(*) from receivables where ponte_titulo_ref = 'diskchopp:tit:T2') = 0, 'cancelado sem parcelas não cria parcela de valor zero');

-- 17) Histórico completo: reenviar não duplica pagamento (ids determinísticos).
select t_assert(jkponte_enviar_historico_interno() > 0, 'histórico completo enfileira o que já existe');
create temp table pag_antes as select count(*) as n from jkponte_saida where tipo = 'pagamento.registrado';
select jkponte_enviar_historico_interno();
select t_assert((select count(*) from jkponte_saida where tipo = 'pagamento.registrado') = (select n from pag_antes),
  'reenviar o histórico não duplica pagamento.registrado');
select t_assert((select count(*) from jkponte_saida where tipo = 'cliente.upsert' and corpo->'dados'->>'documento' = '33000167000101') = 2,
  'histórico de cliente não duplica evento nos peers');

-- Restaura o estado sem peers ativos para não afetar os demais testes.
update jkponte_conexao set ativo = false;
