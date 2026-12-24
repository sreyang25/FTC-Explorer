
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

    // Automatically detect the current FTC season.
    const indexResponse = await fetch(
      "https://ftc-api.firstinspires.org/v2.0",
      { headers }
    );

    if (!indexResponse.ok) {
      return jsonResponse({
        error: "Could not retrieve FTC API information",
        status: indexResponse.status,
      }, 502);
    }

    const indexData = await indexResponse.json();
    const season = indexData.currentSeason;

    if (!Number.isInteger(season)) {
      return jsonResponse({
        error: "Invalid season returned by FIRST",
      }, 502);
    }

    // Build the team lookup request.
    const requestUrl = new URL(
      `https://ftc-api.firstinspires.org/v2.0/${season}/teams`
    );

    const url = new URL(req.url);
    const teamNumber = url.searchParams.get("teamNumber");
    const page = url.searchParams.get("page") ?? "1";

    if (teamNumber !== null) {
      if (!/^\d{1,5}$/.test(teamNumber) ||
          Number(teamNumber) < 1) {
        return jsonResponse({
          error: "Invalid team number",
        }, 400);
      }

      requestUrl.searchParams.set("teamNumber", teamNumber);
    } else {
      if (!/^[1-9]\d*$/.test(page)) {
        return jsonResponse({
          error: "Invalid page number",
        }, 400);
      }

      requestUrl.searchParams.set("page", page);
    }

    const teamsResponse = await fetch(requestUrl, {
      headers,
    });

    if (!teamsResponse.ok) {
      return jsonResponse({
        error: "FIRST team request failed",
        status: teamsResponse.status,
      }, 502);
    }

    const teamsData = await teamsResponse.json();

    return jsonResponse({
      success: true,
      season,
      ...teamsData,
    });

  } catch (error) {
    console.error("FTC API error:", error);

    return jsonResponse({
      error: "Unexpected server error",
    }, 500);
  }
});
