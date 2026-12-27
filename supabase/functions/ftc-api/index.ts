
const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
};

function jsonResponse(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
    },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "GET") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  const params = new URL(req.url).searchParams;
  const resource = params.get("resource") ?? "teams";
  const allowed: Record<string, string[]> = {
    teams: ["teamNumber", "page"],
    events: ["teamNumber"],
    schedule: ["eventCode", "level"],
    matches: ["eventCode", "level"],
    scores: ["eventCode", "level"],
    rankings: ["eventCode"],
    awards: ["eventCode"],
    advancement: ["eventCode"],
    advancementPoints: ["eventCode"],
    advancementSource: ["eventCode"],
    alliances: ["eventCode"],
    allianceSelection: ["eventCode"],
    eventTeams: ["eventCode", "page"],
  };
  const invalid = (error: string) => jsonResponse({ error }, 400);
  if (!Object.hasOwn(allowed, resource)) return invalid("Invalid resource");
  for (const key of params.keys()) {
    if (params.getAll(key).length !== 1 ||
        !["resource", "season", ...allowed[resource]].includes(key)) {
      return invalid("Unexpected or repeated parameter");
    }
  }

  const year = params.get("season");
  const team = params.get("teamNumber");
  const page = params.get("page") ?? "1";
  const event = params.get("eventCode");
  const level = params.get("level");
  if (year !== null && (!/^\d{4}$/.test(year) || Number(year) < 2019)) {
    return invalid("Invalid season");
  }
  if (team !== null && (!/^\d{1,5}$/.test(team) || Number(team) < 1)) {
    return invalid("Invalid team number");
  }
  if (!/^[1-9]\d*$/.test(page) || Number(page) > 2147483647) {
    return invalid("Invalid page number");
  }
  if (allowed[resource].includes("eventCode") && !/^[a-zA-Z0-9]{3,32}$/.test(event ?? "")) {
    return invalid("Invalid event code");
  }
  if ((level !== null || resource === "scores") && level !== "qual" && level !== "playoff") {
    return invalid("Invalid tournament level");
  }

  try {
    const username = Deno.env.get("FTC_API_USERNAME");
    const token = Deno.env.get("FTC_API_TOKEN");

    if (!username || !token) {
      return jsonResponse(
        { error: "FTC API credentials are missing" },
        500
      );
    }

    const authorization =
      "Basic " + btoa(`${username}:${token}`);

    const headers = {
      Authorization: authorization,
      Accept: "application/json",
    };

    const root = "https://ftc-api.firstinspires.org/v2.0";
    const get = (url: string | URL) => fetch(url, {
      headers, redirect: "error", signal: AbortSignal.timeout(15000),
    });
    const index = await get(root);
    if (!index.ok) {
      return jsonResponse({ error: "Could not retrieve FTC API information", status: index.status }, 502);
    }
    const { currentSeason } = await index.json();
    if (!Number.isInteger(currentSeason)) {
      return jsonResponse({ error: "Invalid season returned by FIRST" }, 502);
    }
    const season = year === null ? currentSeason : Number(year);
    if (season > currentSeason) return invalid("Invalid season");

    const code = event?.toUpperCase();
    const tournament = resource === "schedule" ? level ?? "qual" : level;
    let path = resource;
    switch (resource) {
      case "eventTeams": path = "teams"; break;
      case "awards": path = `awards/${code}`; break;
      case "advancement": path = `advancement/${code}`; break;
      case "advancementPoints": path = `advancement/${code}/points`; break;
      case "advancementSource": path = `advancement/${code}/source`; break;
      case "alliances": path = `alliances/${code}`; break;
      case "allianceSelection": path = `alliances/${code}/selection`; break;
      case "schedule": path = `schedule/${code}/${tournament}/hybrid`; break;
      case "scores": path = `scores/${code}/${tournament}`; break;
      case "matches":
      case "rankings": path = `${resource}/${code}`; break;
    }
    const url = new URL(`${root}/${season}/${path}`);
    if (team !== null) url.searchParams.set("teamNumber", team);
    else if (resource === "teams") url.searchParams.set("page", page);
    if (resource === "eventTeams") {
      url.searchParams.set("eventCode", code!);
      url.searchParams.set("page", page);
    }
    if (resource === "advancement") url.searchParams.set("excludeSkipped", "true");
    if (resource === "matches" && level) url.searchParams.set("tournamentLevel", level);

    const response = await get(url);
    if (resource === "teams") {
      // Keep the original directory envelope and FIRST error contract.
      if (!response.ok) {
        return jsonResponse({ error: "FIRST team request failed", status: response.status }, 502);
      }
      return jsonResponse({ success: true, season, ...await response.json() });
    }

    if (!response.ok) {
      const status = response.status;
      const mapped = [400, 404, 429].includes(status) ? status : 502;
      return jsonResponse({ error: "FIRST competition request failed", status }, mapped);
    }

    if (["awards", "advancement", "advancementPoints", "advancementSource", "alliances", "allianceSelection", "eventTeams"].includes(resource)) {
      const body = await response.text();
      const data = body.trim() ? JSON.parse(body) : null;
      if (data !== null) {
        const expectsArray = ["advancementPoints", "advancementSource"].includes(resource);
        if (typeof data !== "object" || Array.isArray(data) !== expectsArray) {
          return jsonResponse({ error: "Unexpected FIRST response" }, 502);
        }
      }
      return jsonResponse({ season, eventCode: code, data });
    }

    // Keep season-specific fields intact and distinguish unpublished data from a zero score.
    const field = resource === "scores" ? "matchScores" : resource;
    const body = await response.text();
    const data = body.trim() ? JSON.parse(body) : null;
    if (data !== null && (!Object.hasOwn(data, field) ||
        (data[field] !== null && !Array.isArray(data[field])))) {
      return jsonResponse({ error: "Unexpected FIRST response" }, 502);
    }
    const items = data?.[field] ?? [];
    return jsonResponse({
      success: true, season, resource, eventCode: code, level: tournament,
      available: items.length > 0, [field]: items,
      ...(resource === "events" ? { eventCount: items.length } : {}),
    });
  } catch (error) {
    if (error instanceof DOMException && error.name === "TimeoutError") {
      return jsonResponse({ error: "FIRST request timed out" }, 504);
    }
    return jsonResponse({ error: "Could not retrieve FIRST data" }, 502);
  }
});
