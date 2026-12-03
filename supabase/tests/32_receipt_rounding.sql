-- Regressão: pagamento do saldo com diferença de arredondamento deve quitar o título e o boleto.
\set QUIET on
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
create temp table rc as select (select id from customers where document = '88999000000198') as cust;
create temp table rb as select create_boleto((select cust from rc), null,
  '{"document_number":"930","issue_date":"2099-01-01","due_date":"2099-01-10","original_amount":"302.99"}'::jsonb, 'Arredondamento') r;
select register_receipt((select (r->>'receivable_id')::uuid from rb), 316.929999999, 'pix', date '2099-01-10', null, null, true, null, 'arred-1', 1.82, 12.12);
select t_assert((select status = 'pago' and paid_amount = 302.99 from receivables where id = (select (r->>'receivable_id')::uuid from rb)), 'saldo quitado com diferença de centavos fica pago');
select t_assert((select status = 'liquidado' from boletos where id = (select (r->>'boleto_id')::uuid from rb)), 'boleto liquidado quando o título é quitado');
