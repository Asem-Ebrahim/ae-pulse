import * as esbuild from 'esbuild';
import { cpSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';

process.chdir(import.meta.dirname);
rmSync('dist', { recursive: true, force: true });
mkdirSync('dist');
cpSync('public', 'dist', { recursive: true });
cpSync('node_modules/@fontsource-variable/archivo/files/archivo-latin-wdth-normal.woff2', 'dist/archivo.woff2');
if (existsSync('../demo/demo.jsonl')) {
  writeFileSync('dist/demo.json', `[${readFileSync('../demo/demo.jsonl', 'utf8').trim().split('\n').join(',\n')}]`);
}
await esbuild.build({
  entryPoints: ['src/main.ts'], bundle: true, minify: true, format: 'esm', target: 'es2022', outdir: 'dist',
  loader: { '.glsl': 'text' }, legalComments: 'eof',
});
