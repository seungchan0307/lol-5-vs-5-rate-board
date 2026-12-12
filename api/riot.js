// Riot API proxy. Keeps RIOT_API_KEY on the server and only forwards the
// few read-only endpoints the board needs, so the key can't be used for
// arbitrary Riot API calls through this function.

const ALLOWED_REGIONS = new Set(["asia", "americas", "europe", "sea"]);

// Each entry: path pattern + query params that may be forwarded.
const ALLOWED_ROUTES = [
  { re: /^\/riot\/account\/v1\/accounts\/by-riot-id\/[^/]{1,64}\/[^/]{1,16}$/, query: [] },
  { re: /^\/lol\/match\/v5\/matches\/by-puuid\/[A-Za-z0-9_-]{20,100}\/ids$/, query: ["start", "count", "queue", "type"] },
  { re: /^\/lol\/match\/v5\/matches\/[A-Z0-9]{2,6}_\d{1,15}$/, query: [] },
];

module.exports = async function handler(req, res) {
  if (req.method !== "GET") {
    res.status(405).json({ error: "method not allowed" });
    return;
  }

  const rawPath = req.query.path;
  if (!rawPath || typeof rawPath !== "string" || !rawPath.startsWith("/")) {
    res.status(400).json({ error: "missing or invalid 'path' query param" });
    return;
  }

  const region = String(req.query.region || "asia").toLowerCase();
  if (!ALLOWED_REGIONS.has(region)) {
    res.status(400).json({ error: "region not allowed" });
    return;
  }

  // Split off any query string the caller put inside `path`.
  const qIdx = rawPath.indexOf("?");
  const pathOnly = qIdx === -1 ? rawPath : rawPath.slice(0, qIdx);
  const innerQuery = new URLSearchParams(qIdx === -1 ? "" : rawPath.slice(qIdx + 1));

  if (pathOnly.includes("..") || pathOnly.includes("//")) {
    res.status(400).json({ error: "invalid path" });
    return;
  }

  const route = ALLOWED_ROUTES.find((r) => r.re.test(pathOnly));
  if (!route) {
    res.status(403).json({ error: "path not allowed" });
    return;
  }

  const outQuery = new URLSearchParams();
  for (const key of route.query) {
    const v = innerQuery.get(key);
    if (v !== null && /^[A-Za-z0-9_-]{1,20}$/.test(v)) outQuery.set(key, v);
  }
  if (outQuery.has("count")) {
    const n = Math.min(Math.max(parseInt(outQuery.get("count"), 10) || 10, 1), 20);
    outQuery.set("count", String(n));
  }

  const key = process.env.RIOT_API_KEY;
  if (!key) {
    res.status(500).json({ error: "RIOT_API_KEY not configured on server" });
    return;
  }

  try {
    const qs = outQuery.toString();
    // `path` arrives already URL-decoded; re-encode each segment (Riot IDs can
    // contain spaces and non-ASCII characters).
    const encodedPath = pathOnly.split("/").map((s) => encodeURIComponent(s)).join("/");
    const url = "https://" + region + ".api.riotgames.com" + encodedPath + (qs ? "?" + qs : "");
    const r = await fetch(url, { headers: { "X-Riot-Token": key } });
    const data = await r.text();
    res.status(r.status);
    res.setHeader("content-type", "application/json");
    // Finished matches never change; short cache for the rest.
    res.setHeader(
      "cache-control",
      r.ok && /\/matches\/[A-Z0-9]+_\d+$/.test(pathOnly) ? "public, max-age=86400" : "no-store"
    );
    res.send(data);
  } catch (e) {
    res.status(502).json({ error: "upstream request failed" });
  }
};
