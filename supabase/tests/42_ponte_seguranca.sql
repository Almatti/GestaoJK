-- Ponte: permissões após revisão de segurança (anon sem acesso; gatilho e tabelas internas fechados).
\set QUIET on

select t_assert(not has_function_privilege('anon', 'public.jkponte_on_verificacao()', 'EXECUTE'), 'anon não executa função de gatilho da ponte');
select t_assert(not has_function_privilege('authenticated', 'public.jkponte_on_verificacao()', 'EXECUTE'), 'usuário logado não executa função de gatilho da ponte');
select t_assert(not has_table_privilege('anon', 'public.jkponte_saida', 'SELECT'), 'anon não lê a fila da ponte');
select t_assert(not has_table_privilege('anon', 'public.jkponte_config', 'SELECT'), 'anon não lê a configuração da ponte');
select t_assert(not has_table_privilege('authenticated', 'public.jkponte_titulo', 'SELECT'), 'usuário logado não lê títulos da ponte direto');
select t_assert(not has_table_privilege('authenticated', 'public.jkponte_entrada', 'SELECT'), 'usuário logado não lê entradas da ponte direto');
select t_assert(has_table_privilege('authenticated', 'public.jkponte_saida', 'SELECT'), 'tela da ponte continua lendo a fila');
select t_assert(exists (select 1 from pg_trigger where tgname = 'trg_jkponte_saida_acordar' or tgname like 'trg_jkponte%'), 'gatilhos da ponte continuam existindo');
select t_assert((select coalesce(array_to_string(proconfig, ','), '') from pg_proc where proname = 'jkponte_forma') like '%search_path=public%', 'jkponte_forma com search_path fixo');
select t_assert((select coalesce(array_to_string(proconfig, ','), '') from pg_proc where proname = 'jkponte_tipo_cliente') like '%search_path=public%', 'jkponte_tipo_cliente com search_path fixo');
