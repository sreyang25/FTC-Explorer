// Run with Node 24+. No network access or real credentials required.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { stripTypeScriptTypes } from "node:module";

let handler, payload, status = 200, url;
const deno = { env: { get: () => "fixture" }, serve: fn => { handler = fn } };
async function first(input) {
  url = new URL(input);
  if (url.pathname === "/v2.0") return Response.json({ currentSeason: 2026 });
  return status === 204 ? new Response(null, { status }) : Response.json(payload, { status });
}
async function load(file) {
  const source = await readFile(new URL("../supabase/" + file, import.meta.url), "utf8");
  new Function("Deno", "fetch", stripTypeScriptTypes(source))(deno, first);
  return handler;
}
const original = await load("rollback/ftc-api.ts");
const current = await load("functions/ftc-api/index.ts");
async function invoke(query, fn = current, method = "GET") {
  url = null;
  const res = await fn(new Request("https://example.test/ftc-api?" + query, { method }));
  return [res.status, await res.text(), url?.pathname === "/v2.0" ? undefined : url?.href, Object.fromEntries(res.headers)];
}
payload = { teams: [{ teamNumber: 7641 }], pageCurrent: 1, pageTotal: 1 };
for (const query of ["", "page=1", "page=2", "teamNumber=7641", "teamNumber=7641&page=2",
                     "page=0", "teamNumber=0", "teamNumber=123456"]) {
  assert.deepEqual(await invoke(query), await invoke(query, original));
}
for (const method of ["OPTIONS", "POST"]) {
  assert.deepEqual(await invoke("", current, method), await invoke("", original, method));
}
status = 400;
assert.deepEqual(await invoke("teamNumber=2"), await invoke("teamNumber=2", original));
status = 200;
for (const query of ["resource=bad", "resource=constructor", "season=2027", "season=20",
  "page=1&page=2", "resource=events&page=2", "resource=events&teamNumber=x",
  "resource=matches&eventCode=../bad", "resource=scores&eventCode=ABC",
  "resource=schedule&eventCode=ABC&level=final", "resource=rankings"]) {
  assert.equal((await invoke(query))[0], 400, query);
}
for (const [query, suffix, field] of [
  ["events", "events", "events"],
  ["events&teamNumber=7641", "events?teamNumber=7641", "events"],
  ["schedule&eventCode=abc", "schedule/ABC/qual/hybrid", "schedule"],
  ["schedule&eventCode=ABC&level=playoff", "schedule/ABC/playoff/hybrid", "schedule"],
  ["matches&eventCode=ABC", "matches/ABC", "matches"],
  ["matches&eventCode=ABC&level=qual", "matches/ABC?tournamentLevel=qual", "matches"],
  ["scores&eventCode=ABC&level=qual", "scores/ABC/qual", "matchScores"],
  ["scores&eventCode=ABC&level=playoff", "scores/ABC/playoff", "matchScores"],
  ["rankings&eventCode=ABC", "rankings/ABC", "rankings"],
]) {
  for (const value of [null, [], [{ scoreRedFinal: null, scoreBlueFinal: 0 }]]) {
    payload = { [field]: value };
    const [code, body, target] = await invoke("season=2025&resource=" + query);
    assert.equal(code, 200);
    assert.equal(target, "https://ftc-api.firstinspires.org/v2.0/2025/" + suffix);
    assert.deepEqual(JSON.parse(body)[field], value ?? []);
  }
}
for (const [path, query, data] of [
  ["awards/ABC", "awards&eventCode=abc", { awards: [{ teamNumber: 7641, name: "Reach Award" }] }],
  ["advancement/ABC?excludeSkipped=true", "advancement&eventCode=abc", { slots: 5, advancesTo: "REGIONAL", advancement: null }],
  ["advancement/ABC/points", "advancementPoints&eventCode=ABC", [{ team: 7641, points: [50, 12, 10, 18, 10] }]],
  ["advancement/ABC/source", "advancementSource&eventCode=ABC", [{ advancedFrom: "QUAL", slots: 2 }]],
  ["alliances/ABC", "alliances&eventCode=abc", { alliances: [{ number: 1, captain: { teamNumber: 123 }, round1: { teamNumber: 456 } }] }],
  ["alliances/ABC/selection", "allianceSelection&eventCode=ABC", { selections: null, count: 0 }],
  ["teams?eventCode=ABC&page=2", "eventTeams&eventCode=ABC&page=2", { teams: [], pageCurrent: 2, pageTotal: 2 }],
]) {
  payload = data;
  const [code, body, url] = await invoke("season=2026&resource=" + query);
  assert.equal(code, 200);
  assert.equal(url, "https://ftc-api.firstinspires.org/v2.0/2026/" + path);
  assert.deepEqual(JSON.parse(body), { season: 2026, eventCode: "ABC", data });
}
payload = { advancement: [] };
assert.equal((await invoke("resource=advancementPoints&eventCode=ABC"))[0], 502);
payload = { events: "invalid" };
assert.equal((await invoke("resource=events"))[0], 502);
status = 204;
assert.deepEqual(JSON.parse((await invoke("resource=events"))[1]).events, []);
assert.equal(JSON.parse((await invoke("resource=advancement&eventCode=ABC"))[1]).data, null);
console.log("Directory compatibility, competition routes, validation, and missing data passed.");
