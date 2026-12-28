// Validação do formato de lotes e eventos da ponte (contrato v1). Mensagens não incluem dados do evento.

export const LIMITE_LOTE = 100;

export type EnvelopeEvento = {
  id: string;
  tipo: string;
  origem: string;
  ocorrido_em: string;
  dados: Record<string, unknown>;
};

export type ResultadoLote = { ok: true; eventos: EnvelopeEvento[] } | { ok: false; motivo: string };

function ehObjeto(valor: unknown): valor is Record<string, unknown> {
  return valor !== null && typeof valor === 'object' && !Array.isArray(valor);
}

function ehEnvelopeValido(e: unknown): e is EnvelopeEvento {
  if (!ehObjeto(e)) return false;
  return typeof e.id === 'string' && e.id.length > 0 && e.id.length <= 200
    && typeof e.tipo === 'string' && e.tipo.length > 0
    && typeof e.origem === 'string'
    && typeof e.ocorrido_em === 'string'
    && ehObjeto(e.dados);
}

/** Lote: `{ "eventos": [ ... ] }` com no máximo 100 eventos. */
export function validarLote(corpo: unknown): ResultadoLote {
  if (!ehObjeto(corpo) || !Array.isArray(corpo.eventos)) {
    return { ok: false, motivo: 'Lote inválido: esperado { "eventos": [...] }' };
  }
  if (corpo.eventos.length > LIMITE_LOTE) {
    return { ok: false, motivo: `Lote com mais de ${LIMITE_LOTE} eventos` };
  }
  if (!corpo.eventos.every(ehEnvelopeValido)) {
    return { ok: false, motivo: 'Evento com formato inválido' };
  }
  return { ok: true, eventos: corpo.eventos };
}

/** Cursor opaco da listagem de títulos: base64url de { ts, ref }. */
export type CursorTitulos = { ts: string; ref: string };

export function codificarCursor(c: CursorTitulos): string {
  return Buffer.from(JSON.stringify(c), 'utf8').toString('base64url');
}

export function decodificarCursor(valor: string | null): CursorTitulos | null | 'invalido' {
  if (!valor) return null;
  try {
    const obj: unknown = JSON.parse(Buffer.from(valor, 'base64url').toString('utf8'));
    if (ehObjeto(obj) && typeof obj.ts === 'string' && typeof obj.ref === 'string') {
      return { ts: obj.ts, ref: obj.ref };
    }
  } catch {
    // cai no retorno de inválido
  }
  return 'invalido';
}
