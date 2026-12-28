import { describe, expect, it } from 'vitest';
import { codificarCursor, decodificarCursor, LIMITE_LOTE, validarLote } from './eventos';
import { isSiglaPeer, nomeVariavelSegredo, nomeVariavelUrl } from './configuracao';

const evento = (extra: Record<string, unknown> = {}) => ({
  id: 'diskchopp:evt:1', tipo: 'titulo.upsert', origem: 'diskchopp', ocorrido_em: '2026-12-28T14:03:00Z', dados: {}, ...extra,
});

describe('validação de lote', () => {
  it('aceita lote com eventos válidos', () => {
    const r = validarLote({ eventos: [evento(), evento({ id: 'diskchopp:evt:2' })] });
    expect(r.ok).toBe(true);
  });

  it('recusa corpo sem lista de eventos', () => {
    expect(validarLote({}).ok).toBe(false);
    expect(validarLote(null).ok).toBe(false);
    expect(validarLote([]).ok).toBe(false);
  });

  it('recusa lote acima do limite de 100 eventos', () => {
    const muitos = Array.from({ length: LIMITE_LOTE + 1 }, (_, i) => evento({ id: `diskchopp:evt:${i}` }));
    expect(validarLote({ eventos: muitos })).toEqual({ ok: false, motivo: `Lote com mais de ${LIMITE_LOTE} eventos` });
  });

  it('recusa evento sem id, tipo ou dados', () => {
    expect(validarLote({ eventos: [evento({ id: '' })] }).ok).toBe(false);
    expect(validarLote({ eventos: [evento({ tipo: undefined })] }).ok).toBe(false);
    expect(validarLote({ eventos: [evento({ dados: 'texto' })] }).ok).toBe(false);
    expect(validarLote({ eventos: [evento({ dados: [] })] }).ok).toBe(false);
  });

  it('a mensagem de erro não ecoa dados do evento', () => {
    const r = validarLote({ eventos: [evento({ dados: 'CPF 52998224725' })] });
    expect(r.ok).toBe(false);
    if (!r.ok) expect(r.motivo).not.toContain('52998224725');
  });
});

describe('cursor da listagem de títulos', () => {
  it('ida e volta preserva ts e ref', () => {
    const c = { ts: '2026-12-28T12:00:00.000Z', ref: 'jkgestao:tit:abc' };
    expect(decodificarCursor(codificarCursor(c))).toEqual(c);
  });

  it('cursor ausente vira null e cursor forjado vira inválido', () => {
    expect(decodificarCursor(null)).toBeNull();
    expect(decodificarCursor('não-é-json')).toBe('invalido');
    expect(decodificarCursor(Buffer.from('{"x":1}').toString('base64url'))).toBe('invalido');
  });
});

describe('configuração dos peers', () => {
  it('aceita só os sistemas do contrato', () => {
    expect(isSiglaPeer('diskchopp')).toBe(true);
    expect(isSiglaPeer('multiempresas')).toBe(true);
    expect(isSiglaPeer('jkgestao')).toBe(false);
    expect(isSiglaPeer(null)).toBe(false);
  });

  it('nomes de variáveis seguem o contrato', () => {
    expect(nomeVariavelSegredo('diskchopp')).toBe('PONTE_SEGREDO_DISKCHOPP');
    expect(nomeVariavelUrl('multiempresas')).toBe('PONTE_URL_MULTIEMPRESAS');
  });
});
