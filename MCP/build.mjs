import {build} from 'esbuild';
import fs from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
const root=path.dirname(fileURLToPath(import.meta.url));
// tuning.json holds the timings and limits from Sources/Tuning.swift; scripts/build.sh writes it.
try{await fs.access(path.join(root,'tuning.json'));}
catch{console.error('MCP/tuning.json is missing. Run scripts/build.sh, which writes it from Sources/Tuning.swift (Bivio --print-tuning).');process.exit(1);}
const banner="import { createRequire } from 'node:module'; const require = createRequire(import.meta.url);";
await Promise.all(['server','client'].map(name=>build({entryPoints:[path.join(root,name+'.mjs')],bundle:true,platform:'node',format:'esm',banner:{js:banner},outfile:path.join(root,'dist',name==='client'?'call.mjs':'server.mjs')})));
const plugin=path.join(root,'marketplace/plugins/bivio');
await fs.copyFile(path.join(root,'dist/server.mjs'),path.join(plugin,'server/server.mjs'));
await fs.copyFile(path.join(root,'dist/call.mjs'),path.join(plugin,'server/call.mjs'));
await fs.cp(path.join(root,'skills/bivio'),path.join(plugin,'skills/bivio'),{recursive:true});
console.log('Built local MCP server, client and plugin skill');
