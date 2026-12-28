-- Ponte: clientes do DISK CHOPP (principal), ponto fixo × evento, boletos emitidos aqui e envio automático.
\set QUIET on
-- Simula o pg_net: cada chamada de net.http_post vira uma linha em net.chamadas (sem rede de verdade).
create schema if not exists net;
create table if not exists net.chamadas(id bigserial primary key, url text, headers jsonb, body jsonb);
create or replace function net.http_post(url text, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb,
  headers jsonb default '{}'::jsonb, timeout_milliseconds int default 2000) returns bigint
language sql as $$ insert into net.chamadas(url, headers, body) values (url, headers, body) returning id $$;
update jkponte_conexao set ativo = true;
create temp table c41(k text primary key, v text);

create or replace function public.t41_evt(p_tipo text, p_id text, p_dados jsonb) returns jsonb
language sql as $$
  select jkponte_aplicar_evento('diskchopp', jsonb_build_object('id', p_id, 'tipo', p_tipo, 'origem', 'diskchopp',
    'ocorrido_em', '2026-12-28T12:00:00Z', 'dados', p_dados))
$$;

insert into c41 select 'saida0', count(*)::text from jkponte_saida where tipo = 'cliente.upsert';

-- 1) Cliente novo de ponto fixo no DISK CHOPP é criado aqui, com endereço.
select t_assert((t41_evt('cliente.upsert', 'diskchopp:evt:cli:F:1', jsonb_build_object(
  'ref', 'diskchopp:cli:F', 'versao', 10, 'tipo', 'ponto_fixo', 'documento', '11222333000181',
  'nome', 'Bar Ficticio Ltda', 'nome_fantasia', 'Bar Ficticio', 'telefone', '(11) 99999-0000', 'ativo', true,
  'endereco', jsonb_build_object('logradouro', 'Rua Teste', 'numero', '10', 'cidade', 'São Paulo', 'uf', 'SP', 'cep', '01001-000'))))->>'resultado' = 'ok',
  'cliente de ponto fixo do DISK CHOPP é aceito');
select t_assert((select segment = 'ponto_fixo' and name = 'Bar Ficticio Ltda' and city = 'São Paulo' and cep = '01001000' and phone = '11999990000'
  from customers where document = '11222333000181'), 'cliente criado aqui com tipo e endereço');

-- 2) Mesmo CNPJ como evento no DISK CHOPP: mesmo cliente aqui, segmento "ambos"; nome continua o do ponto fixo.
select t_assert((t41_evt('cliente.upsert', 'diskchopp:evt:cli:E:1', jsonb_build_object(
  'ref', 'diskchopp:cli:E', 'versao', 11, 'tipo', 'evento', 'documento', '11222333000181', 'nome', 'Nome Do Evento', 'ativo', true)))->>'resultado' = 'ok',
  'cadastro de evento com o mesmo CNPJ é aceito');
select t_assert((select count(*) from customers where document = '11222333000181') = 1, 'um só cliente aqui para o mesmo CNPJ');
select t_assert((select segment from customers where document = '11222333000181') = 'ambos', 'ponto fixo + evento vira "ambos"');
select t_assert((select name from customers where document = '11222333000181') = 'Bar Ficticio Ltda', 'dados do ponto fixo prevalecem');

-- 3) Alteração no DISK CHOPP atualiza aqui; versão antiga é ignorada.
select t41_evt('cliente.upsert', 'diskchopp:evt:cli:F:2', jsonb_build_object(
  'ref', 'diskchopp:cli:F', 'versao', 20, 'tipo', 'ponto_fixo', 'documento', '11222333000181', 'nome', 'Bar Ficticio Ltda', 'telefone', '11988887777', 'ativo', true));
select t_assert((select phone from customers where document = '11222333000181') = '11988887777', 'alteração do DISK CHOPP atualiza o cliente');
select t_assert((t41_evt('cliente.upsert', 'diskchopp:evt:cli:F:0', jsonb_build_object(
  'ref', 'diskchopp:cli:F', 'versao', 5, 'tipo', 'ponto_fixo', 'documento', '11222333000181', 'nome', 'Velho', 'telefone', '1100000000')))->>'resultado' = 'ignorado',
  'versão antiga do cliente é ignorada');

-- 4) Cadastro de evento desativado: volta a ser só ponto fixo.
select t41_evt('cliente.upsert', 'diskchopp:evt:cli:E:2', jsonb_build_object(
  'ref', 'diskchopp:cli:E', 'versao', 30, 'tipo', 'evento', 'documento', '11222333000181', 'nome', 'Nome Do Evento', 'ativo', false));
select t_assert((select segment = 'ponto_fixo' and status = 'ativo' from customers where document = '11222333000181'), 'evento inativo: segmento volta a ponto fixo e o cliente segue ativo');

-- 5) "evento" (nome novo) e "eventual" (antigo) viram evento; sem documento também cria.
select t41_evt('cliente.upsert', 'diskchopp:evt:cli:S:1', '{"ref":"diskchopp:cli:S","versao":1,"tipo":"evento","nome":"Festa Sem Documento","ativo":true}'::jsonb);
select t_assert((select segment from customers c join jkponte_vinculo v on v.id_local = c.id where v.ref_externa = 'diskchopp:cli:S') = 'evento',
  'cliente de evento sem documento é criado como evento');

-- 6) Sem eco: nada disso volta como cliente.upsert.
select t_assert((select count(*) from jkponte_saida where tipo = 'cliente.upsert') = (select v::int from c41 where k = 'saida0'), 'clientes vindos do DISK CHOPP não voltam');

-- 7) Boleto emitido aqui numa parcela de pedido do DISK CHOPP vai para o DISK CHOPP (só para ele).
select t41_evt('titulo.upsert', 'diskchopp:evt:tit:B:1', jsonb_build_object(
  'ref', 'diskchopp:tit:B', 'versao', 1, 'cliente_ref', 'diskchopp:cli:F', 'cliente_documento', '11222333000181',
  'emissao', '2026-12-28', 'valor_total', 45000, 'valor_pago', 0, 'valor_aberto', 45000, 'situacao', 'aberto',
  'parcelas', jsonb_build_array(jsonb_build_object('vencimento', '2027-01-27', 'valor', 45000, 'forma', 'boleto'))));
insert into c41 select 'rec', id::text from receivables where ponte_titulo_ref = 'diskchopp:tit:B';
insert into boletos (receivable_id, our_number, bank_code, digitable_line, barcode, issue_date, due_date, original_amount)
values ((select v::uuid from c41 where k = 'rec'), '000123', '341', '34191.79001 01043.510047 91020.150008 1 10010000045000', '34191100100000450001790010435100479102015000', '2026-12-28', '2027-01-27', 450);
select t_assert((select count(*) from jkponte_saida where tipo = 'boleto.upsert' and destino = 'diskchopp'
  and corpo->'dados'->>'titulo_ref' = 'diskchopp:tit:B' and corpo->'dados'->>'parcela' = '0'
  and corpo->'dados'->>'situacao' = 'emitido' and (corpo->'dados'->>'valor')::bigint = 45000
  and corpo->'dados'->>'linha_digitavel' like '34191%') = 1, 'boleto emitido aqui vira boleto.upsert para o DISK CHOPP');
select t_assert((select count(*) from jkponte_saida where tipo = 'boleto.upsert' and destino = 'multiempresas') = 0, 'boleto vai só para o dono do título');

-- 8) O DISK CHOPP avisa que o pedido foi pago: parcela e boleto daqui ficam pagos, e o DISK CHOPP recebe a situação do boleto.
select t41_evt('titulo.upsert', 'diskchopp:evt:tit:B:2', jsonb_build_object(
  'ref', 'diskchopp:tit:B', 'versao', 2, 'cliente_ref', 'diskchopp:cli:F', 'cliente_documento', '11222333000181',
  'emissao', '2026-12-28', 'valor_total', 45000, 'valor_pago', 45000, 'valor_aberto', 0, 'situacao', 'pago',
  'parcelas', jsonb_build_array(jsonb_build_object('vencimento', '2027-01-27', 'valor', 45000, 'forma', 'boleto'))));
select t_assert((select status from boletos where receivable_id = (select v::uuid from c41 where k = 'rec')) = 'liquidado', 'boleto daqui fica liquidado quando o pedido é pago');
select t_assert((select count(*) from jkponte_saida where tipo = 'boleto.upsert' and corpo->'dados'->>'situacao' = 'pago') = 1, 'DISK CHOPP recebe o boleto como pago');

-- 9) Repetir o mesmo boleto sem mudança não gera novo evento.
create temp table bol_antes as select count(*) as n from jkponte_saida where tipo = 'boleto.upsert';
select jkponte_emitir_boleto((select id from boletos where receivable_id = (select v::uuid from c41 where k = 'rec')));
select t_assert((select count(*) from jkponte_saida where tipo = 'boleto.upsert') = (select n from bol_antes), 'boleto sem mudança não é reenviado');

-- 10) Envio na hora: com o endereço configurado, entrar algo na fila chama /api/ponte/acordar com o segredo do banco.
select t_assert((select data->>'webhook_secret' from integration_secrets where provider = 'ponte') ~ '^[0-9a-f]{48}$', 'segredo do aviso é gerado no banco');
update jkponte_config set url_local = 'https://gestao.teste.invalid' where id = 1;
create temp table net_antes as select count(*) as n from net.chamadas;
select jkponte_enfileirar('cliente.upsert', '{"ref":"jkgestao:cli:teste"}'::jsonb, 'jkgestao:evt:teste-acordar');
select t_assert((select count(*) from net.chamadas) = (select n from net_antes) + 1, 'entrar na fila acorda o servidor uma vez');
select t_assert((select url = 'https://gestao.teste.invalid/api/ponte/acordar' and headers->>'x-ponte-acordar' = (select data->>'webhook_secret' from integration_secrets where provider = 'ponte')
  from net.chamadas order by id desc limit 1), 'aviso vai para /api/ponte/acordar com o segredo');
-- Sem pendência vencida a rotina de 2 em 2 minutos não chama nada.
update jkponte_saida set status = 'enviado' where status = 'pendente';
create temp table net_antes2 as select count(*) as n from net.chamadas;
select jkponte_acordar_pendentes();
select t_assert((select count(*) from net.chamadas) = (select n from net_antes2), 'sem pendência a rotina não chama o servidor');

update jkponte_config set url_local = null where id = 1;
update jkponte_conexao set ativo = false;
