import { useEffect, useState, type FormEvent, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import './style.scss';

type Profile = 'existing' | 'staticSite' | 'wordpress';
type RuntimeKind = 'web' | 'php' | 'database';
type Runtime = { id: string; name: string; kind: RuntimeKind };
type ProjectOptions = {
  web: string;
  php: string;
  database: string;
  routing: 'shared' | 'direct';
  manageHosts: boolean;
};
type Project = {
  id: string;
  name: string;
  folder: string;
  host: string;
  port: number;
  kind: Profile;
  php: boolean;
  database?: { name: string; user: string };
  options?: ProjectOptions;
  archived?: boolean;
};
type ProjectView = { project: Project; address: string; running: boolean; socket?: string; logs: string };
type Snapshot = { projects: ProjectView[]; runtimes: Record<string, boolean>; runtimeChoices: Runtime[] };
type Draft = Omit<Project, 'id' | 'database' | 'options' | 'archived'> & { options: ProjectOptions };

declare global {
  interface Window {
    webkit?: { messageHandlers: { ravp?: { postMessage(message: unknown): Promise<unknown> } } };
  }
}

const nativeBridge = window.webkit?.messageHandlers.ravp;
const empty: Snapshot = { projects: [], runtimes: {}, runtimeChoices: [] };
const runtimeGroups: Record<RuntimeKind, string> = { web: 'Web servers', php: 'PHP', database: 'Databases' };
const kindNames = { existing: 'Existing project', staticSite: 'Static site', wordpress: 'WordPress' };
const legacyOptions: ProjectOptions = { web: 'caddy', php: 'php', database: 'mariadb', routing: 'direct', manageHosts: false };

function needsHostsEntry(host: string) {
  return host.includes('.') && !host.endsWith('.localhost');
}

function managedHost(project: Project | Draft | undefined) {
  const host = project?.host.trim().toLowerCase();
  return project?.options?.manageHosts && host && needsHostsEntry(host) ? host : undefined;
}

function invoke<T>(method: string, data?: object): Promise<T> {
  if (!nativeBridge) return Promise.reject(new Error('Run the RAVP macOS app to manage local services.'));
  return nativeBridge.postMessage({ method, data: data ?? {} }) as Promise<T>;
}

function App() {
  const [snapshot, setSnapshot] = useState(empty);
  const [page, setPage] = useState<'projects' | 'runtimes' | 'archived'>('projects');
  const [selected, setSelected] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const [editing, setEditing] = useState<string | null>(null);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const projects = snapshot.projects.filter(({ project }) => !project.archived);
  const archived = snapshot.projects.filter(({ project }) => project.archived);
  const active = projects.find(({ project }) => project.id === selected) ?? projects[0];
  const original = snapshot.projects.find(({ project }) => project.id === editing)?.project;
  const runtimeName = (id: string) => snapshot.runtimeChoices.find((runtime) => runtime.id === id)?.name ?? id;

  useEffect(() => {
    if (!nativeBridge || busy) return;
    let valid = true;
    let refreshing = false;
    const refresh = async () => {
      if (document.hidden || refreshing) return;
      refreshing = true;
      try {
        const result = await invoke<Snapshot>('snapshot');
        if (valid) setSnapshot(result);
      } catch (event) {
        if (valid) setError(String(event));
      } finally {
        refreshing = false;
      }
    };
    void refresh();
    const timer = window.setInterval(() => void refresh(), 5000);
    return () => { valid = false; window.clearInterval(timer); };
  }, [busy]);

  async function perform<T>(label: string, operation: () => Promise<T>, result: (value: T) => void | Promise<void>) {
    setBusy(label);
    setError('');
    setNotice('');
    try {
      await result(await operation());
    } catch (event) {
      setError(event instanceof Error ? event.message : String(event));
    } finally {
      setBusy('');
    }
  }

  function action(method: string, label: string, id: string, success?: string) {
    void perform(label, () => invoke<Snapshot>(method, { id }), (result) => {
      setSnapshot(result);
      if (success) setNotice(success);
    });
  }

  function newProject() {
    const ports = new Set(projects.map(({ project }) => project.port));
    let port = 8443;
    while (ports.has(port)) port += 1;
    setError('');
    setNotice('');
    setEditing(null);
    setDraft({ name: '', folder: '', host: '', port, kind: 'existing', php: false,
      options: { ...legacyOptions, routing: 'shared', manageHosts: true } });
    setPage('projects');
  }

  function editProject(project: Project) {
    const { name, folder, host, port, kind, php, options } = project;
    setEditing(project.id);
    setDraft({ name, folder, host, port, kind, php, options: options ?? legacyOptions });
    setNotice('');
    setError('');
    setPage('projects');
  }

  function closeForm() {
    setDraft(null);
    setEditing(null);
    setPage(original?.archived ? 'archived' : 'projects');
  }

  async function syncAfterSave() {
    setBusy('Syncing local hosts');
    setSnapshot(await invoke<Snapshot>('syncHosts'));
  }

  function saveProject(current: Draft) {
    const sync = !original?.archived && managedHost(current) !== managedHost(original);
    void perform(editing ? 'Saving project' : 'Creating project', async () => {
      if (!editing) return invoke<{ id: string; snapshot: Snapshot }>('create', current);
      const result = await invoke<Snapshot>('editProject', { id: editing, draft: current });
      return { id: editing, snapshot: result };
    }, async (result) => {
      setSnapshot(result.snapshot);
      setSelected(result.id);
      setNotice(editing ? 'Project updated.' : 'Project created.');
      closeForm();
      if (sync) await syncAfterSave();
    });
  }

  function archiveOrRestore(project: Project, restore: boolean) {
    const method = restore ? 'restore' : 'archive';
    void perform(restore ? 'Restoring project' : 'Archiving project', () => invoke<Snapshot>(method, { id: project.id }),
      async (result) => {
        setSnapshot(result);
        setNotice(restore ? 'Project restored.' : 'Project archived.');
        if (restore) {
          setSelected(project.id);
          setPage('projects');
        }
        if (managedHost(project)) await syncAfterSave();
      });
  }

  function syncHosts() {
    void perform('Syncing local hosts', () => invoke<Snapshot>('syncHosts'), (result) => {
      setSnapshot(result);
      setNotice('Local hosts are up to date.');
    });
  }

  return <div className="shell">
    <aside className="sidebar">
      <div className="brand"><span className="mark" aria-hidden="true">R</span><strong>RAVP</strong></div>
      <nav aria-label="Workspace">
        <button className={page === 'projects' ? 'nav selected' : 'nav'} onClick={() => { setPage('projects'); }}>Projects</button>
        <button className={page === 'runtimes' ? 'nav selected' : 'nav'} onClick={() => setPage('runtimes')}>Runtimes</button>
        {archived.length > 0 && <button className={page === 'archived' ? 'nav selected' : 'nav'} onClick={() => setPage('archived')}>Archive</button>}
      </nav>
      {projects.length > 0 && <div className="project-list">
        <div className="list-heading">Local projects</div>
        {projects.map(({ project, running }) =>
          <button key={project.id} className={page === 'projects' && !draft && active?.project.id === project.id ? 'nav selected' : 'nav'}
            onClick={() => { setSelected(project.id); setDraft(null); setEditing(null); setPage('projects'); setNotice(''); setError(''); }}>
            <span className={running ? 'dot running' : 'dot'} />{project.name}
          </button>)}
      </div>}
      <div className="platform">macOS · Apple Silicon</div>
    </aside>

    <main>
      <header className="toolbar">
        <span>Workspace</span>
        <div className="actions">
          {nativeBridge && <button disabled={!!busy} onClick={syncHosts}>Sync local hosts</button>}
          <button className="primary" onClick={newProject} disabled={!!busy}>+ New project</button>
        </div>
      </header>
      <div className="content">
        {error && <div role="alert" className="banner error">{error}</div>}
        {busy && <div role="status" className="banner">{busy}…</div>}
        {notice && <div role="status" className="banner">{notice}</div>}
        {!nativeBridge && <div className="banner">Open the RAVP macOS app to manage local services.</div>}

        {page === 'runtimes' ? <>
          <h1>Runtimes</h1>
          <p>Install services through Apple Silicon Homebrew.</p>
          {!snapshot.runtimes.brew && <div className="banner">Homebrew is required at <code>/opt/homebrew</code>.</div>}
          {Object.entries(runtimeGroups).map(([kind, label]) => <section key={kind} className="runtime-group">
            <h2>{label}</h2>
            <div className="card">
              {snapshot.runtimeChoices.filter((runtime) => runtime.kind === kind).map((runtime) =>
                <div className="runtime" key={runtime.id}>
                  <div><strong>{runtime.name}</strong><p><code>{runtime.id}</code></p></div>
                  <button disabled={!!busy || !snapshot.runtimes.brew || snapshot.runtimes[runtime.id]}
                    onClick={() => void perform('Installing ' + runtime.name,
                      () => invoke<Snapshot>('install', { formula: runtime.id }), setSnapshot)}>
                    {snapshot.runtimes[runtime.id] ? 'Installed' : 'Install'}
                  </button>
                </div>)}
            </div>
          </section>)}
          {draft && <button className="return-to-project" onClick={() => setPage('projects')}>Back to project settings</button>}
        </> : page === 'archived' ? <>
          <h1>Archive</h1>
          <div className="card">
            {archived.map(({ project, address }) => <div className="runtime" key={project.id}>
              <div><strong>{project.name}</strong><p><code>{address}</code></p></div>
              <div className="actions">
                <button disabled={!!busy} onClick={() => editProject(project)}>Edit project</button>
                <button disabled={!!busy} onClick={() => archiveOrRestore(project, true)}>Restore</button>
              </div>
            </div>)}
          </div>
        </> : draft ? <ProjectForm draft={draft} setDraft={setDraft} busy={!!busy} editing={!!editing}
          snapshot={snapshot} cancel={closeForm}
          install={() => setPage('runtimes')}
          pick={() => void perform('Selecting folder', () => invoke<string>('pickFolder'), (folder) => {
            if (folder) setDraft({ ...draft, folder });
          })}
          submit={() => saveProject(draft)} />
          : active ? <ProjectDetails key={active.project.id} item={active} busy={!!busy} action={action} runtimeName={runtimeName}
              editProject={() => editProject(active.project)} archive={() => archiveOrRestore(active.project, false)} change={(data, done) =>
              void perform('Saving database settings', () => invoke<Snapshot>('changeDatabase', data), (result) => {
                setSnapshot(result);
                setNotice('Database settings saved.');
                done();
              })} />
          : <div className="empty">
            <div className="empty-icon" aria-hidden="true">&lt;/&gt;</div>
            <h1>Your local workspace</h1>
            <p>Create a site, open an existing project, or install WordPress.</p>
            <button className="primary" onClick={newProject}>Create a project</button>
          </div>}
      </div>
    </main>
  </div>;
}

function Field({ name, children }: { name: string; children: ReactNode }) {
  return <label className="field">{name}{children}</label>;
}

function ProjectForm({ draft, setDraft, busy, editing, snapshot, install, pick, submit, cancel }: {
  draft: Draft; setDraft: (draft: Draft) => void; busy: boolean; editing: boolean; snapshot: Snapshot;
  install: () => void; pick: () => void; submit: () => void; cancel: () => void;
}) {
  const options = draft.options;
  const missing = [...new Set(['caddy', options.web, ...(draft.php ? [options.php] : []), options.database])]
    .filter((id) => !snapshot.runtimes[id]);
  const folderLocked = editing && draft.kind === 'wordpress';

  function runtimeSelect(kind: RuntimeKind, disabled = false) {
    return <select value={options[kind]} disabled={disabled || busy}
      onChange={(event) => setDraft({ ...draft, options: { ...options, [kind]: event.target.value } })}>
      {snapshot.runtimeChoices.filter((runtime) => runtime.kind === kind).map((runtime) => <option key={runtime.id} value={runtime.id}>
        {runtime.name}{snapshot.runtimes[runtime.id] ? '' : ' · Install required'}
      </option>)}
    </select>;
  }

  function nameChanged(name: string) {
    const slug = (value: string) => value.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 60).replace(/-$/, '');
    const defaultHost = slug(draft.name) + '.local';
    const host = !editing && (!draft.host || draft.host === defaultHost) ? slug(name) + '.local' : draft.host;
    setDraft({ ...draft, name, host });
  }
  return <><h1>{editing ? 'Edit project' : 'New project'}</h1>
    <form className="card form" onSubmit={(event) => { event.preventDefault(); submit(); }}>
      {!editing && <div className="choices" aria-label="Project type">
        {Object.entries(kindNames).map(([kind, label]) => <button type="button" key={kind} aria-pressed={draft.kind === kind}
          onClick={() => setDraft({ ...draft, kind: kind as Profile, php: kind === 'wordpress' })}>{label}</button>)}
      </div>}
      <Field name="Project name"><input required value={draft.name} onChange={(event) => nameChanged(event.target.value)} placeholder="My site" /></Field>
      <Field name="Document root">
        <div className="with-button"><input required value={draft.folder} disabled={folderLocked}
          onChange={(event) => setDraft({ ...draft, folder: event.target.value })} placeholder="Choose a folder" />
          {!folderLocked && <button type="button" onClick={pick} disabled={busy}>Browse</button>}</div>
      </Field>
      <div className="columns">
        <Field name="Hostname"><input required value={draft.host} placeholder="my-site.local" onChange={(event) => setDraft({ ...draft, host: event.target.value })} /></Field>
        <Field name="HTTPS routing"><select value={options.routing}
          onChange={(event) => setDraft({ ...draft, options: { ...options, routing: event.target.value as ProjectOptions['routing'] } })}>
          <option value="shared">Standard HTTPS</option>
          <option value="direct">Custom port</option>
        </select></Field>
      </div>
      {options.routing === 'direct' && <Field name="HTTPS port"><input type="number" min={1024} max={65535} value={draft.port} required
        onChange={(event) => setDraft({ ...draft, port: Number(event.target.value) })} /></Field>}
      {needsHostsEntry(draft.host.trim().toLowerCase()) && <label className="toggle">
        <input type="checkbox" checked={options.manageHosts}
          onChange={(event) => setDraft({ ...draft, options: { ...options, manageHosts: event.target.checked } })} /> Manage this hostname in macOS
      </label>}
      <div className="columns">
        <Field name="Web server">{runtimeSelect('web')}</Field>
        <Field name="Database runtime">{runtimeSelect('database', editing)}</Field>
      </div>
      <label className="toggle"><input type="checkbox" checked={draft.php} disabled={draft.kind === 'wordpress'}
        onChange={(event) => setDraft({ ...draft, php: event.target.checked })} /> Enable PHP</label>
      {draft.php && <Field name="PHP version">{runtimeSelect('php')}</Field>}
      {!editing && draft.kind === 'wordpress' && <p>RAVP downloads WordPress from wordpress.org. Choose an empty document root.</p>}
      {missing.length > 0 && <div className="banner"><span>Required to run {missing.map((id) => snapshot.runtimeChoices.find((runtime) => runtime.id === id)?.name ?? id).join(', ')}</span>
        <button type="button" onClick={install}>Manage runtimes</button></div>}
      <div className="actions">
        <button type="button" disabled={busy} onClick={cancel}>Cancel</button>
        <button className="primary" type="submit" disabled={busy || (!editing && missing.length > 0)}>
          {editing ? 'Save project' : 'Create project'}
        </button>
      </div>
    </form>
  </>;
}

function ProjectDetails({ item, busy, action, change, runtimeName, editProject, archive }: {
  item: ProjectView; busy: boolean;
  action: (method: string, label: string, id: string, success?: string) => void;
  change: (data: { id: string; name: string; user: string; password?: string }, done: () => void) => void;
  runtimeName: (id: string) => string; editProject: () => void; archive: () => void;
}) {
  const { project, address, running } = item;
  const [edit, setEdit] = useState(false);
  const [trust, setTrust] = useState(false);
  const [confirmArchive, setConfirmArchive] = useState(false);
  const db = project.database;
  const options = project.options ?? legacyOptions;
  function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const fields = new FormData(event.currentTarget);
    const password = String(fields.get('password'));
    change({ id: project.id, name: String(fields.get('name')), user: String(fields.get('user')), ...(password ? { password } : {}) },
      () => setEdit(false));
  }
  return <>
    <div className="heading">
      <div><div className="indicator"><span className={running ? 'dot running' : 'dot'} />{running ? 'Running' : 'Stopped'}</div><h1>{project.name}</h1></div>
      <div className="actions">
        <button disabled={busy} onClick={editProject}>Edit project</button>
        {running && <button disabled={busy} onClick={() => action('open', 'Opening site', project.id)}>Open site ↗</button>}
        <button disabled={busy} className="primary" onClick={() => action(running ? 'stop' : 'start', running ? 'Stopping project' : 'Starting project', project.id)}>
          {running ? 'Stop project' : 'Start project'}
        </button>
      </div>
    </div>
    <section className="card detail">
      <h2>Web server</h2>
      <dl>
        <div><dt>Address</dt><dd><code>{address}</code></dd></div>
        <div><dt>Document root</dt><dd>{project.folder}</dd></div>
        <div><dt>Services</dt><dd>{runtimeName(options.web)}{project.php && ` · ${runtimeName(options.php)}`}
          {db && ` · ${runtimeName(options.database)}`}</dd></div>
      </dl>
      {needsHostsEntry(project.host) && !options.manageHosts && <p>Add <code>{project.host}</code> to your local hosts file before opening it.</p>}
      <div className="actions">
        <button onClick={() => action('logs', 'Opening logs', project.id)} disabled={busy}>Runtime files</button>
        <button onClick={() => setTrust(true)} disabled={busy || !running}>Trust local certificate</button>
        <button onClick={() => setConfirmArchive(true)} disabled={busy}>Archive project</button>
      </div>
      {trust && <div className="banner">
        <span>Trust {project.options?.routing === 'shared' || options.web !== 'caddy' ? 'the RAVP router’s' : 'this project’s'} local certificate authority in your macOS user account.</span>
        <button disabled={busy || !running} onClick={() => { setTrust(false); action('trust', 'Adding certificate trust', project.id, 'Local CA trusted.'); }}>Trust CA</button>
        <button onClick={() => setTrust(false)}>Cancel</button>
      </div>}
      {confirmArchive && <div className="banner">
        <span>Archiving stops the project and keeps its files and database. Restore it from Archive.</span>
        <button disabled={busy} onClick={() => { setConfirmArchive(false); archive(); }}>Confirm archive</button>
        <button onClick={() => setConfirmArchive(false)}>Cancel</button>
      </div>}
    </section>
    <section className="card detail">
      <div className="heading"><h2>Database</h2>{db && !edit && <button disabled={busy} onClick={() => setEdit(true)}>Edit settings</button>}</div>
      {db ? <>
        <dl>
          <div><dt>Database name</dt><dd><code>{db.name}</code></dd></div>
          <div><dt>Login</dt><dd><code>{db.user}</code></dd></div>
          <div><dt>Unix socket</dt><dd><code>{item.socket}</code></dd></div>
        </dl>
        {edit && <form className="form editing" onSubmit={save}>
          <div className="columns">
            <Field name="Database name"><input name="name" defaultValue={db.name} required /></Field>
            <Field name="Login"><input name="user" defaultValue={db.user} required /></Field>
          </div>
          <Field name="New password"><input name="password" type="password" autoComplete="new-password" placeholder="Leave blank to keep current password" /></Field>
          <p>A new database name copies the schema and keeps the original as a backup.</p>
          <div className="actions"><button type="button" disabled={busy} onClick={() => setEdit(false)}>Cancel</button>
            <button type="submit" className="primary" disabled={busy}>Save settings</button></div>
        </form>}
      </> : <p>This project has no database.</p>}
    </section>
  </>;
}

createRoot(document.getElementById('root')!).render(<App />);
