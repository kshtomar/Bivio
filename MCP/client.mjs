import {Client} from '@modelcontextprotocol/sdk/client/index.js';
import {StdioClientTransport} from '@modelcontextprotocol/sdk/client/stdio.js';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
const args=process.argv.slice(2);
const method=args[0]??'get_state';
const socketIndex=args.indexOf('--socket');
const socket=socketIndex>=0?args[socketIndex+1]:undefined;
let input='';
if(!process.stdin.isTTY){for await(const chunk of process.stdin){input+=chunk;if(input.length>4*1024*1024)throw new Error('Input exceeds 4 MiB');}}
const params=input.trim()?JSON.parse(input):{};
const here=path.dirname(fileURLToPath(import.meta.url));
const client=new Client({name:'latex-workbench-cli',version:'0.1.1'});
const transport=new StdioClientTransport({command:process.execPath,args:[path.join(here,'server.mjs'),...(socket?['--socket',socket]:[])],stderr:'inherit'});
try{
 await client.connect(transport);
 if(method==='--list')console.log(JSON.stringify(await client.listTools(),null,2));
 else {
  const result=await client.callTool({name:method,arguments:params},undefined,{timeout:180000});
  console.log(JSON.stringify(result.structuredContent??JSON.parse(result.content[0].text),null,2));
  if(result.isError)process.exitCode=1;
 }
}catch(error){console.error(error.message);process.exitCode=1;}
finally{await client.close();}
