import { defineConfig } from 'vite';

// Packaged assets are served from the root of ravp://ui. Absolute URLs keep
// Vite from emitting import.meta.url in the script loaded by WKWebView.
export default defineConfig({ base: '/', build: { target: 'safari17' } });
