import { useEffect, useRef, useState, type ReactNode } from 'react';
import { bridge, invoke } from './model';

type SymbolName = 'plus' | 'settings' | 'server' | 'archive' | 'folder' | 'open' | 'play' | 'stop' | 'copy' | 'database' | 'close' | 'chevron' | 'more' | 'check';

export function Symbol({ name }: { name: SymbolName }) {
  return <span aria-hidden="true" className={`symbol symbol-${name}`} />;
}

export function Field({ label, children }: { label: string; children: ReactNode }) {
  return <label className="field"><span>{label}</span>{children}</label>;
}

export function Feedback({ error, busy, notice }: { error?: string; busy?: string; notice?: string }) {
  if (error) return <div className="feedback failure" role="alert">{error}</div>;
  if (busy) return <div className="feedback" role="status"><span className="spinner" />{busy}</div>;
  if (notice) return <div className="feedback" role="status"><Symbol name="check" />{notice}</div>;
  return null;
}

export function Dialog({ title, children, onClose, wide }: { title: string; children: ReactNode; onClose: () => void; wide?: boolean }) {
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const element = dialog.current;
    element?.showModal();
    return () => { element?.close(); };
  }, []);
  return <dialog ref={dialog} className={wide ? 'dialog wide' : 'dialog'} aria-label={title}
    onCancel={(event) => { event.preventDefault(); onClose(); }}>
    <header className="dialog-title">
      <h2>{title}</h2>
      <button className="icon-button ghost" type="button" title="Close" aria-label="Close" onClick={onClose}><Symbol name="close" /></button>
    </header>
    {children}
  </dialog>;
}

export function CopyButton({ value, label }: { value: string; label: string }) {
  const [copied, setCopied] = useState(false);
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    if (!copied && !failed) return;
    const timer = window.setTimeout(() => { setCopied(false); setFailed(false); }, 1800);
    return () => window.clearTimeout(timer);
  }, [copied, failed]);

  async function copy() {
    try {
      if (bridge) {
        if (!await invoke<boolean>('copy', { value })) throw new Error('Clipboard unavailable');
      } else {
        await navigator.clipboard.writeText(value);
      }
      setCopied(true);
    } catch { setFailed(true); }
  }

  return <>
    <button className="ghost icon-button" type="button" title={label} aria-label={label} onClick={() => void copy()}>
      <Symbol name={copied ? 'check' : 'copy'} />
    </button>
    <span className="sr-only" role="status">{copied ? 'Copied' : failed ? 'Could not copy' : ''}</span>
  </>;
}
