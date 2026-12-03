import { useEffect, useState, type FormEvent, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import './style.scss';

type Profile = 'existing' | 'staticSite' | 'wordpress';
type Runtime = 'caddy' | 'php' | 'mariadb';
type Project = {
  id: string;
  name: string;
  folder: string;
  host: string;
  port: number;
  kind: Profile;
  php: boolean;
  database?: { name: string; user: string };
};
type ProjectView = { project: Project; address: string; running: boolean; socket?: string; logs: string };
type Snapshot = { projects: ProjectView[]; runtimes: Partial<Record<Runtime | 'brew', boolean>> };
type Draft = Omit<Project, 'id' | 'database'>;

declare global {
  interface Window {
    webkit?: { messageHandlers: { ravp?: { postMessage(message: unknown): Promise<unknown> } } };
  }
}

const nativeBridge = window.webkit?.messageHandlers.ravp;
const empty: Snapshot = { projects: [], runtimes: {} };
const runtimes: Runtime[] = ['caddy', 'php', 'mariadb'];
const runtimeNames = { caddy: 'Caddy', php: 'PHP-FPM', mariadb: 'MariaDB' };
const kindNames = { existing: 'Existing project', staticSite: 'Static site', wordpress: 'WordPress' };
const defaultDraft = (port: number): Draft => ({ name: '', folder: '', host: '', port, kind: 'existing', php: false });

function invoke<T>(method: string, data?: object): Promise<T> {
  if (!nativeBridge) return Promise.reject(new Error('Run the RAVP macOS app to manage local services.'));
  return nativeBridge.postMessage({ method, data: data ?? {} }) as Promise<T>;
}

function App() {
  const [snapshot, setSnapshot] = useState(empty);
  const [page, setPage] = useState<'projects' | 'runtimes'>('projects');
  const [selected, setSelected] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const active = snapshot.projects.find(({ project }) => project.id === selected) ?? snapshot.projects[0];

  useEffect(() => {
    if (!nativeBridge) return;
    let valid = true;
    const refresh = () => {
      if (document.hidden) return;
      void invoke<Snapshot>('snapshot').then((result) => valid && setSnapshot(result))
        .catch((event: unknown) => valid && setError(String(event)));
    };
    refresh();
    const timer = window.setInterval(refresh, 5000);
    return () => { valid = false; window.clearInterval(timer); };
  }, []);

  async function perform<T>(label: string, operation: () => Promise<T>, result: (value: T) => void) {
    setBusy(label);
    setError('');
    setNotice('');
    try {
      result(await operation());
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
    const ports = new Set(snapshot.projects.map(({ project }) => project.port));
    let port = 8443;
    while (ports.has(port)) port += 1;
    setError('');
    setNotice('');
    setDraft(defaultDraft(port));
    setPage('projects');
  }

  return <div className="shell">
    <aside className="sidebar">
      <div className="brand"><span className="mark" aria-hidden="true">R</span><strong>RAVP</strong></div>
      <nav aria-label="Workspace">
        <button className={page === 'projects' ? 'nav selected' : 'nav'} onClick={() => { setPage('projects'); }}>Projects</button>
        <button className={page === 'runtimes' ? 'nav selected' : 'nav'} onClick={() => { setPage('runtimes'); setDraft(null); }}>Runtimes</button>
      </nav>
      {snapshot.projects.length > 0 && <div className="project-list">
        <div className="list-heading">Local projects</div>
        {snapshot.projects.map(({ project, running }) =>
          <button key={project.id} className={page === 'projects' && !draft && active?.project.id === project.id ? 'nav selected' : 'nav'}
            onClick={() => { setSelected(project.id); setDraft(null); setPage('projects'); setNotice(''); setError(''); }}>
            <span className={running ? 'dot running' : 'dot'} />{project.name}
          </button>)}
      </div>}
      <div className="platform">macOS · Apple Silicon</div>
    </aside>

    <main>
      <header className="toolbar">
        <span>{page === 'runtimes' ? 'Runtime management' : 'Workspace'}</span>
        <button className="primary" onClick={newProject} disabled={!!busy}>+ New project</button>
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
          <div className="card">
            {runtimes.map((runtime) => <div className="runtime" key={runtime}>
              <div><strong>{runtimeNames[runtime]}</strong><p>{snapshot.runtimes[runtime] ? 'Installed' : 'Available through Homebrew'}</p></div>
              <button disabled={!!busy || !snapshot.runtimes.brew || snapshot.runtimes[runtime]}
                onClick={() => void perform('Installing ' + runtimeNames[runtime], () => invoke<Snapshot>('install', { formula: runtime }), setSnapshot)}>
                {snapshot.runtimes[runtime] ? 'Installed' : 'Install'}
              </button>
            </div>)}
          </div>
        </> : draft ? <ProjectForm draft={draft} setDraft={setDraft} busy={!!busy}
          missing={runtimes.filter((runtime) => !snapshot.runtimes[runtime] &&
            (runtime === 'caddy' || runtime === 'php' && draft.php || runtime === 'mariadb'))}
          install={() => setPage('runtimes')}
          pick={() => void perform('Selecting folder', () => invoke<string>('pickFolder'), (folder) => {
            if (folder) setDraft({ ...draft, folder });
          })}
          submit={() => void perform('Creating project', () => invoke<{ id: string; snapshot: Snapshot }>('create', draft), (result) => {
            setSnapshot(result.snapshot);
            setSelected(result.id);
            setDraft(null);
          })} />
          : active ? <ProjectDetails key={active.project.id} item={active} busy={!!busy} action={action} change={(data, done) =>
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

function ProjectForm({ draft, setDraft, busy, missing, install, pick, submit }: {
  draft: Draft; setDraft: (draft: Draft) => void; busy: boolean; missing: Runtime[];
  install: () => void; pick: () => void; submit: () => void;
}) {
  function nameChanged(name: string) {
    const slug = (value: string) => value.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 60).replace(/-$/, '');
    const defaultHost = slug(draft.name) + '.localhost';
    const host = !draft.host || draft.host === defaultHost ? slug(name) + '.localhost' : draft.host;
    setDraft({ ...draft, name, host });
  }
  return <><h1>New project</h1><p>Choose the document root and the services for this site.</p>
    <form className="card form" onSubmit={(event) => { event.preventDefault(); submit(); }}>
      <div className="choices" aria-label="Project type">
        {Object.entries(kindNames).map(([kind, label]) => <button type="button" key={kind} aria-pressed={draft.kind === kind}
          onClick={() => setDraft({ ...draft, kind: kind as Profile, php: kind === 'wordpress' })}>{label}</button>)}
      </div>
      <Field name="Project name"><input required value={draft.name} onChange={(event) => nameChanged(event.target.value)} placeholder="My site" /></Field>
      <Field name="Document root">
        <div className="with-button"><input required value={draft.folder} onChange={(event) => setDraft({ ...draft, folder: event.target.value })} placeholder="Choose a folder" />
          <button type="button" onClick={pick} disabled={busy}>Browse</button></div>
      </Field>
      <div className="columns">
        <Field name="Hostname"><input required value={draft.host} onChange={(event) => setDraft({ ...draft, host: event.target.value })} /></Field>
        <Field name="HTTPS port"><input type="number" min={1024} max={65535} value={draft.port} required
          onChange={(event) => setDraft({ ...draft, port: Number(event.target.value) })} /></Field>
      </div>
      <label className="toggle"><input type="checkbox" checked={draft.php} disabled={draft.kind === 'wordpress'}
        onChange={(event) => setDraft({ ...draft, php: event.target.checked })} /> Enable PHP</label>
      <p>This project gets its own MariaDB instance.</p>
      {draft.kind === 'wordpress' && <p>RAVP downloads WordPress from wordpress.org. Choose an empty document root.</p>}
      {missing.length > 0 && <div className="banner"><span>Required {missing.map((runtime) => runtimeNames[runtime]).join(', ')}</span>
        <button type="button" onClick={install}>Manage runtimes</button></div>}
      <div className="actions"><button className="primary" type="submit" disabled={busy || missing.length > 0}>Create project</button></div>
    </form>
  </>;
}

function ProjectDetails({ item, busy, action, change }: {
  item: ProjectView; busy: boolean;
  action: (method: string, label: string, id: string, success?: string) => void;
  change: (data: { id: string; name: string; user: string; password?: string }, done: () => void) => void;
}) {
  const { project, address, running } = item;
  const [edit, setEdit] = useState(false);
  const [trust, setTrust] = useState(false);
  const db = project.database;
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
        <div><dt>Services</dt><dd>Caddy{project.php && ' · PHP-FPM'}{db && ' · MariaDB'}</dd></div>
      </dl>
      {project.host.endsWith('.test') && <p>Add <code>{project.host}</code> to your local hosts file before opening it.</p>}
      <div className="actions">
        <button onClick={() => action('logs', 'Opening logs', project.id)} disabled={busy}>Runtime files</button>
        <button onClick={() => setTrust(true)} disabled={busy || !running}>Trust local certificate</button>
      </div>
      {trust && <div className="banner">
        <span>Trust this project’s local certificate authority in your macOS user account.</span>
        <button disabled={busy || !running} onClick={() => { setTrust(false); action('trust', 'Adding certificate trust', project.id, 'Local CA trusted.'); }}>Trust CA</button>
        <button onClick={() => setTrust(false)}>Cancel</button>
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
