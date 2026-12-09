import { useState } from 'react';
import { useList, db, useInvalidateAll } from '@/data/hooks';
import type { Row } from '@/data/types';
import { Modal } from '@/components/ui/Overlay';
import { Button } from '@/components/ui/Button';
import { Checkbox, SelectInput, TextInput } from '@/components/ui/Form';
import { Alert, friendlyError } from '@/components/ui/Feedback';
import { useToast } from '@/components/ui/Toast';
import { todaySP } from '@/domain/dates';
import { formatReais } from '@/domain/money';

const value = (text: string) => Number(text.replace(',', '.')) || 0;

/** Preço do cliente com um valor de barril único para vários tamanhos (ex.: JK PILSEN 30 L e 50 L). */
export function SizeGroupPriceForm({ customerId, open, onClose }: { customerId: string; open: boolean; onClose: () => void }) {
  const toast = useToast();
  const invalidate = useInvalidateAll();
  const products = useList<Row>('products', { select: 'id,name', filters: [{ column: 'status', op: 'eq', value: 'ativo' }], order: [{ column: 'name', ascending: true }] });
  const kegs = useList<Row>('keg_sizes', { filters: [{ column: 'active', op: 'eq', value: true }], order: [{ column: 'liters', ascending: true }] });
  const [productId, setProductId] = useState('');
  const [kegIds, setKegIds] = useState<string[]>([]);
  const [price, setPrice] = useState('');
  const selectedLiters = (kegs.data?.rows ?? []).filter((k) => kegIds.includes(String(k.id))).map((k) => Number(k.liters));
  const [validFrom, setValidFrom] = useState(todaySP());
  const [validTo, setValidTo] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const toggle = (id: string) => setKegIds((cur) => (cur.includes(id) ? cur.filter((k) => k !== id) : [...cur, id]));

  const save = async () => {
    const value = Number(price.replace(',', '.'));
    if (!productId) return setError('Escolha o produto.');
    if (kegIds.length === 0) return setError('Marque ao menos um tamanho de barril.');
    if (!(value > 0)) return setError('Informe o preço por litro.');
    if (validTo && validTo < validFrom) return setError('A vigência final não pode ser anterior à inicial.');
    setSaving(true);
    try {
      await db().insert('customer_size_group_prices', {
        customer_id: customerId, product_id: productId, keg_size_ids: kegIds, price_per_liter: value, valid_from: validFrom, valid_to: validTo || null
      });
      invalidate();
      toast('Preço por grupo de tamanhos salvo.');
      setProductId(''); setKegIds([]); setPrice(''); setValidTo(''); setError(null);
      onClose();
    } catch (e) {
      setError(friendlyError(e));
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal open={open} onClose={onClose} title="Novo preço para grupo de tamanhos"
      description="Use quando o cliente paga o mesmo valor por litro em mais de um tamanho. O barril sai do litro × tamanho. Tamanhos com preço próprio continuam tendo prioridade."
      footer={<><Button variant="secondary" onClick={onClose}>Cancelar</Button><Button loading={saving} onClick={save}>Salvar</Button></>}>
      <div className="space-y-4">
        {error && <Alert tone="danger">{error}</Alert>}
        <SelectInput label="Produto" required value={productId} onChange={(e) => setProductId(e.target.value)} placeholder="Selecione…"
          options={(products.data?.rows ?? []).map((p) => ({ value: String(p.id), label: String(p.name) }))} />
        <div>
          <p className="mb-2 text-sm font-medium text-cocoa-800">Tamanhos do grupo <span className="text-tangerine-900">*</span></p>
          <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
            {(kegs.data?.rows ?? []).map((k) => (
              <Checkbox key={String(k.id)} label={String(k.label)} checked={kegIds.includes(String(k.id))} onChange={() => toggle(String(k.id))} />
            ))}
          </div>
          <p className="mt-2 text-xs text-cocoa-700">Todos os tamanhos marcados recebem o mesmo valor por litro.</p>
        </div>
        <TextInput label="Preço por litro (R$)" required inputMode="decimal" className="num" value={price} onChange={(e) => setPrice(e.target.value)} placeholder="0,00" hint={
          value(price) > 0 && selectedLiters.length > 0 ? `Barris: ${selectedLiters.map((l) => `${l} L = ${formatReais(value(price) * l)}`).join(' · ')}` : undefined} />
        <div className="grid grid-cols-2 gap-3">
          <TextInput label="Vigente a partir de" required type="date" value={validFrom} onChange={(e) => setValidFrom(e.target.value)} />
          <TextInput label="Vigente até" type="date" value={validTo} onChange={(e) => setValidTo(e.target.value)} />
        </div>
      </div>
    </Modal>
  );
}
