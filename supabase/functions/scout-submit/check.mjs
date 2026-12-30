// Public contribution allowlist. The server never forwards the original request body to storage.
const uuid = /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i;
export function parseReport(input) {
  if (!input || typeof input !== "object") return null;
  const {id,workspace,season,event,match,team,revision,publish,withdrawn,facts} = input;
  if (!uuid.test(id) || (workspace != null && !uuid.test(workspace)) ||
      !Number.isInteger(season) || season<2019 || season>2099 ||
      !Number.isInteger(team) || team<1 || team>99999 ||
      !Number.isInteger(revision) || revision<1 || revision>2147483647 ||
      typeof publish!=="boolean" || typeof withdrawn!=="boolean" ||
      typeof event!=="string" || !/^[a-z0-9]{3,32}$/i.test(event) ||
      typeof match!=="string" || !/^(qual|playoff)\/(0|[1-9]\d{0,4})\/[1-9]\d{0,4}$/.test(match) ||
      !facts || typeof facts!=="object" || Array.isArray(facts)) return null;
  const allowed = {
    start:["Left","Center","Right"], auto:["Success","Partial","Failed"],
    scoring:season===2026 ? ["Hive","Garden","Flower"] : season===2025 ? ["Classified","Overflow","Depot"] : ["Yes"],
    park:["Success","Failed"], interruption:["Yes","No"], defense:["Yes","No"],
  };
  if (Object.entries(facts).some(([k,v])=>!Object.hasOwn(allowed,k) || !allowed[k].includes(v))) return null;
  return {id,workspace,season,event:event.toUpperCase(),match,team,revision,
    publish:publish && Object.keys(facts).length>0 && !withdrawn, withdrawn, facts:withdrawn?{}:facts};
}

export function verify(item, matches, scores) {
  const [level,series,num] = item.match.split("/");
  const same = (l,s,n) => (level==="qual" ? ["QUALIFICATION","QUAL"] : ["PLAYOFF","SEMIFINAL","FINAL"])
    .includes(String(l).toUpperCase()) && (s??0)===Number(series) && n===Number(num);
  const games = matches.filter(m=>same(m.tournamentLevel,m.series,m.matchNumber));
  if (games.length!==1) return {verdict:"Pending"};
  const game = games[0];
  if (!Number.isInteger(game.scoreRedFinal) || !Number.isInteger(game.scoreBlueFinal) ||
      !game.actualStartTime || !Array.isArray(game.teams) || game.teams.length!==4) return {verdict:"Pending"};
  const robot = game.teams.find(m=>m.teamNumber===item.team);
  if (!robot || robot.noShow || robot.onField===false || !/^(Red|Blue)[12]$/i.test(robot.station)) return {verdict:"Rejected"};
  if (robot.dq || game.forfeit || game.redForfeit || game.blueForfeit) return {verdict:"Pending"};
  const detail = scores.filter(m=>same(m.matchLevel,m.matchSeries,m.matchNumber));
  const side = robot.station.slice(0,-1).toLowerCase();
  const alliance = detail.length===1 && detail[0].alliances?.filter(a=>a.alliance?.toLowerCase()===side);
  const scoring = item.facts.scoring;
  const fields = {Hive:["autoHivePoints","teleopHivePoints"],Flower:["teleopFlowerPoints"],
    Garden:["teleopGardenPoints"],Classified:["autoClassifiedArtifacts","teleopClassifiedArtifacts"],
    Overflow:["autoOverflowArtifacts","teleopOverflowArtifacts"],Depot:["teleopDepotArtifacts"]};
  // An alliance total can contradict a claim, but cannot establish which robot scored.
  const checks = [];
  if (scoring && fields[scoring]) checks.push(fields[scoring]);
  if (item.season===2026 && item.facts.park==="Success") checks.push(["teleopParkPoints"]);
  for (const keys of checks) {
    if (alliance?.length!==1 || !keys.every(k=>Number.isFinite(alliance[0][k]))) return {verdict:"Pending"};
    if (keys.every(k=>alliance[0][k]===0)) return {verdict:"Rejected"};
  }
  return {verdict:"Checked",played:game.actualStartTime};
}
