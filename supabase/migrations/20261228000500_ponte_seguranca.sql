-- Ponte: ajustes de segurança apontados pelo Security Advisor.
-- Não altera migrations anteriores (já aplicadas); corrige por cima.

-- 1) Função de gatilho não é chamável pela API (anon/authenticated). O gatilho continua funcionando.
revoke all on function public.jkponte_on_verificacao() from public, anon, authenticated;

-- 2) Funções auxiliares com search_path fixo.
alter function public.jkponte_intervalo(int) set search_path = public;
alter function public.jkponte_forma(text) set search_path = public;
alter function public.jkponte_payload_cliente(customers) set search_path = public;
alter function public.jkponte_tipo_cliente(text) set search_path = public;

-- 3) Visitantes anônimos não leem nenhuma tabela da ponte.
revoke all on public.jkponte_conexao, public.jkponte_titulo, public.jkponte_saida,
  public.jkponte_entrada, public.jkponte_vinculo, public.jkponte_log, public.jkponte_config from anon;

-- 4) Usuários logados não leem título e entrada diretamente (a tela usa só as colunas de saída, vínculo, log e configuração).
revoke all on public.jkponte_titulo, public.jkponte_entrada from authenticated;
