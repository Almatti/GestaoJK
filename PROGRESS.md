# PROGRESS — estado do projeto

_Atualizado em 26/11/2026 · branch `ccr-b5a6f6b1-80wvkw`_

## Uso imediato (sem servidor) — MODO LOCAL
O app publicado abre no **modo local** enquanto o Supabase não estiver configurado (`.env.production` → `VITE_APP_MODE=local`):
começa vazio (sem dados fictícios), guarda tudo no navegador do dispositivo (`localStorage`, chave `jk-local-db-v1`),
tem PIN opcional, lembrete de backup semanal e **backup/restauração por arquivo JSON** (Administração → Backups).
Limitações: dados por navegador (sem sincronização entre aparelhos), sem anexos, sem perfis múltiplos reais,
sem trilha de auditoria e algumas funções avançadas exibem aviso. Ao configurar o Supabase, ele passa a ter prioridade.

## Ponte financeira — IMPLEMENTADA no código, pendente de produção
- Estado do banco de produção (vqklluhzbxngsjpopzxw): migrations 000100 a 000400 aplicadas com as conexões desligadas (`conexoes_ativas = 0`).
- Pendente: aplicar `20261228000500_ponte_seguranca.sql` em produção e rodar o Security Advisor de novo.
- Pendente: backup confirmado, contagem das tabelas do Multi, promoção do deploy, configuração de `PONTE_URL/SEGREDO_MULTIEMPRESAS`.
- Contrato: `docs/ponte-financeira.md` (repositório `jkchopp/diskchopp_jk`), versão v1 com os eventos `produto.upsert` e `boleto.upsert`.
- Escopo: clientes, títulos (com parcelas, boleto, pago/aberto), pagamentos, estornos e boletos. Pedidos, itens e estoque ficam de fora.
- 28/12/2026 (migration `20261228000400_ponte_cadastros_boletos`, teste `41_ponte_cadastros_boletos.sql`):
  - DISK CHOPP é o sistema principal do cliente: cria e ATUALIZA aqui (por versão). `tipo` ponto_fixo/evento (aceita "eventual").
    Mesmo CNPJ com cadastro de ponto fixo e de evento no DISK CHOPP = um cliente aqui com segmento `ambos`;
    os dados vêm do ponto fixo, o de evento só completa campos vazios.
  - Boleto gerado aqui numa parcela espelho (título do DISK CHOPP) sai como `boleto.upsert` só para o dono do título
    (linha digitável, código de barras, nosso número, vencimento, valor, situação). Pedido pago no DISK CHOPP liquida o boleto daqui.
  - Envio na hora sem cron pago: gatilho em `jkponte_saida` chama `POST /api/ponte/acordar` via pg_net (uma vez por transação),
    com segredo gerado no banco (`integration_secrets` 'ponte'); pg_cron `jk-ponte-envio` a cada 2 min para novas tentativas.
    O endereço do sistema (`jkponte_config.url_local`) é gravado quando um administrador abre a tela da ponte por https.
  - `produto.upsert` do DISK CHOPP: ainda ignorado aqui (responde "ignorado"); mapear para produtos/tamanhos é a próxima etapa.
- Código: `src/domain/ponte/` (assinatura, validação, configuração), `server/ponte/` (envio, conferência), `api/ponte/` (rotas e crons),
  `src/features/admin/PontePage.tsx` (tela, só `admin`).
- Banco: migrations `20261228000100`–`000300`, teste `supabase/tests/40_ponte_financeira.sql` (passa em `npm run test:db`).
- Decisões aplicadas (aprovadas): valores enviados são só o principal (juros e multa ficam locais); título = pedido/OS/parcela avulsa;
  cancelar pedido local mantém os títulos (não emite `titulo.cancelado`); pagamento só é enviado quando conferido;
  título de outro sistema é espelho e não muda valores (mas pode ter boleto emitido aqui, que vai para o dono); endpoints em Vercel Functions (`/api/ponte/v1/*`).
- Não feito ainda (depende de ação do usuário): aplicar as migrations em produção (`vqklluhzbxngsjpopzxw`); definir na Vercel
  `SUPABASE_SERVICE_ROLE_KEY`, `CRON_SECRET`, `PONTE_SEGREDO_DISKCHOPP`, `PONTE_URL_DISKCHOPP`, `PONTE_SEGREDO_MULTIEMPRESAS`,
  `PONTE_URL_MULTIEMPRESAS`; publicar; ativar o sistema na tela; enviar o histórico completo.
- Limites conhecidos: `taxa` do boleto não existe no sistema (não é enviada); `numero` do título é derivado do id do pedido
  (`JK-XXXXXXXX`), porque o número legível do pedido não está em coluna própria; o plano Hobby só aceita cron diário, então o envio automático é feito pelo próprio banco (pg_net + pg_cron), não pela Vercel.

## Servidor (Supabase) — CONFIGURADO em 26/11/2026
- Projeto **Almatti's Project** (`vqklluhzbxngsjpopzxw`, São Paulo/sa-east-1). Tabelas antigas vazias removidas com aprovação.
- 12 migrations aplicadas (0100–1200): 91 tabelas, todas com RLS; 318 permissões; agendamento diário `jk-run-automations`
  (08:00 de Brasília); bucket privado `documentos`; endurecimento do Security Advisor (migration 1200).
- Edge Functions publicadas: `invite-user`, `ai-assistant`, `google-sync` (esta com verify_jwt=false; valida state HMAC).
- Consulta de CNPJ (CNPJá) — função `cnpj-lookup` publicada; sem `CNPJA_API_KEY` usa a API aberta (limitada).
- Google Agenda/Tasks: conectado em 26/11/2026.
- Páginas públicas exigidas pelo Google OAuth: `/legal/privacidade.html` e `/legal/termos.html`.
- Proteção da Vercel (login Vercel) agora só nas versões de teste (preview); produção usa o login do próprio sistema.
- Vercel: `VITE_SUPABASE_URL` e `VITE_SUPABASE_ANON_KEY` (chave pública) em production+preview.
- **Importação do modo local** (Administração → Backups, admin): função `import_local_backup` transacional e idempotente,
  preserva totais/status/snapshots, reaproveita catálogos e clientes por chave natural (CNPJ), religa dependentes.

### Próximos passos (dependem do usuário)
1. Criar o 1º usuário em Supabase → Authentication → Users (vira administrador) e desativar cadastro público.
2. Entrar no app e importar os dados do modo local (botão "Importar dados deste navegador").
3. Segredos das Edge Functions: `APP_ORIGIN`, e quando quiser as integrações: `GEMINI_API_KEY`,
   `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `GOOGLE_STATE_SECRET`.
4. Revisar empresa, Pix e regras de cobrança; convidar a equipe com papéis.

## Módulo Festas (28/11/2026)
- Migration `20261128003000_festas` aplicada em produção (tabelas `festa_events/items/payments`, views, funções transacionais, alertas via pg_cron `jk-festas-alerts` 08:15 BRT).
- Telas: `/festas` (lista, calendário, indicadores), `/festas/novo`, `/festas/importar`, `/festas/:id`, `/festas/:id/editar`, `/festas/planejamento`.
- Limitações: leitura do PDF é heurística (campos não reconhecidos ficam em branco para preenchimento); documentos de impressão usam o "Salvar como PDF" do navegador; teste ponta a ponta com servidor real ainda não executado (E2E roda em demonstração, onde o módulo exige servidor).

## Resumo
Fases 1 a 8 implementadas em primeira versão funcional: domínio testado, banco com RLS e funções transacionais, ~45 telas, PWA, assistente determinístico, motor de automações, Edge Functions, backups, CI e documentação. Banco de produção configurado (ver seção acima); faltam o primeiro usuário, a importação dos dados locais e as credenciais das integrações.

## Implementado e testado
| Fase | Itens |
|---|---|
| 1 Fundação | Arquitetura, design system Tangerine Rush, 10 migrations, RLS em todas as tabelas, autenticação por convite/aprovação, permissões granulares (matriz única), navegação (menu lateral, inferior, busca global, criação rápida), configurações tipadas e versionadas |
| 2 Comercial | CRM PF/PJ (CPF, CNPJ numérico e alfanumérico, duplicidade, CEP, consulta CNPJ com fonte/data, status de verificação), perfil 360° com abas, condições comerciais com vigência, preços personalizados, hierarquia de preço (TS + SQL), produtos/tamanhos/variantes/categorias/marcas, serviços, simulador de precificação, pedidos (confirmação atômica e idempotente, exceção de margem auditada, status, cancelamento, duplicação com preços vigentes) |
| 3 Financeiro | Receber/pagar, parcelas, parciais, juros/multa (regra com snapshot), renegociação, estorno, contas/caixa, transferências, categorias/DRE, centros de custo, fluxo de caixa, DRE gerencial, conciliação OFX, boletos (cadastro manual), Pix estático, cobranças com fila WhatsApp, protestos com transições validadas, anuência em PDF, relatórios CSV/Excel/PDF |
| 4 Operação | Estoque por movimentações (lotes, validade, FEFO, sem negativo, reservas, sugestão de compra), patrimônio (ficha, QR Code, custódia, reservas sem conflito, assepsia/manutenção), OS (checklist, peças, finalização integrada), logística (dia/semana/mês, agrupamento, navegação externa, eventos, conflitos), compras (cotações, aprovação, recebimento parcial → estoque e contas a pagar, variação de custo), parceiros (extrato, fechamento mensal idempotente, estorno) |
| 5 Organização | Agenda (5 visões, recorrência RRULE: toda terça, quinzenal), tarefas (kanban, lista, minha rotina, planejamento semanal/mensal, subtarefas, checklist, comentários), rotinas/hábitos com % de conclusão, reuniões (modelos, decisões → tarefas, ata PDF), notas com rascunho automático |
| 6 Estratégia | Dashboard com KPIs reais, comparação de períodos e central de atenção; saúde comercial; metas ligadas a KPIs reais; marketing (campanhas/UTM, conteúdos, leads, métricas com origem, CPL/CAC/ROAS/ROI); SWOT/riscos/OKRs/projetos |
| 7 Automações e IA | Motor no servidor (pg_cron) idempotente; fila de mensagens; notificações com dedup e push opcional; assistente com 11 intenções determinísticas, fontes e limitações; adaptador Gemini opcional com anonimização e limite |
| 8 Validação | 58 testes unitários, 73 asserções SQL (cenários 1–9), 15 E2E (desktop+mobile), teste de backup/restauração, build/lint/typecheck, CI GitHub Actions, PWA (manifest, ícones, SW com atualização controlada), cabeçalhos de segurança, documentação |

## Integrações dependentes de credenciais (pendentes)
Google Agenda/Tasks (OAuth), Gemini API, WhatsApp Business Platform (paga), Serpro (paga), API do banco (boletos/CNAB), API Pix dinâmica, Meta/Instagram. Todas com interface preparada e alternativa manual funcional (ver INTEGRATIONS.md).

## Decisões técnicas
Ver ARCHITECTURE.md (ADR). Destaques: regras transacionais em SQL; status derivados não gravados; modo demonstração isolado; cadastros declarativos; tokens em `@theme`; empresa única (sem multi-tenant — tabela `company` singleton).

## Problemas conhecidos / limitações
- Ambiente demo implementa apenas um subconjunto das RPCs (as demais exibem aviso de que exigem Supabase).
- Custos logísticos e de manutenção ainda não são rateados por cliente na rentabilidade.
- Regras de cobrança por cliente existem no banco, mas a edição pela interface cobre só a regra global.
- Acessibilidade e performance sem auditoria automatizada (axe/Lighthouse) — recomendada antes da produção.
- Notificações push usam a permissão do navegador; envio push pelo servidor (Web Push/VAPID) não implementado.
- CNPJ alfanumérico: consulta BrasilAPI pode não suportar até a base pública ser atualizada (tratado como "consulta indisponível").

## Próxima etapa
0. Importador do backup do modo local para o Supabase (quando o servidor for criado).
1. Criar projeto Supabase, aplicar migrations, criar admin, configurar empresa/Pix/regras de cobrança (DEPLOYMENT.md).
2. Publicar no Cloudflare Pages (produção) e um segundo projeto em modo demo.
3. Cadastrar dados reais (produtos, custos, tamanhos, clientes, equipamentos) e validar com a equipe.
4. Auditoria de acessibilidade (axe) e Lighthouse; Web Push no servidor; edição de regras de cobrança por cliente; rateio de custos logísticos.

## Matriz de rastreabilidade (requisito → implementação → teste)
| Req. (seção) | Funcionalidade | Arquivos principais | Teste de aceitação |
|---|---|---|---|
| 7 | Design system Tangerine Rush | `src/styles/index.css`, `src/components/ui/*` | E2E navegação; inspeção visual |
| 8–9 | Navegação, busca global, criação rápida | `components/layout/*`, `config/navigation.ts` | `e2e/navigation.spec.ts` |
| 10 | Dashboard com KPIs reais | `features/dashboard`, `dashboard_metrics()` | E2E; `10_scenarios.sql` (bloco financeiro por perfil) |
| 11 | Validação CPF/CNPJ (alfanumérico), duplicidade | `domain/documents.ts`, trigger `customers_validate` | `documents.test.ts`, `10_scenarios.sql`, `e2e/flows.spec.ts` |
| 12 | Perfil 360° | `features/customers/CustomerProfilePage.tsx` | E2E navegação |
| 13 | Condições e hierarquia de preço | `domain/pricing.ts`, `resolve_price()` | `pricing.test.ts`, Cenário 1 SQL/E2E |
| 14 | Saúde comercial | `domain/health.ts`, `HealthPage` | `misc.test.ts` (Cenário 6) |
| 15–16 | Produtos e precificação | `definitions.tsx`, `PricingSimulatorPage`, `domain/pricing.ts` | `pricing.test.ts`, E2E simulador (R$ 125) |
| 17 | Pedidos e confirmação | `OrderEditorPage`, `confirm_order()` | Cenário 1 SQL + E2E |
| 18 | Financeiro, caixa × competência, DRE | `features/finance/*`, `cash_flow()`, `dre()` | `10_scenarios.sql` (transferência, estorno) |
| 19–20 | Boletos; financeiro × cartorário | `BoletosPage`, `domain/collections.ts`, `combinedStatus` | `collections.test.ts`, Cenário 3 |
| 21 | Regras de cobrança | `CollectionRulesForm`, `collection_rules`, `receivable_charges()` | `collections.test.ts`, Cenário 2 SQL |
| 22 | Protestos e anuência | `ProtestsPage`, `protest_transition_guard` | Cenário 3 SQL/E2E |
| 23 | Pix | `domain/pix.ts`, `PixPage` | `misc.test.ts` (vetor BCB) |
| 24 | WhatsApp por link oficial | `domain/messages.ts`, `WhatsAppButton`, `CollectionsPage` | `misc.test.ts`, E2E fila |
| 25 | Logística | `LogisticsPage` | E2E navegação |
| 26 | Estoque FEFO | `domain/inventory.ts`, `prevent_negative_stock`, `consume_stock_fefo` | `misc.test.ts`, SQL (estoque negativo, entrega) |
| 27 | Patrimônio e QR | `EquipmentDetailPage`, `move_equipment()`, `ex_equipment_reservation` | Cenário 4 SQL, `misc.test.ts` |
| 28 | Ordens de serviço | `ServiceOrderDetailPage`, `finalize_service_order()` | Cenário 5 SQL |
| 29 | Compras | `PurchaseDetailPage`, `receive_purchase()` | E2E navegação |
| 30 | Parceiros | `PartnerDetailPage`, `close_partner_month()` | Cenário 7 SQL + `misc.test.ts` |
| 31–32 | Agenda e Google | `AgendaPage`, `domain/recurrence.ts`, `functions/google-sync` | `recurrence.test.ts` |
| 33–34 | Tarefas, rotinas, reuniões, notas | `features/organization/*` | E2E navegação |
| 35–37 | Marketing, analytics, metas | `features/strategy/*`, `kpi_value()` | E2E navegação |
| 38 | Assistente | `features/assistant/*`, `functions/ai-assistant` | `intents.test.ts`, E2E assistente |
| 39 | Automações idempotentes | `run_automations()`, `domain/automation.ts` | Cenário 8 (unit, SQL, E2E) |
| 40 | Notificações | `NotificationsPage`, `notifications.dedup_key` | SQL (alertas), E2E |
| 41 | Relatórios e exportações | `ReportsPage`, `lib/export.ts` | E2E navegação |
| 42 | Configurações centralizadas | `SettingsPage`, `config/settings.ts`, `settings_history` | E2E navegação |
| 43 | Banco normalizado, migrations | `supabase/migrations/*` | `npm run test:db` |
| 44 | Segurança/RLS/LGPD | `0600_rls`, `SECURITY.md`, `audit_row()`/`redact()` | Cenário 9 SQL, mascaramento em auditoria |
| 45 | PWA | `vite.config.ts`, `PwaUpdatePrompt`, ícones | build (SW gerado) |
| 46 | Integrações / custo zero | `IntegrationsPage`, `INTEGRATIONS.md` | — |
| 47 | Backups | `scripts/backup.sh`, `restore.sh` | `scripts/test-backup-restore.sh` |
| 48 | Documentação | arquivos `*.md` na raiz | — |
| 49 | QA | `TESTING.md`, CI | todos acima |
