import { describe, expect, it } from 'vitest';
import { addressLine, buildAnuenciaModel, formatAmount, formatCep, formatDocument, formatModelDate, personTypeOf } from './anuencia';

describe('declaração de anuência (modelo 30091)', () => {
  it('formata documentos, CEP, valor e data como no modelo', () => {
    expect(formatDocument('65824342000171')).toBe('65.824.342/0001-71');
    expect(formatDocument('12345678909')).toBe('123.456.789-09');
    expect(formatCep('16021100')).toBe('16.021-100');
    expect(formatAmount(282.99)).toBe('R$282,99');
    expect(formatAmount(1234.5)).toBe('R$1.234,50');
    expect(formatModelDate('2026-10-08')).toBe('8/10/2026');
    expect(personTypeOf('41111580000171')).toBe('PJ');
    expect(personTypeOf('12345678909')).toBe('PF');
  });

  it('monta endereço em uma linha como no modelo', () => {
    expect(addressLine({ street: 'Rua Vasco da Gama', number: '426', district: 'Esplanada' })).toBe('Rua Vasco da Gama, 426 Esplanada');
    expect(addressLine({ street: 'Avenida David Vicente da Silva', number: '306', district: 'Parque Residencial Ipê' })).toBe('Avenida David Vicente da Silva, 306 Parque Residencial Ipê');
  });

  it('reproduz os dados do modelo enviado', () => {
    const m = buildAnuenciaModel({
      company: { legal_name: 'JK CHOPP', document: '65824342000171', state_registration: '177709149115', address: { street: 'Rua Vasco da Gama', number: '426', district: 'Esplanada', cep: '16021100', city: 'Araçatuba', state: 'SP' } },
      payer: { name: 'Pagador Exemplo', document: '41111580000171', address: { street: 'Avenida David Vicente da Silva', number: '306', district: 'Parque Residencial Ipê', cep: '16308134', city: 'Penápolis', state: 'SP' } },
      titles: [{ documentNumber: '12', amount: 282.99, ourNumber: '22', issueDate: '2026-10-08', dueDate: '2026-10-13' }]
    });
    expect(m.cartorio).toBe('1º TABELIONATO DE NOTAS E DE PROTESTO DE LETRAS E TÍTULOS');
    expect(m.localUf).toBe('SP');
    expect(m.localCity).toBe('Araçatuba');
    expect(m.payer.personType).toBe('PJ');
    expect(m.titles[0]!.documentNumber).toBe('12');
  });

  it('não gera declaração sem título nem sem documento do pagador', () => {
    expect(() => buildAnuenciaModel({ company: {}, payer: { document: '41111580000171' }, titles: [] })).toThrow(/título/);
    expect(() => buildAnuenciaModel({ company: {}, payer: { document: '' }, titles: [{ documentNumber: '1', amount: 1, ourNumber: '', issueDate: '2026-01-01', dueDate: '2026-01-02' }] })).toThrow(/CPF ou CNPJ/);
  });
});
