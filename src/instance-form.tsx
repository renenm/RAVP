import { componentGroups, componentLabel, type ComponentKind, type Draft, type Instance, type Snapshot } from './model';
import { Dialog, Feedback, Field, Symbol } from './ui';

export function InstanceForm({ draft, editing, snapshot, busy, error, onChange, onClose, pickFolder, openComponents, save }: {
  draft: Draft; editing?: Instance; snapshot: Snapshot; busy: string; error: string;
  onChange: (draft: Draft, field?: 'name' | 'host') => void;
  onClose: () => void; pickFolder: () => void; openComponents: () => void; save: () => void;
}) {
  const { options } = draft;
  const needsDatabase = !editing || !!editing.database;
  const selected = [options.web, ...(draft.php ? [options.php] : []), ...(needsDatabase ? [options.database] : [])];
  const missing = snapshot.components.filter((item) => selected.includes(item.id) && !item.installed);
  const lockedFolder = editing?.kind === 'wordpress';
  const canDisablePHP = !!editing && editing.kind !== 'wordpress';

  function componentSelect(kind: ComponentKind, fixed = false) {
    const choices = snapshot.components.filter((item) => item.kind === kind && (item.installed || item.id === options[kind]));
    const placeholder = !choices.some((item) => item.id === options[kind]);
    return <Field label={componentGroups[kind]}>
      <select value={kind === 'php' && !draft.php ? '' : options[kind]} disabled={fixed}
        onChange={(event) => {
          const value = event.target.value;
          if (kind === 'php' && value === '') onChange({ ...draft, php: false });
          else onChange({ ...draft, php: kind === 'php' || draft.php, options: { ...options, [kind]: value } });
        }}>
        {kind === 'php' && canDisablePHP && <option value="">Static files only</option>}
        {placeholder && <option value={options[kind]}>{snapshot.components.find(({ id }) => id === options[kind])?.name ?? 'Loading…'}</option>}
        {choices.map((item) => <option key={item.id} value={item.id}>
          {componentLabel(item)} · {item.installed ? (item.bundled ? 'RAVP' : 'Homebrew') : 'Not installed'}
        </option>)}
      </select>
    </Field>;
  }

  return <Dialog title={editing ? 'Instance Settings' : 'New Server Instance'} onClose={onClose} wide>
    <form onSubmit={(event) => { event.preventDefault(); save(); }}>
      <div className="dialog-body">
        <Feedback error={error} busy={busy} />
        <fieldset className="form-fields" disabled={!!busy}>
          <div className="folder-choice">
            <span className="glyph"><Symbol name="folder" /></span>
            <div className="folder-summary"><strong>{draft.folder.split('/').filter(Boolean).at(-1)}</strong>
              <span title={draft.folder}>{draft.folder}</span></div>
            {!lockedFolder && <button type="button" onClick={pickFolder}>Change Folder…</button>}
          </div>
          <div className="form-grid">
            <Field label="Name"><input required maxLength={80} value={draft.name}
              onChange={(event) => onChange({ ...draft, name: event.target.value }, 'name')} /></Field>
            <Field label="Local Hostname"><input required spellCheck={false} autoCapitalize="none" autoCorrect="off" value={draft.host}
              placeholder="my-site.test" onChange={(event) => onChange({ ...draft, host: event.target.value }, 'host')} /></Field>
          </div>
          {!editing && <label className="wordpress-choice">
            <input type="checkbox" checked={draft.kind === 'wordpress'}
              onChange={(event) => onChange({ ...draft, kind: event.target.checked ? 'wordpress' : 'existing' })} />
            <span><strong>Install WordPress</strong><small>Downloads WordPress into the selected folder. Choose an empty folder.</small></span>
          </label>}
          <details className="advanced">
            <summary><Symbol name="chevron" />Advanced</summary>
            <div className="advanced-fields">
              <div className="form-grid">
                <Field label="HTTPS Port"><select value={options.routing}
                  onChange={(event) => onChange({ ...draft, options: { ...options, routing: event.target.value as Draft['options']['routing'] } })}>
                  <option value="shared">Standard HTTPS (443)</option>
                  <option value="direct">Custom Port…</option>
                </select></Field>
                {options.routing === 'direct' && <Field label="Custom Port"><input type="number" min={1024} max={65535}
                  value={draft.port || ''} required onChange={(event) => onChange({ ...draft, port: Number(event.target.value) })} /></Field>}
                {componentSelect('web')}
                {componentSelect('php')}
                {needsDatabase && componentSelect('database', !!editing)}
              </div>
              {missing.length === 0 && <button className="ghost" type="button" onClick={openComponents}>Manage Components…</button>}
            </div>
          </details>
          {missing.length > 0 && <div className="settings-note">
            <p>{missing.map(componentLabel).join(', ')} {missing.length === 1 ? 'is' : 'are'} unavailable.</p>
            <button type="button" onClick={openComponents}>Components…</button>
          </div>}
        </fieldset>
      </div>
      <footer className="dialog-actions">
        <button type="button" disabled={!!busy} onClick={onClose}>Cancel</button>
        <button className="primary" type="submit" disabled={!!busy || (!editing && missing.length > 0)}>
          {editing ? 'Save Changes' : 'Add & Start'}
        </button>
      </footer>
    </form>
  </Dialog>;
}
