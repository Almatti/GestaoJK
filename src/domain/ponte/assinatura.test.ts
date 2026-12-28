import { describe, expect, it } from 'vitest';
import { assinar, JANELA_ASSINATURA_SEGUNDOS, verificarAssinatura } from './assinatura';

const SEGREDO = 'segredo-de-teste-com-mais-de-16-caracteres';
const AGORA = 1_800_000_000;
const CORPO = '{"eventos":[]}';

function assinatura(timestamp = String(AGORA), corpo = CORPO, segredo = SEGREDO) {
  return assinar(segredo, timestamp, corpo);
}

describe('assinatura da ponte', () => {
  it('aceita assinatura válida dentro da janela', () => {
    const r = verificarAssinatura({ segredo: SEGREDO, timestamp: String(AGORA), assinatura: assinatura(), corpo: CORPO, agoraSegundos: AGORA });
    expect(r).toEqual({ ok: true });
  });

  it('recusa assinatura de outro segredo', () => {
    const r = verificarAssinatura({ segredo: SEGREDO, timestamp: String(AGORA), assinatura: assinatura(undefined, undefined, 'outro-segredo-com-16-chars'), corpo: CORPO, agoraSegundos: AGORA });
    expect(r).toEqual({ ok: false, motivo: 'assinatura' });
  });

  it('recusa corpo alterado depois de assinado', () => {
    const r = verificarAssinatura({ segredo: SEGREDO, timestamp: String(AGORA), assinatura: assinatura(), corpo: '{"eventos":[1]}', agoraSegundos: AGORA });
    expect(r).toEqual({ ok: false, motivo: 'assinatura' });
  });

  it('recusa timestamp com mais de 5 minutos de diferença (expirada)', () => {
    const antigo = AGORA - JANELA_ASSINATURA_SEGUNDOS - 1;
    const r = verificarAssinatura({ segredo: SEGREDO, timestamp: String(antigo), assinatura: assinatura(String(antigo)), corpo: CORPO, agoraSegundos: AGORA });
    expect(r).toEqual({ ok: false, motivo: 'expirada' });
  });

  it('aceita exatamente no limite de 5 minutos', () => {
    const limite = AGORA - JANELA_ASSINATURA_SEGUNDOS;
    const r = verificarAssinatura({ segredo: SEGREDO, timestamp: String(limite), assinatura: assinatura(String(limite)), corpo: CORPO, agoraSegundos: AGORA });
    expect(r.ok).toBe(true);
  });

  it('recusa cabeçalhos ausentes ou com timestamp inválido', () => {
    expect(verificarAssinatura({ segredo: SEGREDO, timestamp: null, assinatura: 'x', corpo: CORPO, agoraSegundos: AGORA }))
      .toEqual({ ok: false, motivo: 'cabecalhos' });
    expect(verificarAssinatura({ segredo: SEGREDO, timestamp: 'ontem', assinatura: assinatura(), corpo: CORPO, agoraSegundos: AGORA }))
      .toEqual({ ok: false, motivo: 'cabecalhos' });
    expect(verificarAssinatura({ segredo: SEGREDO, timestamp: String(AGORA), assinatura: null, corpo: CORPO, agoraSegundos: AGORA }))
      .toEqual({ ok: false, motivo: 'cabecalhos' });
  });

  it('recusa assinatura com formato errado (não hex de 64 caracteres)', () => {
    const r = verificarAssinatura({ segredo: SEGREDO, timestamp: String(AGORA), assinatura: 'abc', corpo: CORPO, agoraSegundos: AGORA });
    expect(r).toEqual({ ok: false, motivo: 'assinatura' });
  });

  it('falha fechada quando o segredo não está configurado ou é curto', () => {
    expect(verificarAssinatura({ segredo: undefined, timestamp: String(AGORA), assinatura: assinatura(), corpo: CORPO, agoraSegundos: AGORA }))
      .toEqual({ ok: false, motivo: 'assinatura' });
    expect(verificarAssinatura({ segredo: 'curto', timestamp: String(AGORA), assinatura: assinatura(undefined, undefined, 'curto'), corpo: CORPO, agoraSegundos: AGORA }))
      .toEqual({ ok: false, motivo: 'assinatura' });
  });

  it('no GET, o corpo assinado é o caminho com a query exatamente como enviado', () => {
    const caminho = '/api/ponte/v1/titulos?desde=2026-12-01T00:00:00.000Z';
    const r = verificarAssinatura({ segredo: SEGREDO, timestamp: String(AGORA), assinatura: assinatura(String(AGORA), caminho), corpo: caminho, agoraSegundos: AGORA });
    expect(r.ok).toBe(true);
    const outra = verificarAssinatura({ segredo: SEGREDO, timestamp: String(AGORA), assinatura: assinatura(String(AGORA), caminho), corpo: '/api/ponte/v1/titulos?desde=2026-11-01T00:00:00.000Z', agoraSegundos: AGORA });
    expect(outra.ok).toBe(false);
  });
});
