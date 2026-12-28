// GET /api/ponte/cron/envio — chamado pela Vercel Cron. Envia a fila de cada peer ativo e atualiza o status de configuração.
import { isSiglaPeer, SIGLAS_PEER } from '../../../src/domain/ponte/configuracao';
import { enviarPendentes } from '../../../server/ponte/envio';
import { clienteServico, cronAutorizado, peerConfigurado, resposta, segredoDoPeer, urlDoPeer } from '../../../server/ponte/servidor';

export async function GET(request: Request): Promise<Response> {
  if (!cronAutorizado(request)) return resposta(401, { erro: 'Não autorizado' });
  const db = clienteServico();
  const resumo: Record<string, unknown> = {};

  for (const sigla of SIGLAS_PEER) {
    await db.from('jkponte_conexao').update({ configurado: peerConfigurado(sigla) }).eq('sigla', sigla);
    const { data: conexao } = await db.from('jkponte_conexao').select('ativo').eq('sigla', sigla).single();
    if (!conexao?.ativo) { resumo[sigla] = 'inativo'; continue; }
    const segredo = segredoDoPeer(sigla);
    const url = urlDoPeer(sigla);
    if (!segredo || !url || !isSiglaPeer(sigla)) { resumo[sigla] = 'não configurado'; continue; }
    resumo[sigla] = await enviarPendentes(db, sigla, url, segredo);
  }
  return resposta(200, resumo);
}
