import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {gunzipSync} from 'node:zlib';
import {randomUUID} from 'node:crypto';
import {parseReport,verify} from '../supabase/functions/scout-submit/check.mjs';

const [decode,bio]=JSON.parse(gunzipSync(readFileSync("tests/predictor/matches.json.gz")));
for(const sample of [decode,bio]) {
  const scores=sample.details.flatMap(d=>d.matchScores);
  for(const m of sample.matches) {
    const level=m.tournamentLevel==='QUALIFICATION'?'qual':'playoff';
    for(const t of m.teams) {
      const row=parseReport({id:randomUUID(),team:t.teamNumber,match:level+'/'+m.series+'/'+m.matchNumber,
        season:sample.season,event:sample.event.code,facts:{auto:"Partial"},revision:1,publish:true,withdrawn:false,note:"private"});
      assert(!("note" in row));
      assert.equal(verify(row,sample.matches,scores).verdict,"Checked");
      assert.equal(verify({...row,team:99999},sample.matches,scores).verdict,"Rejected");
      assert.equal(verify(row,[],scores).verdict,"Pending");
      assert.equal(parseReport({...row,facts:{note:"private"}}),null);
      assert.equal(parseReport({...row,facts:{auto:"fake"}}),null);
    }
  }
}
const item={id:randomUUID(),team:7641,match:"qual/0/4",season:2026,event:bio.event.code,
  facts:{scoring:"Flower"},revision:1,publish:true,withdrawn:false};
assert.equal(verify(item,bio.matches,bio.details.flatMap(d=>d.matchScores)).verdict,"Rejected");
assert.equal(verify(item,bio.matches,[]).verdict,"Pending");
console.log("PASS validator · two seasons, 58 matches, 232 robot reports, invalid attributes and impossible scoring");
let handler, last, authenticated=true;
globalThis.Deno={serve(fn) { handler=fn; },env:{get(name){return name==="SUPABASE_URL"?"https://fixture.invalid":"placeholder";}}};
globalThis.fetch=async(url,options)=>{
  if(url.endsWith("/auth/v1/user")) return Response.json({id:"tester"},{status:authenticated?200:401});
  if(url.includes("/matches/")) return Response.json({matches:bio.matches});
  if(url.includes("/scores/")) return Response.json({matchScores:bio.details.flatMap(d=>d.matchScores)});
  assert(url.endsWith("/rpc/scout_record"));
  last=JSON.parse(options.body);
  return Response.json({status:last.item.verdict,retry:false});
};
await import("../supabase/functions/scout-submit/index.ts");
const post=body=>handler(new Request("https://fixture.invalid",{method:"POST",headers:{Authorization:"Bearer tester"},body:JSON.stringify(body)}));
assert.equal((await post({...item,actor:"someone",note:"private"})).status,200);
assert.equal(last.actor,"tester");
assert.equal(last.item.verdict,"Rejected");
assert(!("note" in last.item));
assert.equal((await post({...item,match:"garbage"})).status,400);
authenticated=false;
assert.equal((await post(item)).status,401);
console.log("PASS Edge handler · mocked authentication, FIRST lookup, private data stripping and submission");
if (!process.env.PGLITE_MODULE) process.exit(0);
const {PGlite}=await import(process.env.PGLITE_MODULE);
const db=new PGlite();
await db.exec("create role anon;create role authenticated;create role service_role;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql as $$select current_setting('app.actor')::uuid$$;");
await db.exec(readFileSync("supabase/migrations/20261229000100_scouting.sql","utf8"));
const call=async(sql,args=[])=>(await db.query("select * from "+sql,args)).rows;
const people=[];
for(let i=0;i<3;i++) {
  const user=randomUUID();
  await db.query("insert into auth.users values($1)",[user]);
  await db.exec("set app.actor='"+user+"'");
  const space=(await call("scout_workspace('create',$1,'')",[100+i]))[0].scout_workspace;
  people.push({user,space});
}
const votes=()=>call("scout_intelligence(2026,array[7641])");
const ids=people.map(()=>randomUUID());
const submit=async(i,value,revision=1,withdrawn=false)=>call("scout_record($1,$2)",[people[i].user,
  {...item,id:ids[i],facts:{start:value},workspace:people[i].space.id,revision,withdrawn,verdict:"Checked",played:"2026-11-21"}]);
await submit(0,"Left");await submit(1,"Left");
assert.equal((await votes()).length,0);
await db.exec("update scouting.spaces set verified=true");
assert.equal((await votes())[0].sources,2);
await submit(1,"Left");
assert.equal((await votes())[0].sources,2);
await submit(2,"Right");
assert.equal((await votes()).length,0);
await submit(2,"Right",2,true);
await submit(2,"Right");
assert.equal((await votes())[0].value,"Left");
assert.equal((await call("scout_reports($1)",[people[0].space.id])).length,0);
await db.exec("set role authenticated");
await assert.rejects(submit(1,"Left"));
await assert.rejects(db.query("select * from scouting.entries"));
const joined=(await call("scout_workspace('join',100,$1)",[people[0].space.code]))[0].scout_workspace;
assert.equal(joined.code,null);
assert.equal((await call("scout_reports($1)",[joined.id])).length,1);
await db.exec("reset role");
await submit(0,"Left",2,true);
assert.equal((await votes()).length,0);
console.log("PASS PostgreSQL · workspace isolation, verified votes, duplicate, conflict, withdrawal, stale retries and grants");
await call("scout_recheck($1,1,'Checked','2026-11-21')",[ids[0]]);
assert.equal((await votes()).length,0);
await submit(1,"Left",2);
await db.query("insert into scouting.reviews(season,event,match,team,capability,value,played,source) values (2026,$1,$2,7641,'start','Right','2026-11-21','review')",[item.event,item.match]);
assert.equal((await votes())[0].status,"Verified");
assert.equal((await votes())[0].value,"Right");
assert.equal((await call("scouting.reliability"))[0].correct,0);
await db.close();
