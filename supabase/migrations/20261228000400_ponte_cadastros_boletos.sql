-- Ponte financeira: cadastros de clientes vindos do DISK CHOPP, boletos emitidos aqui em títulos do DISK CHOPP
-- e envio automático (o banco "acorda" o servidor assim que algo entra na fila).
-- Contrato: docs/ponte-financeira.md (repositório jkchopp/diskchopp_jk).

-- ---------------------------------------------------------------------------
-- 1) Clientes: o DISK CHOPP é o sistema principal do cadastro.
--    Cliente chega → cria se não existir, atualiza se existir (pela ref).
--    Ponto fixo × evento: aqui o CNPJ/CPF é único; se o DISK CHOPP tem um cadastro de cada tipo para o
--    mesmo documento, os dois apontam para o mesmo cliente daqui, com segmento 'ambos'.
--    Os dados (nome, telefone, endereço) vêm do cadastro de ponto fixo; o de evento só completa o que faltar.
-- ---------------------------------------------------------------------------
alter table public.jkponte_vinculo
  add column if not exists tipo_cliente text check (tipo_cliente in ('ponto_fixo', 'evento')),
  add column if not exists versao bigint,
  add column if not exists ativo boolean not null default true;

create or replace function public.jkponte_tipo_cliente(p text) returns text
language sql immutable as $$
  select case lower(replace(replace(coalesce(p, ''), ' ', '_'), '-', '_'))
    when 'ponto_fixo' then 'ponto_fixo' when 'fixo' then 'ponto_fixo'
    when 'evento' then 'evento' when 'eventual' then 'evento'
  end
$$;

create or replace function public.jkponte_aplicar_cliente(p_origem text, d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_ref text := d->>'ref';
  v_doc text := nullif(regexp_replace(coalesce(d->>'documento', ''), '\D', '', 'g'), '');
  v_tipo text := public.jkponte_tipo_cliente(d->>'tipo');
  v_versao bigint := nullif(d->>'versao', '')::bigint;
  v_ativo boolean := coalesce((d->>'ativo')::boolean, true);
  v_nome text := coalesce(nullif(trim(d->>'nome'), ''), nullif(trim(d->>'nome_fantasia'), ''), 'Cliente ' || p_origem);
  v_fant text := nullif(trim(d->>'nome_fantasia'), '');
  v_tel text := nullif(regexp_replace(coalesce(d->>'telefone', ''), '\D', '', 'g'), '');
  v_email text := nullif(trim(d->>'email'), '');
  e jsonb := coalesce(d->'endereco', '{}'::jsonb);
  v_uf text := upper(nullif(trim(e->>'uf'), ''));
  v_cont text := nullif(trim(d->'contatos'->0->>'nome'), '');
  vin jkponte_vinculo; v_cust uuid; v_principal boolean; v_tipos text[]; v_seg text; v_algum_ativo boolean;
begin
  if v_ref is null then raise exception 'PONTE: cliente sem referência' using errcode = '22023'; end if;
  if v_doc is not null and length(v_doc) not in (11, 14) then v_doc := null; end if;
  if v_uf is not null and length(v_uf) <> 2 then v_uf := null; end if;

  select * into vin from jkponte_vinculo where sigla = p_origem and tipo = 'cliente' and ref_externa = v_ref;

  -- Outros sistemas (não principais): só liga/cria pelo documento, sem sobrescrever o cadastro daqui.
  if p_origem <> 'diskchopp' then
    if vin.id_local is not null then return jsonb_build_object('resultado', 'ok', 'mensagem', 'cliente já vinculado'); end if;
    if v_doc is null then
      insert into jkponte_vinculo (sigla, tipo, ref_externa, documento, tipo_cliente) values (p_origem, 'cliente', v_ref, null, v_tipo)
      on conflict (sigla, tipo, ref_externa) do nothing;
      return jsonb_build_object('resultado', 'ok', 'mensagem', 'cliente sem documento: aguarda vínculo manual');
    end if;
    select id into v_cust from customers where document = v_doc;
    if v_cust is null then
      insert into customers (person_type, name, trade_name, document, phone, email, segment, status)
      values (case when length(v_doc) = 11 then 'PF' else 'PJ' end, v_nome, v_fant, v_doc, v_tel, v_email, coalesce(v_tipo, 'ponto_fixo'), 'ativo')
      returning id into v_cust;
    end if;
    insert into jkponte_vinculo (sigla, tipo, ref_externa, id_local, documento, tipo_cliente) values (p_origem, 'cliente', v_ref, v_cust, v_doc, v_tipo)
    on conflict (sigla, tipo, ref_externa) do update set id_local = excluded.id_local, documento = excluded.documento, tipo_cliente = excluded.tipo_cliente;
    return jsonb_build_object('resultado', 'ok', 'mensagem', 'cliente vinculado');
  end if;

  -- DISK CHOPP (principal).
  if vin.id is not null and v_versao is not null and vin.versao is not null and vin.versao >= v_versao then
    return jsonb_build_object('resultado', 'ignorado', 'mensagem', 'versão antiga');
  end if;
  v_cust := vin.id_local;
  if v_cust is null and v_doc is not null then
    select id into v_cust from customers where document = v_doc;
  end if;

  if v_cust is null then
    insert into customers (person_type, name, trade_name, document, phone, whatsapp, email, segment, status,
                           cep, street, number, complement, district, city, state, manager_name, origin)
    values (case when v_doc is not null and length(v_doc) = 11 then 'PF' else 'PJ' end, v_nome, v_fant, v_doc, v_tel, v_tel, v_email,
            coalesce(v_tipo, 'ponto_fixo'), case when v_ativo then 'ativo' else 'inativo' end,
            nullif(regexp_replace(coalesce(e->>'cep', ''), '\D', '', 'g'), ''), nullif(e->>'logradouro', ''), nullif(e->>'numero', ''),
            nullif(e->>'complemento', ''), nullif(e->>'bairro', ''), nullif(e->>'cidade', ''), v_uf, v_cont, 'DISK CHOPP')
    returning id into v_cust;
  else
    -- Quem manda nos dados: o cadastro de ponto fixo. O de evento só completa o que estiver vazio,
    -- a não ser que seja o único cadastro do DISK CHOPP ligado a este cliente.
    v_principal := v_tipo is distinct from 'evento' or not exists (
      select 1 from jkponte_vinculo x where x.sigla = 'diskchopp' and x.tipo = 'cliente' and x.id_local = v_cust
        and x.ref_externa <> v_ref and x.tipo_cliente = 'ponto_fixo' and x.ativo);
    if v_principal then
      update customers set name = v_nome, trade_name = coalesce(v_fant, trade_name),
             phone = coalesce(v_tel, phone), whatsapp = coalesce(whatsapp, v_tel), email = coalesce(v_email, email),
             cep = coalesce(nullif(regexp_replace(coalesce(e->>'cep', ''), '\D', '', 'g'), ''), cep),
             street = coalesce(nullif(e->>'logradouro', ''), street), number = coalesce(nullif(e->>'numero', ''), number),
             complement = coalesce(nullif(e->>'complemento', ''), complement), district = coalesce(nullif(e->>'bairro', ''), district),
             city = coalesce(nullif(e->>'cidade', ''), city), state = coalesce(v_uf, state),
             manager_name = coalesce(manager_name, v_cont)
       where id = v_cust;
    else
      update customers set trade_name = coalesce(trade_name, v_fant), phone = coalesce(phone, v_tel), whatsapp = coalesce(whatsapp, v_tel),
             email = coalesce(email, v_email), city = coalesce(city, nullif(e->>'cidade', '')), state = coalesce(state, v_uf)
       where id = v_cust;
    end if;
    -- Documento que faltava aqui (e não está em outro cliente).
    if v_doc is not null then
      update customers set document = v_doc, person_type = case when length(v_doc) = 11 then 'PF' else 'PJ' end
       where id = v_cust and document is null and not exists (select 1 from customers c2 where c2.document = v_doc);
    end if;
  end if;

  insert into jkponte_vinculo (sigla, tipo, ref_externa, id_local, documento, tipo_cliente, versao, ativo)
  values ('diskchopp', 'cliente', v_ref, v_cust, v_doc, v_tipo, v_versao, v_ativo)
  on conflict (sigla, tipo, ref_externa) do update set id_local = excluded.id_local, documento = excluded.documento,
    tipo_cliente = coalesce(excluded.tipo_cliente, jkponte_vinculo.tipo_cliente), versao = excluded.versao, ativo = excluded.ativo;

  -- Segmento e situação a partir de TODOS os cadastros do DISK CHOPP ligados a este cliente.
  select array_agg(distinct x.tipo_cliente) filter (where x.tipo_cliente is not null and x.ativo), bool_or(x.ativo)
    into v_tipos, v_algum_ativo
    from jkponte_vinculo x where x.sigla = 'diskchopp' and x.tipo = 'cliente' and x.id_local = v_cust;
  v_seg := case when v_tipos @> array['ponto_fixo', 'evento'] then 'ambos'
                when v_tipos = array['evento'] then 'evento'
                when v_tipos = array['ponto_fixo'] then 'ponto_fixo' end;
  update customers set segment = coalesce(v_seg, segment),
         status = case when status = 'arquivado' then status when v_algum_ativo then 'ativo' else 'inativo' end
   where id = v_cust;
  return jsonb_build_object('resultado', 'ok', 'mensagem', case when vin.id is null then 'cliente criado ou vinculado' else 'cliente atualizado' end);
end $$;

-- ---------------------------------------------------------------------------
-- 2) Boletos: boleto emitido aqui numa parcela que é espelho de título de outro sistema (ex.: pedido do DISK CHOPP)
--    vai para o dono do título como boleto.upsert (linha digitável, vencimento, valor, situação).
-- ---------------------------------------------------------------------------

-- Enfileira só para um destino (se ativo). Id determinístico: o mesmo conteúdo não é reenviado.
create or replace function public.jkponte_enfileirar_para(p_destino text, p_tipo text, p_dados jsonb, p_evento text) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into jkponte_saida (evento_id, destino, tipo, corpo)
  select p_evento, c.sigla, p_tipo, jsonb_build_object(
      'id', p_evento, 'tipo', p_tipo, 'origem', 'jkgestao',
      'ocorrido_em', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), 'dados', p_dados)
    from jkponte_conexao c where c.sigla = p_destino and c.ativo
  on conflict (evento_id, destino) do nothing;
end $$;

create or replace function public.jkponte_emitir_boleto(p_boleto uuid) returns void
language plpgsql security definer set search_path = public as $$
declare b boletos; r receivables; v jsonb;
begin
  select * into b from boletos where id = p_boleto;
  if not found then return; end if;
  select * into r from receivables where id = b.receivable_id;
  if not found or r.ponte_origem is null or r.ponte_titulo_ref is null then return; end if;
  v := jsonb_build_object(
    'ref', 'jkgestao:bol:' || b.id::text,
    'titulo_ref', r.ponte_titulo_ref,
    'parcela', r.ponte_parcela,
    'numero_documento', b.document_number,
    'nosso_numero', b.our_number,
    'banco', b.bank_code,
    'linha_digitavel', b.digitable_line,
    'codigo_barras', b.barcode,
    'emissao', b.issue_date,
    'vencimento', b.due_date,
    'valor', round(b.original_amount * 100)::bigint,
    'situacao', case b.status when 'registrado' then 'emitido' when 'liquidado' then 'pago' else b.status end);
  perform public.jkponte_enfileirar_para(r.ponte_origem, 'boleto.upsert',
    v || jsonb_build_object('atualizado_em', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')),
    'jkgestao:evt:bol:' || b.id::text || ':' || md5(v::text));
end $$;

create or replace function public.jkponte_on_boleto() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.jkponte_emitir_boleto(NEW.id);
  return null;
end $$;
drop trigger if exists trg_jkponte_boleto on public.boletos;
create trigger trg_jkponte_boleto after insert or update on public.boletos
  for each row execute function public.jkponte_on_boleto();

-- Parcela espelho paga pelo dono: o boleto daqui também fica liquidado (e o dono recebe a situação nova).
create or replace function public.jkponte_on_espelho_pago() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if NEW.ponte_origem is not null and NEW.status = 'pago' and OLD.status is distinct from 'pago' then
    update boletos set status = 'liquidado' where receivable_id = NEW.id and status = 'registrado';
  elsif NEW.ponte_origem is not null and NEW.status = 'cancelado' and OLD.status is distinct from 'cancelado' then
    update boletos set status = 'cancelado' where receivable_id = NEW.id and status = 'registrado';
  end if;
  return null;
end $$;
drop trigger if exists trg_jkponte_espelho_pago on public.receivables;
create trigger trg_jkponte_espelho_pago after update of status on public.receivables
  for each row execute function public.jkponte_on_espelho_pago();

-- Histórico completo também leva os boletos dos títulos de outros sistemas.
create or replace function public.jkponte_enviar_historico_interno() returns int
language plpgsql security definer set search_path = public as $$
declare c customers; k uuid; a record; b record; n int := 0;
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
  for b in select bo.id from boletos bo join receivables r on r.id = bo.receivable_id where r.ponte_origem is not null loop
    perform public.jkponte_emitir_boleto(b.id);
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- 3) Envio na hora: ao entrar algo na fila, o banco chama /api/ponte/acordar (uma vez por transação).
--    Rede de segurança: a cada 2 minutos, se houver evento vencido para nova tentativa, chama de novo.
--    O segredo é gerado aqui e só o servidor (service_role) lê; o endereço vem da tela da ponte.
-- ---------------------------------------------------------------------------
create table if not exists public.jkponte_config (
  id int primary key default 1 check (id = 1),
  url_local text,                                        -- endereço deste sistema (ex.: https://gestaojk.vercel.app)
  ultimo_acordar_em timestamptz,
  atualizado_em timestamptz not null default now()
);
insert into public.jkponte_config (id) values (1) on conflict (id) do nothing;
alter table public.jkponte_config enable row level security;
drop policy if exists p_select on public.jkponte_config;
create policy p_select on public.jkponte_config for select to authenticated using (public.has_perm('admin', 'view'));
revoke all on public.jkponte_config from anon, authenticated;
grant select on public.jkponte_config to authenticated;

insert into public.integrations (provider, name) values ('ponte', 'Ponte financeira') on conflict (provider) do nothing;
insert into public.integration_secrets (provider, data)
values ('ponte', jsonb_build_object('webhook_secret', encode(extensions.gen_random_bytes(24), 'hex')))
on conflict (provider) do nothing;

create or replace function public.jkponte_acordar() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare s text; u text;
begin
  if current_setting('app.jkponte_acordou', true) = 'sim' then return; end if;
  select url_local into u from jkponte_config where id = 1;
  select data->>'webhook_secret' into s from integration_secrets where provider = 'ponte';
  if u is null or s is null then return; end if;
  perform set_config('app.jkponte_acordou', 'sim', true);
  update jkponte_config set ultimo_acordar_em = now() where id = 1;
  perform net.http_post(
    url := u || '/api/ponte/acordar',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-ponte-acordar', s),
    body := '{}'::jsonb,
    timeout_milliseconds := 5000);
exception when others then
  return;  -- nunca impede a gravação; a rotina de 2 em 2 minutos tenta de novo
end $$;

create or replace function public.jkponte_on_saida() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.jkponte_acordar();
  return null;
end $$;
drop trigger if exists trg_jkponte_saida_acordar on public.jkponte_saida;
create trigger trg_jkponte_saida_acordar after insert on public.jkponte_saida
  for each statement execute function public.jkponte_on_saida();

create or replace function public.jkponte_acordar_pendentes() returns void
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from jkponte_saida s join jkponte_conexao c on c.sigla = s.destino and c.ativo
             where s.status = 'pendente' and s.proxima_tentativa <= now()) then
    perform public.jkponte_acordar();
  end if;
end $$;

-- Endereço deste sistema, gravado pela tela da ponte (o navegador do administrador informa onde o sistema está).
create or replace function public.jkponte_definir_url(p_url text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform require_perm('admin', 'edit');
  if p_url !~ '^https://[a-z0-9.-]+(:[0-9]+)?$' then
    raise exception 'Endereço inválido (use https://...)' using errcode = '22023';
  end if;
  update jkponte_config set url_local = p_url, atualizado_em = now() where id = 1;
end $$;

do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    begin
      create extension if not exists pg_cron;
      perform cron.schedule('jk-ponte-envio', '*/2 * * * *', 'select public.jkponte_acordar_pendentes()');
    exception when others then raise notice 'pg_cron indisponível: %', sqlerrm;
    end;
  end if;
end $$;

-- Permissões.
revoke all on function public.jkponte_tipo_cliente(text), public.jkponte_enfileirar_para(text, text, jsonb, text),
  public.jkponte_emitir_boleto(uuid), public.jkponte_on_boleto(), public.jkponte_on_espelho_pago(),
  public.jkponte_acordar(), public.jkponte_on_saida(), public.jkponte_acordar_pendentes(),
  public.jkponte_aplicar_cliente(text, jsonb), public.jkponte_enviar_historico_interno()
  from public, anon, authenticated;
revoke all on function public.jkponte_definir_url(text) from public, anon;
grant execute on function public.jkponte_definir_url(text) to authenticated;
