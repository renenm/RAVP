export type ComponentKind = 'web' | 'php' | 'database';
export type ComponentChange = { action: 'install' | 'update' | 'switchSource'; formula: string;
  target: { release: string; revision: number }; reason?: string; needsHomebrewWrite: boolean };
export type Component = { id: string; name: string; version?: string; kind: ComponentKind; installed: boolean; bundled: boolean;
  formula?: string; latest?: string; retired?: boolean; change?: ComponentChange };
export type Theme = 'system' | 'light' | 'dark';

export type InstanceOptions = {
  web: string;
  php: string;
  database: string;
  routing: 'shared' | 'direct';
  manageHosts: boolean;
};

export type Draft = {
  name: string;
  folder: string;
  host: string;
  port: number;
  kind: 'existing' | 'staticSite' | 'wordpress';
  php: boolean;
  options: InstanceOptions;
};

export type Instance = Omit<Draft, 'options'> & {
  id: string;
  database?: { name: string; user: string };
  options?: InstanceOptions;
  archived?: boolean;
};

export type InstanceView = { project: Instance; address: string; running: boolean; trusted: boolean; socket?: string };
export type Snapshot = { projects: InstanceView[]; components: Component[]; homebrew: boolean;
  homebrewPermissionProblem?: string; catalogCheckedAt?: string; defaults: InstanceOptions };
export type DatabaseEdit = { id: string; name: string; user: string; password?: string };

declare global {
  interface Window {
    webkit?: { messageHandlers?: { ravp?: { postMessage(message: unknown): Promise<unknown> } } };
  }
}

export const bridge = window.webkit?.messageHandlers?.ravp;
export const defaultOptions: InstanceOptions = {
  web: 'bundled-apache', php: 'bundled-php', database: 'bundled-mariadb', routing: 'shared', manageHosts: true,
};
export const legacyOptions: InstanceOptions = { web: 'caddy', php: 'php', database: 'mariadb', routing: 'direct', manageHosts: false };
export const componentGroups: Record<ComponentKind, string> = { web: 'Web Server', php: 'PHP Version', database: 'Database' };

export function invoke<T>(method: string, data?: object): Promise<T> {
  if (!bridge) return Promise.reject(new Error('Open RAVP for macOS to manage server instances.'));
  return bridge.postMessage({ method, data: data ?? {} }) as Promise<T>;
}

export function errorMessage(error: unknown) {
  return error instanceof Error ? error.message : String(error);
}

export function componentLabel(component: Component) {
  const version = component.version ?? component.latest;
  if (!version) return component.name;
  const name = component.name.replace(/ \d+(?:\.\d+)*$/, '');
  return `${name} ${version}`;
}

export function hostFor(name: string, instances: InstanceView[]) {
  const slug = name.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase()
    .replace(/[^a-z0-9]+/g, '-').replace(/^-+/, '').slice(0, 55).replace(/-+$/, '') || 'site';
  const used = new Set(instances.filter(({ project }) => !project.archived).map(({ project }) => project.host));
  let host = `${slug}.test`;
  for (let suffix = 2; used.has(host); suffix += 1) host = `${slug}-${suffix}.test`;
  return host;
}

export function nameFromFolder(folder: string) {
  return (folder.split('/').filter(Boolean).at(-1) ?? 'Local site').slice(0, 80);
}

export function fromFolder(folder: string, snapshot: Snapshot): Draft {
  const name = nameFromFolder(folder);
  const used = new Set(snapshot.projects.filter(({ project }) => !project.archived && project.options?.routing !== 'shared')
    .map(({ project }) => project.port));
  let port = 8443;
  while (used.has(port)) port += 1;
  return { name, folder, host: hostFor(name, snapshot.projects), port, kind: 'existing', php: true, options: snapshot.defaults };
}
