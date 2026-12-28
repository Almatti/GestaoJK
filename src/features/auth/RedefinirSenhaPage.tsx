import { useState } from 'react';
import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { Link } from 'react-router';
import { getDataClient } from '@/data/client';
import { Button } from '@/components/ui/Button';
import { TextInput } from '@/components/ui/Form';
import { Alert, friendlyError } from '@/components/ui/Feedback';
import { Logo } from '@/components/layout/Logo';
import { useAuth } from '@/features/auth/AuthContext';

const schema = z
  .object({
    password: z.string().min(8, 'Use pelo menos 8 caracteres'),
    confirm: z.string(),
  })
  .refine((v) => v.password === v.confirm, { path: ['confirm'], message: 'As senhas não conferem' });

// Página pública: o link do e-mail abre uma sessão temporária de recuperação. Aqui a pessoa define a nova senha.
export function RedefinirSenhaPage() {
  const client = getDataClient();
  const { loading, user } = useAuth();
  const [error, setError] = useState<string | null>(null);
  const [done, setDone] = useState(false);
  const form = useForm<z.infer<typeof schema>>({ resolver: zodResolver(schema), defaultValues: { password: '', confirm: '' } });

  const onSubmit = form.handleSubmit(async ({ password }) => {
    setError(null);
    try {
      await client.auth.updatePassword(password);
      setDone(true);
    } catch (e) {
      setError(friendlyError(e));
    }
  });

  return (
    <div className="grid min-h-dvh place-items-center px-4 py-10">
      <div className="w-full max-w-[420px] animate-rise">
        <div className="mb-6 flex justify-center"><Logo /></div>
        <div className="surface rounded-[28px] p-7">
          <h1 className="text-2xl font-extrabold">Redefinir senha</h1>
          {loading ? null : !user ? (
            <div className="mt-4 space-y-4">
              <Alert tone="warning" title="Link inválido ou expirado">Peça um novo link de redefinição na tela de entrada.</Alert>
              <Link to="/" className="block text-center text-sm font-medium text-tangerine-900 hover:underline">Voltar ao login</Link>
            </div>
          ) : done ? (
            <div className="mt-4 space-y-4">
              <Alert tone="success" title="Senha redefinida">Agora você já pode usar a nova senha para entrar.</Alert>
              <Link to="/" className="block text-center text-sm font-medium text-tangerine-900 hover:underline">Ir para o sistema</Link>
            </div>
          ) : (
            <>
              <p className="mt-1 text-sm text-cocoa-700">Escolha uma nova senha com pelo menos 8 caracteres.</p>
              {error && <div className="mt-4"><Alert tone="danger">{error}</Alert></div>}
              <form onSubmit={onSubmit} className="mt-5 space-y-4" noValidate>
                <TextInput label="Nova senha" type="password" autoComplete="new-password" required error={form.formState.errors.password?.message} {...form.register('password')} />
                <TextInput label="Confirme a nova senha" type="password" autoComplete="new-password" required error={form.formState.errors.confirm?.message} {...form.register('confirm')} />
                <Button type="submit" className="w-full justify-center" size="lg" loading={form.formState.isSubmitting}>Salvar nova senha</Button>
              </form>
            </>
          )}
        </div>
      </div>
    </div>
  );
}
