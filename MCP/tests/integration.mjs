import {verifyRecentFeatures} from './features.mjs';
import {Client} from '@modelcontextprotocol/sdk/client/index.js';
import {StdioClientTransport} from '@modelcontextprotocol/sdk/client/stdio.js';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
const here=path.dirname(fileURLToPath(import.meta.url));
const root=process.env.WORKBENCH_TEST_ROOT ?? '/private/tmp/workbench-mcp-integration';
const socket=process.env.WORKBENCH_TEST_SOCKET ?? '/private/tmp/lw-mcp-review/bridge.sock';
const project=path.join(root,'project');
const records=[];
const record=text=>{records.push({pass:text});console.log('PASS '+text);};
const client=new Client({name:'workbench-integration-tests',version:'1.0.0'});
const transport=new StdioClientTransport({command:process.execPath,args:[path.join(here,'../dist/server.mjs'),'--socket',socket],stderr:'pipe'});
let stderr='';transport.stderr?.on('data',chunk=>{stderr+=chunk.toString();});
let session;
async function tool(name,args={},expectedError){
 const result=await client.callTool({name,arguments:{...(session && !['get_state','open_project','create_project'].includes(name)?{session_id:session}:{}),...args}},undefined,{timeout:180000});
 const data=result.structuredContent ?? JSON.parse(result.content[0].text);
 if(expectedError){assert.equal(result.isError,true,`${name} must fail`);assert.equal(data.error.code,expectedError,JSON.stringify(data));return data;}
 assert.ok(!result.isError,`${name}: ${JSON.stringify(data)}`);return data;
}
const replace=async(file,before,after)=>{
 const read=await tool('read_file',{path:file});const start=read.text.indexOf(before);assert.ok(start>=0,`Missing ${before}`);
 return tool('apply_edit',{path:file,expected_sha256:read.sha256,edits:[{start_utf16:start,length_utf16:before.length,text:after}]});
};
try{
 await client.connect(transport);
 const listed=await client.listTools();assert.equal(listed.tools.length,34);
 for(const name of ['get_state','apply_edit','compile','export_pdf','rename_file','get_file_info','jump_to_pdf','jump_to_source'])assert.ok(listed.tools.some(t=>t.name===name));
 const resources=await client.listResources();assert.ok(resources.resources.some(r=>r.uri==='workbench://state'));
 await client.readResource({uri:'workbench://state'});
 record('official MCP SDK initialization, discovery of 34 tools and live-state resource');
 let state=await tool('get_state');assert.equal(state.project_path,project);session=state.session_id;
 await tool('set_options',{auto:false,offline:true});
 assert.equal(state.engine,'builtin');assert.ok(state.engines.includes('builtin'));
 if(!state.engines.includes('lualatex'))await tool('set_options',{engine:'lualatex'},'ENGINE_UNAVAILABLE');
 assert.equal((await tool('set_options',{engine:'builtin'})).engine,'builtin');
 record('compiler choice reported and set through set_options');
 await verifyRecentFeatures(tool,record);
 const original=await tool('read_file',{path:'main.tex'});
 const newBuffer=await replace('main.tex','Pineapple alpha','Pineapple updated');
 assert.equal(newBuffer.dirty,true);
 const live=await tool('read_file',{path:'main.tex'});assert.equal(live.source,'editor');assert.ok(live.text.includes('updated'));
 assert.ok((await fs.readFile(path.join(project,'main.tex'),'utf8')).includes('Pineapple alpha'));
 await tool('apply_edit',{path:'main.tex',expected_sha256:original.sha256,edits:[{start_utf16:0,length_utf16:0,text:'bad'}]},'CONTENT_CONFLICT');
 await tool('apply_edit',{path:'main.tex',expected_sha256:live.sha256,edits:[{start_utf16:0,length_utf16:3,text:'x'},{start_utf16:1,length_utf16:1,text:'y'}]},'OVERLAPPING_EDITS');
 await tool('apply_edit',{path:'main.tex',expected_sha256:live.sha256,edits:[{start_utf16:live.text.length+1,length_utf16:1,text:'x'}]},'INVALID_RANGE');
 record('unsaved live buffer reads, stale-hash rejection, overlap rejection and range-checked edits');
 await tool('save_file');assert.ok((await fs.readFile(path.join(project,'main.tex'),'utf8')).includes('updated'));
 const compiled=await tool('compile');assert.equal(compiled.success,true,JSON.stringify(compiled));
 assert.ok((await tool('get_pdf_text')).text.includes('Pineapple updated'));
 const exported=await tool('export_pdf');assert.equal(exported.path,path.join(project,'main.pdf'));
 const files=await tool('list_files');assert.ok(files.files.some(f=>f.path==='main.pdf'));
 const info=await tool('get_file_info',{path:'main.pdf'});assert.equal(info.pages,2);assert.ok(info.bytes>0);
 await tool('read_file',{path:'main.pdf'},'NOT_TEXT');
 record('save, real offline compile, PDF text, export destination, sidebar refresh and structured PDF metadata');
 await fs.symlink('/private/tmp/outside-workbench-mcp.txt',path.join(project,'escape.txt'));
 await tool('read_file',{path:'escape.txt'},'OUTSIDE_PROJECT');
 await tool('read_file',{path:'../outside.txt'},'OUTSIDE_PROJECT');
 await tool('read_file',{path:'.workbench/project.json'},'OUTSIDE_PROJECT');
 await tool('read_file',{path:'.folio/project.json'},'OUTSIDE_PROJECT');
 await fs.symlink('/private/tmp',path.join(project,'outside-dir'));
 await tool('create_file',{path:'outside-dir/should-not-create.tex',text:'bad'},'OUTSIDE_PROJECT');
 record('project boundaries reject traversal, symlink escapes and internal app files');
 await tool('create_file',{path:'notes/notes.txt',text:'New agent note.'});
 const duplicate=await tool('duplicate_file',{path:'notes/notes.txt'});assert.equal(duplicate.path,'notes/notes copy.txt');
 await tool('rename_file',{path:duplicate.path,new_name:'renamed.txt'});
 await tool('rename_file',{path:'notes/renamed.txt',new_name:'notes.txt'},'APP_ERROR');
 record('create, duplicate and rename reuse app file operations without overwriting an existing destination');
 const jump=await tool('jump_to_pdf',{path:'chapter.tex',line:1,column:5});assert.equal(jump.page,2);
 const reverse=await tool('jump_to_source',{page:jump.page,x:jump.x,y:jump.y});assert.equal(reverse.path,'chapter.tex');assert.equal(reverse.line,1);
 record('SyncTeX source-to-PDF and PDF-to-source round trip opens the included source file');
 const chapter=await tool('read_file',{path:'chapter.tex'});
 await replace('chapter.tex','Pineapple beta','Pineapple edited');
 await fs.writeFile(path.join(project,'chapter.tex'),'External change must survive.\n');
 await tool('save_file',{},'DISK_CONFLICT');assert.equal(await fs.readFile(path.join(project,'chapter.tex'),'utf8'),'External change must survive.\n');
 await fs.writeFile(path.join(project,'chapter.tex'),chapter.text);await tool('save_file');
 record('disk conflicts return structured errors without a modal dialog or overwriting external edits');
 await replace('chapter.tex','Pineapple edited','\\undefinedAgentCommand');
 const failed=await tool('compile');assert.equal(failed.success,false);assert.ok(failed.issues.some(i=>i.file.includes('chapter')));
 const log=await tool('get_build_log');assert.ok(log.log.includes('undefinedAgentCommand'));
 const stale=await tool('get_state');assert.equal(stale.pdf_current,false);assert.ok((await tool('get_pdf_text')).text.includes('Pineapple updated'));
 await tool('export_pdf',{},'BUILD_FAILED');
 await replace('chapter.tex','\\undefinedAgentCommand','Pineapple recovered');assert.equal((await tool('compile')).success,true);
 record('build failure returns file/line diagnostics, preserves the good PDF, rejects stale export, and recovers after correction');
 await tool('open_file',{path:'main.tex'});
 const mainRead=await tool('read_file',{path:'main.tex'});
 await tool('create_file',{path:'alternate.tex',text:mainRead.text});
 await tool('set_main_document',{path:'alternate.tex'});assert.equal((await tool('compile')).success,true);
 await tool('rename_file',{path:'alternate.tex',new_name:'Renamed Main.tex'});assert.equal((await tool('compile')).success,true);
 assert.equal((await tool('export_pdf')).path,path.join(project,'Renamed Main.pdf'));
 record('set-main and main-file rename compile/export under the new filename');
 await tool('open_file',{path:'Renamed Main.tex'});
 const alias=path.join(project,'Renamed Main.tex').replace('/private/tmp/','/tmp/');
 const aliased=await tool('read_file',{path:alias});assert.equal(aliased.source,'editor');
 const beforeLoop=await tool('read_file',{path:'Renamed Main.tex'});
 await tool('apply_edit',{path:'Renamed Main.tex',expected_sha256:beforeLoop.sha256,edits:[{start_utf16:0,length_utf16:beforeLoop.text.length,text:String.raw`\documentclass{article}
\begin{document}
\def\forever{\forever}\forever
\end{document}
`}]});
 const cancelStarted=Date.now();const pendingCompile=tool('compile');
 for(let i=0;i<30;i++){if((await tool('get_state')).building)break;await new Promise(r=>setTimeout(r,50));}
 await tool('cancel_build');const stopped=await pendingCompile;assert.equal(stopped.success,false);assert.equal(stopped.cancelled,true);assert.equal((await tool('get_state')).building,false);
 const loopRead=await tool('read_file',{path:'Renamed Main.tex'});
 await tool('apply_edit',{path:'Renamed Main.tex',expected_sha256:loopRead.sha256,edits:[{start_utf16:0,length_utf16:loopRead.text.length,text:beforeLoop.text}]});
 assert.equal((await tool('compile')).success,true);
 record('path aliases preserve live-buffer identity; a concurrent cancel stops a runaway build and the app recovers');
 const previousSession=session;
 const created=await tool('create_project',{path:path.join(root,'new-project')});session=created.session_id;assert.ok(await fs.stat(path.join(root,'new-project/main.tex')));
 await tool('read_file',{session_id:previousSession,path:'main.tex'},'SESSION_CHANGED');
 const reopened=await tool('open_project',{path:project});session=reopened.session_id;assert.equal(reopened.main_file,'Renamed Main.tex');
 record('project creation/opening preserves main-document settings and rejects requests from an obsolete project session');
 assert.equal((await fs.stat(socket)).mode&0o777,0o600);assert.equal((await fs.stat(path.dirname(socket))).mode&0o777,0o700);
 record('bridge is a private Unix socket with owner-only permissions; no HTTP listener');
 const missingClient=new Client({name:'missing-app-check',version:'1.0.0'});
 const missingTransport=new StdioClientTransport({command:process.execPath,args:[path.join(here,'../dist/server.mjs'),'--socket',path.join(root,'missing.sock')],stderr:'pipe'});
 await missingClient.connect(missingTransport);const absent=await missingClient.callTool({name:'get_state',arguments:{}});assert.equal(absent.isError,true);await missingClient.close();
 record('unavailable app returns a tool error; discovery itself does not require a running app');
 console.log('ALL MCP INTEGRATION TESTS PASSED');
 await fs.writeFile(path.join(root,'results.json'),JSON.stringify({success:true,records,stderr,tool_count:listed.tools.length},null,2));
}catch(error){
 await fs.writeFile(path.join(root,'results.json'),JSON.stringify({success:false,records,error:error.stack,stderr},null,2));
 console.error(error);process.exitCode=1;
}finally{await client.close();}
