import { useEffect, useRef, useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { useList, db, useInvalidateAll } from '@/data/hooks';
import type { Row } from '@/data/types';
import { resolveDataMode } from '@/config/env';
import { useAuth } from '@/features/auth/AuthContext';
import { PageHeader, Card } from '@/components/ui/Layout';
import { Button } from '@/components/ui/Button';
import { Alert, Badge, EmptyState, friendlyError } from '@/components/ui/Feedback';
import { useToast } from '@/components/ui/Toast';
import { formatDateTimeBR } from '@/domain/dates';

const STATUS_TONE: Record<string, 'success' | 'warning' | 'danger' | 'info' | 'neutral'> = {
  pendente: 'info', enviado: 'success', erro: 'danger', ignorado: 'neutral',
};
const STATUS_LABEL: Record<string, string> = {
  pendente: 'Na fila', enviado: 'Enviado', erro: 'Erro do outro sistema', ignorado: 'Não se aplica',
};
const NOME_PEER: Record<string, string> = { diskchopp: 'DISK CHOPP', multiempresas: 'Gestão Multi Empresas' };

/** Tela de administração da ponte financeira. Só mostra o estado; segredos e URLs ficam no servidor. */
export function PontePage() {
  const { can } = useAuth();
  const toast = useToast();
  const invalidate = useInvalidateAll();
  const [escolhido, setEscolhido] = useState<Record<string, string>>({});
  const podeEditar = can('admin', 'edit');
  const modo = resolveDataMode();

  const conexoes = useList<Row>('jkponte_conexao', { order: [{ column: 'sigla' }] }, { enabled: modo === 'supabase' });
  const fila = useList<Row>('jkponte_saida', {
    order: [{ column: 'criado_em', ascending: false }], range: [0, 99],
  }, { enabled: modo === 'supabase' });
  const logs = useList<Row>('jkponte_log', { order: [{ column: 'criado_em', ascending: false }], range: [0, 99] }, { enabled: modo === 'supabase' });
  const vinculos = useList<Row>('jkponte_vinculo', { order: [{ column: 'criado_em', ascending: false }], range: [0, 499] }, { enabled: modo === 'supabase' });
  const clientes = useList<Row>('customers', { select: 'id,name,document', order: [{ column: 'name' }], range: [0, 999] }, { enabled: modo === 'supabase' });
  const config = useList<Row>('jkponte_config', {}, { enabled: modo === 'supabase' });
  const urlLocal = config.data?.rows?.[0]?.url_local ? String(config.data.rows[0].url_local) : null;

  // Envio automático: o banco precisa saber o endereço deste sistema para avisar o servidor.
  // O administrador abrindo esta tela informa o endereço em uso (só https).
  const registrou = useRef(false);
  useEffect(() => {
    if (modo !== 'supabase' || !podeEditar || !config.data || registrou.current) return;
    const origem = window.location.origin;
    if (!origem.startsWith('https://') || origem === urlLocal) return;
    registrou.current = true;
    db().rpc('jkponte_definir_url', { p_url: origem }).then(() => config.refetch?.(), () => undefined);
  }, [modo, podeEditar, config, urlLocal]);

  if (modo !== 'supabase') {
    return (
      <div className="animate-fade-in">
        <PageHeader title="Ponte financeira" subtitle="Troca de clientes, títulos e pagamentos com os outros sistemas" />
        <Alert tone="info" title="Indisponível neste modo">
          A ponte financeira só funciona com o Supabase conectado. No modo de demonstração não há conexão real com os outros sistemas.
        </Alert>
      </div>
    );
  }

  const acao = async (fn: string, args: Record<string, unknown>, sucesso: string) => {
    try {
      await db().rpc(fn, args);
      invalidate();
      toast(sucesso);
    } catch (e) {
      toast(friendlyError(e), 'danger');
    }
  };

  const linhasFila = fila.data?.rows ?? [];
  const contagem = (s: string) => linhasFila.filter((r) => r.status === s).length;
  const semVinculo = (vinculos.data?.rows ?? []).filter((v) => v.id_local == null);
  const opcoesClientes = clientes.data?.rows ?? [];

  return (
    <div className="animate-fade-in">
      <PageHeader
        title="Ponte financeira"
        subtitle="Clientes, títulos e pagamentos trocados com DISK CHOPP e Gestão Multi Empresas"
        actions={
          <div className="flex flex-wrap gap-2">
            {podeEditar && (conexoes.data?.rows ?? []).some((c) => Boolean(c.ativo)) && (
              <Button variant="secondary" onClick={() => acao('jkponte_enviar_historico', {}, 'Histórico enfileirado. O envio começa em instantes.')}>
                Enviar histórico completo
              </Button>
            )}
            <Button variant="ghost" onClick={() => invalidate()}><RefreshCw className="size-4" /> Atualizar</Button>
          </div>
        }
      />

      <div className="grid gap-4 md:grid-cols-2">
        {(conexoes.data?.rows ?? []).map((c) => {
          const sigla = String(c.sigla);
          const ativo = Boolean(c.ativo);
          return (
            <Card key={sigla} title={NOME_PEER[sigla] ?? sigla} action={
              ativo ? <Badge tone="success">Ativo</Badge> : c.configurado ? <Badge tone="neutral">Desativado</Badge> : <Badge tone="warning">Não configurado</Badge>
            }>
              <dl className="grid grid-cols-2 gap-2 text-sm">
                <dt className="text-ink-500">Último envio com sucesso</dt>
                <dd>{c.ultimo_envio_ok_em ? formatDateTimeBR(String(c.ultimo_envio_ok_em)) : '—'}</dd>
                <dt className="text-ink-500">Última conferência</dt>
                <dd>{c.ultima_conferencia_em ? formatDateTimeBR(String(c.ultima_conferencia_em)) : '—'}</dd>
                <dt className="text-ink-500">Último erro de transporte</dt>
                <dd>{c.ultimo_erro_em ? `${formatDateTimeBR(String(c.ultimo_erro_em))} · ${String(c.ultimo_erro ?? '')}` : '—'}</dd>
              </dl>
              {!c.configurado && (
                <p className="mt-3 text-sm text-ink-500">
                  Configure na Vercel as variáveis PONTE_SEGREDO_{sigla.toUpperCase()} e PONTE_URL_{sigla.toUpperCase()} e publique de novo.
                </p>
              )}
              {podeEditar && (
                <div className="mt-4">
                  <Button
                    variant={ativo ? 'ghost' : 'primary'}
                    disabled={!ativo && !c.configurado}
                    onClick={() => acao('jkponte_ativar', { p_sigla: sigla, p_ativo: !ativo }, ativo ? 'Ponte desativada para este sistema.' : 'Ponte ativada para este sistema.')}
                  >
                    {ativo ? 'Desativar' : 'Ativar'}
                  </Button>
                </div>
              )}
            </Card>
          );
        })}
      </div>

      <Card className="mt-5" title="Envio automático">
        {urlLocal ? (
          <p className="text-sm text-ink-600">
            Ligado. Assim que um cliente, título, pagamento ou boleto muda, o banco avisa o servidor ({urlLocal}) e o envio sai na hora.
            Se o outro sistema estiver fora do ar, novas tentativas acontecem sozinhas a cada 2 minutos.
          </p>
        ) : (
          <Alert tone="warning" title="Aguardando o endereço deste sistema">
            Abra esta tela pelo endereço oficial do JK GESTÃO (https://…) com um usuário administrador para ligar o envio automático.
          </Alert>
        )}
      </Card>

      <Card className="mt-5" title="Fila de envio" action={
        <span className="text-sm text-ink-500">
          Últimos 100 eventos · {contagem('pendente')} na fila · {contagem('erro')} com erro · {contagem('enviado')} enviados
        </span>
      }>
        {linhasFila.length === 0 ? (
          <EmptyState title="Nenhum evento ainda" description="Quando houver mudança de cliente, título ou pagamento com um sistema ativo, ela aparece aqui." />
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead className="text-left text-ink-500">
                <tr><th className="py-2 pr-3">Quando</th><th className="py-2 pr-3">Evento</th><th className="py-2 pr-3">Destino</th><th className="py-2 pr-3">Situação</th><th className="py-2 pr-3">Tentativas</th><th className="py-2 pr-3">Mensagem</th><th /></tr>
              </thead>
              <tbody>
                {linhasFila.map((r) => (
                  <tr key={String(r.id)} className="border-t border-ink-100">
                    <td className="py-2 pr-3 whitespace-nowrap">{formatDateTimeBR(String(r.criado_em))}</td>
                    <td className="py-2 pr-3">{String(r.tipo)}</td>
                    <td className="py-2 pr-3">{NOME_PEER[String(r.destino)] ?? String(r.destino)}</td>
                    <td className="py-2 pr-3"><Badge tone={STATUS_TONE[String(r.status)] ?? 'neutral'}>{STATUS_LABEL[String(r.status)] ?? String(r.status)}</Badge></td>
                    <td className="py-2 pr-3">{Number(r.tentativas ?? 0)}</td>
                    <td className="py-2 pr-3 max-w-xs truncate" title={String(r.resultado_mensagem ?? '')}>{String(r.resultado_mensagem ?? '')}</td>
                    <td className="py-2 text-right">
                      {podeEditar && (r.status === 'erro' || r.status === 'pendente') && (
                        <Button variant="ghost" onClick={() => acao('jkponte_reenviar', { p_saida: String(r.id) }, 'Evento marcado para reenvio.')}>Reenviar</Button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      <Card className="mt-5" title="Clientes sem vínculo" action={<span className="text-sm text-ink-500">{semVinculo.length} aguardando</span>}>
        {semVinculo.length === 0 ? (
          <EmptyState title="Nenhum cliente pendente" description="Todos os clientes recebidos estão ligados a um cadastro deste sistema." />
        ) : (
          <ul className="divide-y divide-ink-100">
            {semVinculo.map((v) => {
              const id = String(v.id);
              return (
                <li key={id} className="flex flex-col gap-2 py-3 sm:flex-row sm:items-center sm:justify-between">
                  <div className="text-sm">
                    <div className="font-medium">{NOME_PEER[String(v.sigla)] ?? String(v.sigla)}</div>
                    <div className="text-ink-500">Referência: {String(v.ref_externa)}{v.documento ? '' : ' · sem documento'}{v.tipo_cliente ? ` · ${v.tipo_cliente === 'evento' ? 'Evento' : 'Ponto fixo'}` : ''}</div>
                  </div>
                  {podeEditar && (
                    <div className="flex gap-2">
                      <select className="input" aria-label="Cliente deste sistema"
                        value={escolhido[id] ?? ''}
                        onChange={(e) => setEscolhido({ ...escolhido, [id]: e.target.value })}>
                        <option value="">Escolha o cliente</option>
                        {opcoesClientes.map((c) => (
                          <option key={String(c.id)} value={String(c.id)}>{String(c.name)}{c.document ? ` · ${String(c.document)}` : ''}</option>
                        ))}
                      </select>
                      <Button disabled={!escolhido[id]} onClick={() => acao('jkponte_vincular_cliente', { p_vinculo: id, p_customer: escolhido[id] }, 'Cliente vinculado. Peça o reenvio do título no outro sistema.')}>
                        Vincular
                      </Button>
                    </div>
                  )}
                </li>
              );
            })}
          </ul>
        )}
      </Card>

      <Card className="mt-5" title="Erros e divergências">
        {(logs.data?.rows ?? []).length === 0 ? (
          <EmptyState title="Nada para revisar" description="Erros de evento e divergências na conferência aparecem aqui." />
        ) : (
          <ul className="divide-y divide-ink-100 text-sm">
            {(logs.data?.rows ?? []).map((l) => (
              <li key={String(l.id)} className="flex flex-wrap gap-2 py-2">
                <span className="text-ink-500 whitespace-nowrap">{formatDateTimeBR(String(l.criado_em))}</span>
                <Badge tone={l.nivel === 'erro' ? 'danger' : 'warning'}>{l.nivel === 'erro' ? 'Erro' : 'Divergência'}</Badge>
                <span>{NOME_PEER[String(l.sigla)] ?? String(l.sigla)}</span>
                {l.referencia ? <span className="text-ink-500">{String(l.referencia)}</span> : null}
                <span>{String(l.mensagem)}</span>
              </li>
            ))}
          </ul>
        )}
      </Card>
    </div>
  );
}
