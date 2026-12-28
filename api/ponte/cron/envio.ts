// GET /api/ponte/cron/envio — envio da fila por agendador externo (com CRON_SECRET).
// O envio normal é automático: o banco chama /api/ponte/acordar assim que algo entra na fila.
import { enviarParaTodos } from '../../../server/ponte/envio';
import { clienteServico, cronAutorizado, resposta } from '../../../server/ponte/servidor';

export async function GET(request: Request): Promise<Response> {
  if (!cronAutorizado(request)) return resposta(401, { erro: 'Não autorizado' });
  return resposta(200, await enviarParaTodos(clienteServico()));
}
