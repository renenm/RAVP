import { componentGroups, componentLabel, type Component, type ComponentChange, type ComponentKind, type Snapshot, type Theme } from './model';
import { Dialog, Feedback, Symbol } from './ui';

export type SettingsPane = 'appearance' | 'components';
export type Installation = { id: string; action: ComponentChange['action']; busy: boolean; error?: string; notice?: string };

const actionLabels = { install: 'Install', update: 'Update', switchSource: 'Use Homebrew' };
const progressLabels = { install: 'Installing…', update: 'Updating…', switchSource: 'Switching…' };

function ComponentRow({ item, progress, disabled, canWriteHomebrew, install, showLog }: {
  item: Component; progress?: Installation; disabled: boolean; canWriteHomebrew: boolean; install: () => void; showLog: () => void;
}) {
  const { change } = item;
  const source = item.bundled ? 'RAVP' : 'Homebrew';
  const status = item.installed ? 'Installed' : 'Not installed';
  const release = change?.target.release;
  return <div className="component-row">
    <div className="component-summary">
      <div>
        <strong>{componentLabel(item)}</strong>
        <small>{status} · {source}{!item.bundled && item.formula ? ` · ${item.formula}` : ''}</small>
        {item.retired && <small>Outside the current Homebrew catalog</small>}
        {item.id === 'caddy' && <p>Provides local HTTPS for all web servers.</p>}
        {change?.action === 'update' && <p>Available update {release}{change.target.revision > 0 ? ` (${change.target.revision})` : ''}</p>}
        {change?.action === 'switchSource' && <p>Homebrew {release} · {change.formula}</p>}
        {change?.reason && <p>{change.reason}</p>}
      </div>
      {change && <button type="button" disabled={disabled || !!change.reason || (change.needsHomebrewWrite && !canWriteHomebrew)} onClick={install}
        aria-label={`${actionLabels[change.action]} ${componentLabel(item)}`}>{progress?.busy ? progressLabels[progress.action] :
          progress?.error ? 'Retry' : actionLabels[change.action]}</button>}
    </div>
    {progress && <div className="install-result">
      <Feedback error={progress.error} busy={progress.busy ? `${progressLabels[progress.action]} This may take a few minutes.` : undefined} notice={progress.notice} />
      {progress.error && <button className="ghost" onClick={showLog}>Open Installation Log</button>}
    </div>}
  </div>;
}

export function Settings({ snapshot, pane, setPane, theme, setTheme, installation, busy, onClose, install, showLog, openHomebrew,
  refresh, catalogBusy, catalogError }: {
  snapshot: Snapshot; pane: SettingsPane; setPane: (value: SettingsPane) => void; theme: Theme; setTheme: (value: Theme) => void;
  installation: Installation | null; busy: boolean; onClose: () => void;
  install: (item: Component) => void; showLog: (item: Component) => void; openHomebrew: () => void;
  refresh: () => void; catalogBusy: boolean; catalogError: string;
}) {
  const { homebrew, homebrewPermissionProblem, catalogCheckedAt, components } = snapshot;
  const canWriteHomebrew = homebrew && !homebrewPermissionProblem;
  const lastCheck = catalogCheckedAt && new Date(catalogCheckedAt).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
  function row(item: Component) {
    return <ComponentRow key={item.id} item={item} progress={installation?.id === item.id ? installation : undefined}
      disabled={busy} canWriteHomebrew={canWriteHomebrew} install={() => install(item)} showLog={() => showLog(item)} />;
  }
  return <Dialog title="Settings" onClose={onClose} wide>
    <div className="settings-nav" aria-label="Settings categories">
      <button aria-pressed={pane === 'appearance'} onClick={() => setPane('appearance')}>Appearance</button>
      <button aria-pressed={pane === 'components'} onClick={() => setPane('components')}>Components</button>
    </div>
    <div className="dialog-body settings-body">
      {pane === 'appearance' ? <>
        <div className="appearance-options" aria-label="Appearance">
          {(['system', 'light', 'dark'] as const).map((value) => <button key={value} type="button" aria-pressed={theme === value}
            onClick={() => setTheme(value)}>
            <span className={`appearance-preview ${value}`} aria-hidden="true"><i /><i /></span>
            <span>{value === 'system' ? 'System' : value === 'light' ? 'Light' : 'Dark'}</span>
          </button>)}
        </div>
        <section className="update-info">
          <h3>Manual Updates</h3>
          <p>Quit RAVP and replace it in Applications. Your instances, databases and settings are stored separately.</p>
        </section>
      </> : <>
        <div className="component-toolbar">
          <div><h3>Homebrew Catalog</h3><small>{lastCheck ? `Last checked ${lastCheck}` : 'Check for component versions and updates.'}</small></div>
          <button type="button" disabled={busy} onClick={refresh}>{catalogBusy ? 'Checking…' : 'Check for Updates'}</button>
        </div>
        <Feedback error={catalogError} busy={catalogBusy ? 'Refreshing the official Homebrew catalog…' : undefined} />
        {!canWriteHomebrew && <div className="settings-note">
          <p>{homebrewPermissionProblem ?? 'Install Homebrew to add or update individual components.'}</p>
          <button type="button" onClick={openHomebrew}>{homebrew ? 'Homebrew Help' : 'Get Homebrew'} <Symbol name="open" /></button>
        </div>}
        {(Object.keys(componentGroups) as ComponentKind[]).map((kind) => {
          const current = components.filter((item) => item.kind === kind && (item.installed || item.bundled));
          const other = components.filter((item) => item.kind === kind && !item.installed && !item.bundled);
          return <section key={kind} className="component-group">
            <h3>{kind === 'php' ? 'PHP' : kind === 'web' ? 'Web Servers' : 'Databases'}</h3>
            {current.length > 0 && <div className="panel">{current.map(row)}</div>}
            {other.length > 0 && <details className="component-versions">
              <summary><Symbol name="chevron" />Other Versions</summary>
              <div className="panel">{other.map(row)}</div>
            </details>}
          </section>;
        })}
      </>}
    </div>
  </Dialog>;
}
