import { componentGroups, componentLabel, legacyOptions, type Component, type ComponentKind, type Snapshot, type Theme } from './model';
import { Dialog, Feedback, Symbol } from './ui';

export type SettingsPane = 'appearance' | 'components';
export type Installation = { id: string; busy: boolean; error?: string; notice?: string };

export function availableComponents(snapshot: Snapshot) {
  const inUse = new Set(snapshot.projects.flatMap(({ project }) => {
    const options = project.options ?? legacyOptions;
    return [options.web, options.php, options.database];
  }));
  return snapshot.components.filter((item) => item.bundled || item.installed || item.id === 'nginx' || item.id.includes('@') || inUse.has(item.id));
}

function ComponentRow({ item, progress, disabled, install, showLog }: {
  item: Component; progress?: Installation; disabled: boolean; install: () => void; showLog: () => void;
}) {
  const status = item.bundled
    ? (item.installed ? 'Included with RAVP' : 'Missing from RAVP')
    : item.installed ? 'Installed via Homebrew' : undefined;
  return <div className="component-row">
    <div className="component-summary">
      <div>
        <strong>{componentLabel(item)}</strong>
        {status && <small>{status}</small>}
        {item.id === 'caddy' && <p>Provides local HTTPS for all web servers.</p>}
      </div>
      {!item.installed && !item.bundled && <button type="button" disabled={disabled || progress?.busy} onClick={install}
        aria-label={`Install ${componentLabel(item)}`}>{progress?.busy ? 'Installing…' : progress?.error ? 'Retry' : 'Install'}</button>}
    </div>
    {progress && <div className="install-result">
      <Feedback error={progress.error} busy={progress.busy ? 'Homebrew is installing this component…' : undefined} notice={progress.notice} />
      {progress.error && <button className="ghost" onClick={showLog}>Open Installation Log</button>}
    </div>}
  </div>;
}

export function Settings({ snapshot, pane, setPane, theme, setTheme, installation, busy, onClose, install, showLog, openHomebrew }: {
  snapshot: Snapshot; pane: SettingsPane; setPane: (value: SettingsPane) => void; theme: Theme; setTheme: (value: Theme) => void;
  installation: Installation | null; busy: boolean; onClose: () => void;
  install: (item: Component) => void; showLog: (item: Component) => void; openHomebrew: () => void;
}) {
  const components = availableComponents(snapshot);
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
        {!snapshot.homebrew && <div className="settings-note">
          <p>Homebrew is needed to install additional versions.</p>
          <button type="button" onClick={openHomebrew}>Get Homebrew <Symbol name="open" /></button>
        </div>}
        {(Object.keys(componentGroups) as ComponentKind[]).map((kind) => <section key={kind} className="component-group">
          <h3>{kind === 'php' ? 'PHP' : kind === 'web' ? 'Web Servers' : 'Databases'}</h3>
          <div className="panel">
            {components.filter((item) => item.kind === kind).map((item) => <ComponentRow key={item.id} item={item}
              progress={installation?.id === item.id ? installation : undefined} disabled={busy || !snapshot.homebrew}
              install={() => install(item)} showLog={() => showLog(item)} />)}
          </div>
        </section>)}
      </>}
    </div>
  </Dialog>;
}
