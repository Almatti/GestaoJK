// GET /api/ponte/cron/conferencia — rotina diária (madrugada). Lê os títulos alterados de cada peer ativo.
import { SIGLAS_PEER } from '../../../src/domain/ponte/configuracao';
import { conferirPeer } from '../../../server/ponte/conferencia';
import { clienteServico, cronAutorizado, resposta, segredoDoPeer, urlDoPeer } from '../../../server/ponte/servidor';

export async function GET(request: Request): Promise<Response> {
  if (!cronAutorizado(request)) return resposta(401, { erro: 'Não autorizado' });
  const db = clienteServico();
  const resumo: Record<string, unknown> = {};

  for (const sigla of SIGLAS_PEER) {
    const { data: conexao } = await db.from('jkponte_conexao').select('ativo').eq('sigla', sigla).single();
    if (!conexao?.ativo) { resumo[sigla] = 'inativo'; continue; }
    const segredo = segredoDoPeer(sigla);
    const url = urlDoPeer(sigla);
    if (!segredo || !url) { resumo[sigla] = 'não configurado'; continue; }
    resumo[sigla] = await conferirPeer(db, sigla, url, segredo);
  }
  return resposta(200, resumo);
}
