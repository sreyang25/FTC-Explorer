import { parseReport, verify } from "./check.mjs";

const root = Deno.env.get("SUPABASE_URL")!;
const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const headers = {apikey:service, Authorization:"Bearer "+service, "Content-Type":"application/json"};
const cache = new Map<string,{expires:number,rows:unknown[]}>();
async function first(path:string, key:string) {
  const hit = cache.get(path);
  if (hit && hit.expires>Date.now()) return hit.rows;
  const token = btoa(Deno.env.get("FTC_API_USERNAME")+":"+Deno.env.get("FTC_API_TOKEN"));
  const result = await fetch("https://ftc-api.firstinspires.org/v2.0/"+path, {
    headers:{Authorization:"Basic "+token,Accept:"application/json"},
    signal:AbortSignal.timeout(12000),redirect:"error",
  });
  if (!result.ok) return [];
  const rows = (await result.json())[key];
  if (!Array.isArray(rows)) return [];
  if (cache.size>=40) cache.delete(cache.keys().next().value!);
  cache.set(path,{rows,expires:Date.now()+60000});
  return rows;
}

Deno.serve(async req=>{
  if(req.method!=="POST") return new Response(null,{status:405});
  const secret=Deno.env.get("SCOUT_RECHECK_TOKEN");
  if(secret && req.headers.get("x-recheck-token")===secret) return recheck();
  const auth=req.headers.get("Authorization");
  if(!auth) return new Response(null,{status:401});
  const check=await fetch(root+"/auth/v1/user",{headers:{apikey:service,Authorization:auth}});
  if(!check.ok) return new Response(null,{status:401});
  const actor=(await check.json()).id;
  if(!actor) return new Response(null,{status:401});
  const raw=await req.text();
  if(raw.length>4096) return new Response(null,{status:413});
  let item;
  try { item=parseReport(JSON.parse(raw)); } catch { item=null; }
  if(!item) return new Response(null,{status:400});
  let validation: {verdict:string,played?:string}={verdict:"Pending"};
  if(!item.withdrawn && item.publish) {
    const level=item.match.split("/")[0];
    try {
      const [results,scores]=await Promise.all([
        first(item.season+"/matches/"+item.event,"matches"),
        first(item.season+"/scores/"+item.event+"/"+level,"matchScores"),
      ]);
      validation=verify(item,results,scores);
    } catch { /* Keep the report private while FIRST is unavailable. */ }
  }
  const response=await fetch(root+"/rest/v1/rpc/scout_record",{
    method:"POST",headers,body:JSON.stringify({actor,item:{...item,...validation}}),
  });
  if(!response.ok) return new Response(null,{status:503});
  return Response.json(await response.json());
});

async function recheck() {
  const rpc = (name:string, params:unknown) => fetch(root+"/rest/v1/rpc/"+name,{
    method:"POST",headers,body:JSON.stringify(params),
  });
  const response=await rpc("scout_recheck_queue",{});
  if (!response.ok) return new Response(null,{status:503});
  let checked=0;
  for (const item of await response.json()) {
    try {
      const [results,scores]=await Promise.all([
        first(item.season+"/matches/"+item.event,"matches"),
        first(item.season+"/scores/"+item.event+"/"+item.match.split("/")[0],"matchScores"),
      ]);
      if (!results.length) continue;
      const result=verify(item,results,scores);
      const saved=await rpc("scout_recheck",{key_id:item.id,expected_revision:item.revision,
        decision:result.verdict,started:result.played??null});
      if (saved.ok) checked++;
    } catch { /* Leave this revision queued. */ }
  }
  return Response.json({checked});
}
