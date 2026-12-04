import { useEffect, useEffectEvent, useRef, useState, type FormEvent } from 'react';
import { createRoot } from 'react-dom/client';
import icon from './assets/ravp.png';
import { InstanceForm } from './instance-form';
import { Settings, type Installation, type SettingsPane } from './settings';
import { bridge, componentLabel, defaultOptions, errorMessage, fromFolder, hostFor, invoke, legacyOptions, nameFromFolder,
  type Component, type DatabaseEdit, type Draft, type Instance, type InstanceView, type Snapshot, type Theme } from './model';
import { CopyButton, Dialog, Feedback, Field, Symbol } from './ui';
import './style.scss';

const empty: Snapshot = { projects: [], components: [], homebrew: false, defaults: defaultOptions };
const startMessage = 'Starting instance… Approve the macOS prompt if it appears.';
const catalogMessage = 'Checking Homebrew…';
type Action = 'start' | 'stop' | 'trust' | 'open' | 'logs' | 'showFolder' | 'archive' | 'restore';
type Editor = { draft: Draft; id?: string; nameEdited?: boolean; hostEdited?: boolean };

function App() {
  const [snapshot, setSnapshot] = useState(empty);
  const [loaded, setLoaded] = useState(!bridge);
  const [theme, setTheme] = useState<Theme>('system');
  const [selected, setSelected] = useState('');
  const [showArchive, setShowArchive] = useState(false);
  const [editor, setEditor] = useState<Editor | null>(null);
  const [settings, setSettings] = useState<SettingsPane | null>(null);
  const [installation, setInstallation] = useState<Installation | null>(null);
  const [catalogError, setCatalogError] = useState('');
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const pending = useRef(false);
  const instances = snapshot.projects.filter(({ project }) => !project.archived);
  const archived = snapshot.projects.filter(({ project }) => project.archived);
  const active = instances.find(({ project }) => project.id === selected) ?? instances[0];
  const editing = snapshot.projects.find(({ project }) => project.id === editor?.id)?.project;

  function nameOf(id: string) {
    const item = snapshot.components.find((component) => component.id === id);
    if (!item) return id;
    return componentLabel(item) + (item.installed ? '' : ' · Not installed');
  }

  useEffect(() => {
    if (!bridge || busy) return;
    let mounted = true;
    let refreshing = false;
    async function refresh() {
      if (document.hidden || refreshing || pending.current) return;
      refreshing = true;
      try {
        const result = await invoke<Snapshot>('snapshot');
        if (mounted && !pending.current) {
          setSnapshot(result);
          setLoaded(true);
        }
      } catch (reason) {
        if (mounted) setError(errorMessage(reason));
      } finally { refreshing = false; }
    }
    void refresh();
    const interval = window.setInterval(() => void refresh(), 5000);
    return () => { mounted = false; window.clearInterval(interval); };
  }, [busy]);

  useEffect(() => {
    if (bridge) {
      void invoke<Theme>('appearance').then(setTheme, (reason: unknown) => setError(errorMessage(reason)));
    } else {
      const saved = window.localStorage.getItem('ravp-theme');
      if (saved === 'dark' || saved === 'light') setTheme(saved);
    }
  }, []);

  useEffect(() => { document.documentElement.dataset.theme = theme; }, [theme]);

  async function changeTheme(value: Theme) {
    try {
      if (bridge) setTheme(await invoke<Theme>('appearance', { value }));
      else {
        window.localStorage.setItem('ravp-theme', value);
        setTheme(value);
      }
    } catch (reason) { setError(errorMessage(reason)); }
  }

  async function perform(label: string, operation: () => Promise<void>, reportError: (message: string) => void = setError) {
    if (pending.current) return;
    pending.current = true;
    reportError('');
    setNotice('');
    setBusy(label);
    try { await operation(); }
    catch (reason) { reportError(errorMessage(reason)); }
    finally { pending.current = false; setBusy(''); }
  }

  function chooseInstance(id: string) {
    setSelected(id);
    setShowArchive(false);
    setError('');
    setNotice('');
  }

  function newInstance() {
    if (!loaded || settings || editor) return;
    void perform('Choosing a folder…', async () => {
      const folder = await invoke<string>('pickFolder');
      if (folder) setEditor({ draft: fromFolder(folder, snapshot) });
    });
  }

  const menuNewInstance = useEffectEvent(newInstance);
  useEffect(() => {
    function menuSettings() { setSettings((current) => current ?? 'appearance'); }
    function menuCreate() { menuNewInstance(); }
    window.addEventListener('ravp:settings', menuSettings);
    window.addEventListener('ravp:new-instance', menuCreate);
    return () => {
      window.removeEventListener('ravp:settings', menuSettings);
      window.removeEventListener('ravp:new-instance', menuCreate);
    };
  }, []);

  function editInstance(instance: Instance) {
    const { name, folder, host, port, kind, php, options } = instance;
    setError('');
    setNotice('');
    setEditor({ id: instance.id, draft: { name, folder, host, port, kind, php, options: options ?? legacyOptions } });
  }

  function closeEditor() {
    if (busy) return;
    setEditor(null);
    setError('');
  }

  function changeDraft(current: Editor, draft: Draft, field?: 'name' | 'host') {
    const hostEdited = current.hostEdited || field === 'host';
    const host = field === 'name' && !current.id && !hostEdited ? hostFor(draft.name, snapshot.projects) : draft.host;
    setEditor({ ...current, draft: { ...draft, host }, nameEdited: current.nameEdited || field === 'name', hostEdited });
  }

  function changeFolder(current: Editor) {
    void perform('Choosing a folder…', async () => {
      const folder = await invoke<string>('pickFolder', { folder: current.draft.folder });
      if (!folder || folder === current.draft.folder) return;
      const name = current.id || current.nameEdited ? current.draft.name : nameFromFolder(folder);
      const host = current.id || current.hostEdited ? current.draft.host : hostFor(name, snapshot.projects);
      setEditor({ ...current, draft: { ...current.draft, folder, name, host } });
    });
  }

  function save(current: Editor) {
    void perform(current.id ? 'Saving changes…' : current.draft.kind === 'wordpress' ? 'Installing WordPress…' : 'Adding instance…', async () => {
      if (current.id) {
        setSnapshot(await invoke<Snapshot>('editProject', { id: current.id, draft: current.draft }));
        setEditor(null);
        return;
      }
      const created = await invoke<{ id: string; snapshot: Snapshot }>('create', current.draft);
      setSnapshot(created.snapshot);
      chooseInstance(created.id);
      setEditor(null);
      setBusy(startMessage);
      setSnapshot(await invoke<Snapshot>('start', { id: created.id }));
    });
  }

  function action(method: Action, id: string) {
    const labels: Record<Action, string> = {
      start: startMessage, stop: 'Stopping instance…', trust: 'Waiting for macOS certificate approval…', open: 'Opening browser…',
      logs: 'Opening logs…', showFolder: 'Showing folder…', archive: 'Archiving instance…', restore: 'Restoring instance…',
    };
    void perform(labels[method], async () => {
      setSnapshot(await invoke<Snapshot>(method, { id }));
      if (method === 'trust') setSnapshot(await invoke<Snapshot>('open', { id }));
      if (method === 'restore') chooseInstance(id);
      if (method === 'archive') setNotice('Instance moved to Archive.');
    });
  }

  function changeDatabase(data: DatabaseEdit, onSave: () => void, onError: (message: string) => void) {
    void perform('Saving database credentials…', async () => {
      setSnapshot(await invoke<Snapshot>('changeDatabase', data));
      onSave();
    }, onError);
  }

  function refreshComponents() {
    void perform(catalogMessage, async () => { setSnapshot(await invoke<Snapshot>('refreshComponents')); }, setCatalogError);
  }

  function install(item: Component) {
    const operation = item.change?.action;
    if (!operation) return;
    const verb = { install: 'Installing', update: 'Updating', switchSource: 'Switching' }[operation];
    void perform(`${verb} ${componentLabel(item)}…`, async () => {
      setInstallation({ id: item.id, action: operation, busy: true });
      try {
        const result = await invoke<Snapshot>('install', { formula: item.id });
        setSnapshot(result);
        const installed = result.components.find(({ id }) => id === item.id);
        const status = { install: 'installed', update: 'updated', switchSource: 'now uses Homebrew' }[operation];
        setInstallation({ id: item.id, action: operation, busy: false, notice: `${componentLabel(installed ?? item)} ${status}.` });
      } catch (reason) {
        setInstallation({ id: item.id, action: operation, busy: false, error: errorMessage(reason) });
      }
    });
  }

  return <div className="shell">
    <aside className="sidebar">
      <div className="brand"><img src={icon} width="36" height="36" alt="" /><strong>RAVP</strong></div>
      <div className="sidebar-heading">
        <h2>Server Instances</h2>
        <button className="ghost icon-button" title="New Server Instance (⌘N)" aria-label="New Server Instance" disabled={!!busy || !loaded}
          onClick={newInstance}><Symbol name="plus" /></button>
      </div>
      <nav className="instances" aria-label="Server instances">
        {instances.map(({ project, running }) => <button key={project.id} type="button" className="instance-nav"
          aria-current={!showArchive && project.id === active?.project.id ? 'true' : undefined}
          disabled={!!busy} onClick={() => chooseInstance(project.id)}>
          <span className="nav-icon"><Symbol name="server" /></span>
          <span className="instance-nav-text"><strong>{project.name}</strong><small>{project.host}</small></span>
          <span className={`status-dot ${running ? 'running' : ''}`} role="img" aria-label={running ? 'Running' : 'Stopped'} />
        </button>)}
      </nav>
      <div className="sidebar-footer">
        {archived.length > 0 && <button className="sidebar-action" aria-current={showArchive ? 'true' : undefined} disabled={!!busy}
          onClick={() => { setShowArchive(true); setError(''); setNotice(''); }}><Symbol name="archive" />Archive</button>}
        <button className="sidebar-action" title="Settings (⌘,)" onClick={() => setSettings('appearance')}>
          <Symbol name="settings" />Settings<span className="shortcut" aria-hidden="true">⌘,</span>
        </button>
      </div>
    </aside>

    <main className="main">
      <div className={`content ${!active && !showArchive ? 'empty-content' : ''}`}>
        {!editor && <Feedback error={error} busy={busy} notice={notice} />}
        {!loaded ? <div className="empty"><p>Loading instances…</p></div>
          : showArchive ? <>
            <h1>Archive</h1>
            {archived.length ? <div className="panel archive-list">
              {archived.map(({ project, address }) => <div className="archive-row" key={project.id}>
                <div><strong>{project.name}</strong><small>{address}</small></div>
                <div className="actions">
                  <button disabled={!!busy} onClick={() => editInstance(project)}>Settings…</button>
                  <button disabled={!!busy} onClick={() => action('restore', project.id)}>Restore</button>
                </div>
              </div>)}
            </div> : <p>No archived instances.</p>}
          </> : active ? <InstanceDetails key={active.project.id} item={active} busy={!!busy} feedback={busy}
            action={action} nameOf={nameOf} edit={() => editInstance(active.project)} changeDatabase={changeDatabase} />
            : <div className="empty">
              <img src={icon} width="124" height="124" alt="" />
              <h1>Add your first instance</h1>
              <p>Choose a folder to run it with PHP at a local HTTPS address.</p>
              <button className="primary" disabled={!!busy} onClick={newInstance}><Symbol name="folder" />Choose Folder…</button>
            </div>}
      </div>
    </main>

    {settings ? <Settings snapshot={snapshot} pane={settings} setPane={setSettings} theme={theme}
      setTheme={(value) => void changeTheme(value)} installation={installation} busy={!!busy}
      onClose={() => setSettings(null)} install={install}
      refresh={refreshComponents} catalogBusy={busy === catalogMessage} catalogError={catalogError}
      showLog={(item) => { void invoke('installLog', { formula: item.id }).catch((reason: unknown) => setError(errorMessage(reason))); }}
      openHomebrew={() => { void invoke('openHomebrew', { permissions: !!snapshot.homebrewPermissionProblem })
        .catch((reason: unknown) => setError(errorMessage(reason))); }} />
      : editor && <InstanceForm draft={editor.draft} editing={editing} snapshot={snapshot} busy={busy} error={error}
        onChange={(draft, field) => changeDraft(editor, draft, field)} onClose={closeEditor} pickFolder={() => changeFolder(editor)}
        openComponents={() => setSettings('components')} save={() => save(editor)} />}
  </div>;
}

function InstanceDetails({ item, busy, feedback, action, nameOf, edit, changeDatabase }: {
  item: InstanceView; busy: boolean; feedback: string; action: (method: Action, id: string) => void;
  nameOf: (id: string) => string; edit: () => void;
  changeDatabase: (data: DatabaseEdit, onSave: () => void, onError: (message: string) => void) => void;
}) {
  const { project, address, running, trusted } = item;
  const [dialog, setDialog] = useState<'credentials' | 'trust' | 'archive' | null>(null);
  const [credentialsError, setCredentialsError] = useState('');
  const actionsMenu = useRef<HTMLDetailsElement>(null);
  const options = project.options ?? legacyOptions;
  const db = project.database;
  const request = (method: Action) => action(method, project.id);

  useEffect(() => {
    const menu = actionsMenu.current;
    if (!menu) return;
    const closeOnOutsideClick = (event: MouseEvent) => {
      if (menu.open && event.target instanceof Node && !menu.contains(event.target)) menu.open = false;
    };
    const closeOnEscape = (event: KeyboardEvent) => {
      if (event.key !== 'Escape' || event.defaultPrevented || !menu.open) return;
      event.preventDefault();
      const restoreFocus = menu.contains(document.activeElement);
      menu.open = false;
      if (restoreFocus) menu.querySelector('summary')?.focus();
    };
    document.addEventListener('click', closeOnOutsideClick);
    document.addEventListener('keydown', closeOnEscape);
    return () => {
      document.removeEventListener('click', closeOnOutsideClick);
      document.removeEventListener('keydown', closeOnEscape);
    };
  }, []);

  function open() {
    if (trusted) request('open');
    else setDialog('trust');
  }

  function saveCredentials(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const password = String(form.get('password'));
    changeDatabase({ id: project.id, name: String(form.get('name')), user: String(form.get('user')),
      ...(password ? { password } : {}) }, () => setDialog(null), setCredentialsError);
  }

  return <>
    <div className="instance-header">
      <div className="instance-title">
        <span className="glyph title-glyph"><Symbol name="server" /></span>
        <div>
          <h1>{project.name}</h1>
          <div className="instance-status"><span className={`status-dot ${running ? 'running' : ''}`} />{running ? 'Running' : 'Stopped'}
            {project.kind === 'wordpress' && <span className="instance-type">WordPress</span>}</div>
        </div>
      </div>
      <div className="actions">
        <button disabled={busy} className={running ? '' : 'primary'} onClick={() => request(running ? 'stop' : 'start')}>
          <Symbol name={running ? 'stop' : 'play'} />{running ? 'Stop' : 'Start'}
        </button>
        <details className="instance-menu" ref={actionsMenu}>
          <summary className="icon-button" title="Instance Actions" aria-label="Instance Actions"><Symbol name="more" /></summary>
          <div className="menu-options" onClick={(event) => { event.currentTarget.closest('details')!.open = false; }}>
            <button disabled={busy} onClick={edit}>Instance Settings…</button>
            <button disabled={busy} onClick={() => request('logs')}>Open Logs</button>
            <button disabled={busy} onClick={() => setDialog('archive')}>Archive Instance…</button>
          </div>
        </details>
      </div>
    </div>

    <section className="address-panel" aria-labelledby="address-label">
      <div className="address-text"><h2 id="address-label">Local Address</h2>
        <div className="address-value"><code>{address}</code><CopyButton value={address} label="Copy Local Address" /></div>
      </div>
      <button className={running ? 'primary' : undefined} disabled={busy || !running} onClick={open}>
        Open in Browser <Symbol name="open" />
      </button>
    </section>

    <div className="detail-grid">
      <section className="panel detail" aria-labelledby="server-label">
        <header className="detail-title"><span className="glyph"><Symbol name="folder" /></span><h2 id="server-label">Server</h2></header>
        <dl>
          <div><dt>Folder</dt><dd className="path-value"><span title={project.folder}>{project.folder}</span>
            <button className="ghost icon-button" title="Show in Finder" aria-label="Show in Finder" disabled={busy}
              onClick={() => request('showFolder')}><Symbol name="open" /></button></dd></div>
          <div><dt>Web Server</dt><dd>{nameOf(options.web)}</dd></div>
          <div><dt>PHP</dt><dd>{project.php ? nameOf(options.php) : 'Static files only'}</dd></div>
        </dl>
      </section>
      <section className="panel detail" aria-labelledby="database-label">
        <header className="detail-title"><span className="glyph"><Symbol name="database" /></span><h2 id="database-label">Database</h2>
          {db && <button className="ghost detail-action" disabled={busy}
            onClick={() => { setCredentialsError(''); setDialog('credentials'); }}>Edit Credentials…</button>}
        </header>
        {db ? <dl>
          <div><dt>Version</dt><dd>{nameOf(options.database)}</dd></div>
          <div><dt>Database</dt><dd><code>{db.name}</code></dd></div>
          <div><dt>Username</dt><dd><code>{db.user}</code></dd></div>
          {item.socket && <div><dt>Unix Socket</dt><dd className="path-value"><code title={item.socket}>{item.socket}</code>
            <CopyButton value={item.socket} label="Copy Unix Socket Path" /></dd></div>}
        </dl> : <p>No database configured.</p>}
      </section>
    </div>

    {dialog === 'credentials' && db && <Dialog title="Database Credentials" onClose={() => { if (!busy) setDialog(null); }}>
      <form onSubmit={saveCredentials}>
        <div className="dialog-body">
          <Feedback error={credentialsError} busy={feedback} />
          <fieldset className="form-fields" disabled={busy}>
            <div className="form-grid">
              <Field label="Database Name"><input name="name" defaultValue={db.name} required /></Field>
              <Field label="Username"><input name="user" defaultValue={db.user} required /></Field>
            </div>
            <Field label="New Password"><input type="password" name="password" autoComplete="new-password" placeholder="Leave blank to keep current password" /></Field>
            <p>Changing the database name copies its contents and keeps the original as a backup.</p>
          </fieldset>
        </div>
        <footer className="dialog-actions">
          <button type="button" disabled={busy} onClick={() => setDialog(null)}>Cancel</button>
          <button type="submit" className="primary" disabled={busy}>Save Credentials</button>
        </footer>
      </form>
    </Dialog>}
    {dialog === 'trust' && <Dialog title="Allow Local HTTPS" onClose={() => setDialog(null)}>
      <div className="dialog-body"><p>Trust the RAVP certificate in macOS to open local HTTPS addresses without a browser warning.</p></div>
      <footer className="dialog-actions">
        <button onClick={() => setDialog(null)}>Cancel</button>
        <button className="primary" onClick={() => { setDialog(null); request('trust'); }}>Trust &amp; Open</button>
      </footer>
    </Dialog>}
    {dialog === 'archive' && <Dialog title={`Archive ${project.name}?`} onClose={() => setDialog(null)}>
      <div className="dialog-body"><p>The instance stops and moves to Archive. You can restore it with its folder and database.</p></div>
      <footer className="dialog-actions">
        <button onClick={() => setDialog(null)}>Cancel</button>
        <button className="primary" onClick={() => { setDialog(null); request('archive'); }}>Archive Instance</button>
      </footer>
    </Dialog>}
  </>;
}

createRoot(document.getElementById('root')!).render(<App />);
