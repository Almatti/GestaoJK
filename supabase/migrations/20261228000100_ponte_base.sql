-- Ponte financeira (contrato v1, docs/ponte-financeira.md do repositório jkchopp/diskchopp_jk).
-- Tabelas, colunas de controle e permissões. Os peers começam DESATIVADOS: nada é enfileirado
-- até a conexão ser configurada (variáveis PONTE_SEGREDO_* / PONTE_URL_* e ativação na tela).

-- Colunas nos títulos (receivables) para saber de quem é o título e de qual título/parcela ele é espelho.
alter table public.receivables
  add column if not exists ponte_origem text,            -- sigla do dono quando o título veio de outro sistema
  add column if not exists ponte_titulo_ref text,        -- ref do título no contrato (ex.: diskchopp:tit:<uuid>)
  add column if not exists ponte_parcela int,            -- índice da parcela dentro do título (0..n-1)
  add column if not exists ponte_boleto_codigo text,
  add column if not exists ponte_linha_digitavel text;
create unique index if not exists ux_receivable_ponte_parcela
  on public.receivables (ponte_titulo_ref, ponte_parcela) where ponte_titulo_ref is not null;

-- Situação de cada sistema conectado (também guarda o cursor da conferência diária).
create table if not exists public.jkponte_conexao (
  sigla text primary key check (sigla in ('diskchopp', 'multiempresas')),
  nome text not null,
  ativo boolean not null default false,                  -- só ativos recebem eventos enfileirados
  configurado boolean not null default false,            -- o servidor confirma que as variáveis existem
  ultimo_envio_ok_em timestamptz,
  ultimo_erro_em timestamptz,
  ultimo_erro text,
  ultima_conferencia_em timestamptz,
  cursor_conferencia timestamptz,
  atualizado_em timestamptz not null default now()
);
insert into public.jkponte_conexao (sigla, nome) values
  ('diskchopp', 'DISK CHOPP'),
  ('multiempresas', 'Gestão Multi Empresas')
on conflict (sigla) do nothing;

-- Versão de cada título (local ou espelho de outro sistema). Garante que versão antiga não sobrescreve nova.
create table if not exists public.jkponte_titulo (
  ref text primary key,
  origem text not null,                                  -- 'jkgestao' (dono local) ou sigla do dono externo
  versao int not null default 0,
  chave_local uuid,                                      -- pedido, OS ou título avulso local
  atualizado_em timestamptz not null default now()
);
create index if not exists ix_jkponte_titulo_atualizado on public.jkponte_titulo (atualizado_em, ref);

-- Caixa de saída: o evento é gravado na mesma transação da mudança e enviado depois, com novas tentativas.
create table if not exists public.jkponte_saida (
  id uuid primary key default gen_random_uuid(),
  evento_id text not null,
  destino text not null references public.jkponte_conexao(sigla),
  tipo text not null,
  corpo jsonb not null,
  status text not null default 'pendente' check (status in ('pendente', 'enviado', 'erro', 'ignorado')),
  tentativas int not null default 0,
  proxima_tentativa timestamptz not null default now(),
  resultado_mensagem text,
  criado_em timestamptz not null default now(),
  enviado_em timestamptz,
  unique (evento_id, destino)
);
create index if not exists ix_jkponte_saida_fila on public.jkponte_saida (status, proxima_tentativa);

-- Caixa de entrada: o id do evento é a chave; evento repetido não é processado de novo.
create table if not exists public.jkponte_entrada (
  id text primary key,
  origem text not null,
  tipo text not null,
  resultado text not null check (resultado in ('ok', 'ignorado', 'erro')),
  mensagem text,
  recebido_em timestamptz not null default now()
);

-- Vínculo de clientes com os ids de outros sistemas. Sem documento, id_local fica vazio (lista manual).
create table if not exists public.jkponte_vinculo (
  id uuid primary key default gen_random_uuid(),
  sigla text not null references public.jkponte_conexao(sigla),
  tipo text not null default 'cliente' check (tipo = 'cliente'),
  ref_externa text not null,
  id_local uuid references public.customers(id),
  documento text,
  criado_em timestamptz not null default now(),
  unique (sigla, tipo, ref_externa)
);
select public.attach_audit('public.jkponte_vinculo');

-- Registro de eventos com erro e divergências. Só ids, tipo e mensagem curta: nunca nome, documento ou valores de cliente.
create table if not exists public.jkponte_log (
  id bigint generated always as identity primary key,
  criado_em timestamptz not null default now(),
  sigla text not null,
  nivel text not null check (nivel in ('info', 'erro', 'divergencia')),
  tipo text,
  referencia text,
  mensagem text not null
);
create index if not exists ix_jkponte_log_data on public.jkponte_log (criado_em desc);

-- RLS: só quem tem 'admin' (view) lê; a escrita acontece por funções SQL e pelo servidor (service_role).
alter table public.jkponte_conexao enable row level security;
alter table public.jkponte_titulo enable row level security;
alter table public.jkponte_saida enable row level security;
alter table public.jkponte_entrada enable row level security;
alter table public.jkponte_vinculo enable row level security;
alter table public.jkponte_log enable row level security;

do $$
declare t text;
begin
  foreach t in array array['jkponte_conexao', 'jkponte_titulo', 'jkponte_saida', 'jkponte_entrada', 'jkponte_vinculo', 'jkponte_log'] loop
    execute format('drop policy if exists p_select on public.%I', t);
    execute format('create policy p_select on public.%I for select to authenticated using (public.has_perm(''admin'', ''view''))', t);
  end loop;
end $$;

revoke all on public.jkponte_conexao, public.jkponte_titulo, public.jkponte_saida, public.jkponte_entrada, public.jkponte_vinculo, public.jkponte_log
  from anon, authenticated;
grant select on public.jkponte_conexao, public.jkponte_titulo, public.jkponte_saida, public.jkponte_entrada, public.jkponte_vinculo, public.jkponte_log
  to authenticated;
