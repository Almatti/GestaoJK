import { describe, expect, it } from 'vitest';
import { parseBoletoInstructions } from './boletoInstructions';

describe('parseBoletoInstructions', () => {
  it('lê juros diários, multa e protesto em dias úteis do boleto impresso', () => {
    const text = 'A partir 02/12/2026 Juros 0,10%/dia. A partir 02/12/2026 Multa de 4%. Não conceder desconto. Protesto no 3° dia útil após Venc.';
    const { rule, found } = parseBoletoInstructions(text);
    expect(rule).toEqual({ interest_percent: 0.1, interest_period: 'diario', fine_percent: 4, protest_after_days: 3, protest_day_count: 'uteis' });
    expect(found).toHaveLength(3);
  });

  it('reconhece juros mensais e protesto em dias corridos', () => {
    const { rule } = parseBoletoInstructions('Juros de 3% ao mês. Multa de 2%. Protesto no 5º dia corrido após o vencimento.');
    expect(rule).toEqual({ interest_percent: 3, interest_period: 'mensal', fine_percent: 2, protest_after_days: 5, protest_day_count: 'corridos' });
  });

  it('não inventa regras quando o texto não traz instruções', () => {
    const { rule, found } = parseBoletoInstructions('Pagável em qualquer agência. Não receber após o vencimento.');
    expect(rule).toEqual({});
    expect(found).toEqual([]);
  });
});
