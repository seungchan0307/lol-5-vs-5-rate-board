module.exports = async function handler(req, res) {
  const path = req.query.path;
  if (!path || typeof path !== "string" || !path.startsWith("/")) {
    res.status(400).json({ error: "missing or invalid 'path' query param" });
    return;
  }
  const region = (req.query.region || "asia").replace(/[^a-z0-9]/gi, "");
  const key = process.env.RIOT_API_KEY;
  if (!key) {
    res.status(500).json({ error: "RIOT_API_KEY not configured on server" });
    return;
  }
  try {
    const url = "https://" + region + ".api.riotgames.com" + path;
    const r = await fetch(url, { headers: { "X-Riot-Token": key } });
    const data = await r.text();
    res.status(r.status);
    res.setHeader("content-type", "application/json");
    res.send(data);
  } catch (e) {
    res.status(502).json({ error: "upstream request failed", detail: String(e) });
  }
};
