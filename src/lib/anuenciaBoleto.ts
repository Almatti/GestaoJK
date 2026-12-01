/**
 * Gera e baixa a declaração de anuência (modelo 30091) a partir de um boleto.
 * Dados da empresa (configurações), do cliente (cadastro) e do boleto. Sem assinatura digital.
 */
import { db } from '@/data/hooks';
import type { Row } from '@/data/types';
import { buildAnuenciaModel, type Address } from '@/domain/anuencia';
import { buildAnuenciaPdf, downloadPdf } from '@/lib/pdfAnuencia';

export async function generateAnuenciaForBoleto(boleto: Row, cartorio?: string | null): Promise<string> {
  const customerId = await customerIdOf(boleto);
  const [company, customer] = await Promise.all([
    db().list<Row>('company', { range: [0, 0] }),
    db().get<Row>('customers', customerId)
  ]);
  if (!customer) throw new Error('Cliente do boleto não encontrado.');
  const co = company.rows[0] ?? {};
  const model = buildAnuenciaModel({
    company: { legal_name: co.legal_name as string, document: co.document as string, state_registration: co.state_registration as string, address: co.address as Address },
    payer: {
      name: customer.name as string, document: customer.document as string,
      address: { street: customer.street as string, number: customer.number as string, complement: customer.complement as string, district: customer.district as string, city: customer.city as string, state: customer.state as string, cep: customer.cep as string }
    },
    titles: [{ documentNumber: String(boleto.document_number ?? ''), amount: Number(boleto.original_amount), ourNumber: String(boleto.our_number ?? ''), issueDate: String(boleto.issue_date), dueDate: String(boleto.due_date) }],
    cartorio: cartorio ?? null
  });
  const bytes = await buildAnuenciaPdf(model);
  const fileName = `Anuencia_boleto_${String(boleto.document_number ?? boleto.id)}.pdf`;
  downloadPdf(bytes, fileName);
  return fileName;
}

async function customerIdOf(boleto: Row): Promise<string> {
  const rec = await db().get<Row>('receivables', String(boleto.receivable_id), 'customer_id');
  const id = rec?.customer_id;
  if (!id) throw new Error('Este boleto não está ligado a um cliente.');
  return String(id);
}
