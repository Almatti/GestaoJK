import { useEffect } from 'react';
import { useRouteError } from 'react-router';
import { RefreshCw } from 'lucide-react';
import { Button } from '@/components/ui/Button';

const STALE = /Failed to fetch dynamically imported module|Importing a module script failed|ChunkLoadError|Loading chunk/i;
const FLAG = 'jk-chunk-reloaded';

/**
 * Página aberta de uma versão anterior do app: o arquivo da tela não existe mais após uma atualização.
 * Recarrega uma vez automaticamente; se persistir, mostra o botão de recarregar (sem erro técnico).
 */
export function ChunkErrorFallback() {
  const error = useRouteError();
  const message = error instanceof Error ? error.message : String(error ?? '');
  const stale = STALE.test(message);

  useEffect(() => {
    if (!stale) return;
    try {
      if (!sessionStorage.getItem(FLAG)) {
        sessionStorage.setItem(FLAG, '1');
        window.location.reload();
      }
    } catch {
      window.location.reload();
    }
  }, [stale]);

  if (!stale) {
    return (
      <div className="flex min-h-screen items-center justify-center p-6 text-center">
        <div className="space-y-3">
          <p className="font-semibold text-cocoa-900">Não foi possível abrir esta tela.</p>
          <p className="text-sm text-cocoa-700">Tente recarregar. Se continuar, avise o administrador.</p>
          <Button onClick={() => window.location.reload()}>Recarregar</Button>
        </div>
      </div>
    );
  }
  return (
    <div className="flex min-h-screen items-center justify-center p-6 text-center">
      <div className="space-y-3">
        <p className="font-semibold text-cocoa-900">Atualizando o aplicativo…</p>
        <p className="text-sm text-cocoa-700">Uma nova versão foi publicada. Toque abaixo para carregar a versão atual.</p>
        <Button icon={<RefreshCw className="size-4" aria-hidden />} onClick={() => { try { sessionStorage.removeItem(FLAG); } catch { /* ignore */ } window.location.reload(); }}>Recarregar</Button>
      </div>
    </div>
  );
}
