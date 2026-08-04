#!/usr/bin/env bash
# Read the quotabar.app visit counts out of Workers Analytics Engine.
#
# The Worker in website-worker/index.js writes one data point per page view.
# There is no dashboard for Analytics Engine, so this queries the SQL API.
#
# Needs:
#   CLOUDFLARE_ACCOUNT_ID   dashboard URL, or `npx wrangler whoami`
#   CLOUDFLARE_API_TOKEN    a token with Account Analytics:Read
#
# Column mapping, matching writeDataPoint in website-worker/index.js:
#   blob1 path   blob2 referrer host   blob3 country   blob4 user agent
#   blob5 per-day visitor token        double1 status
set -euo pipefail

: "${CLOUDFLARE_ACCOUNT_ID:?set CLOUDFLARE_ACCOUNT_ID}"
: "${CLOUDFLARE_API_TOKEN:?set CLOUDFLARE_API_TOKEN}"

DAYS="${1:-7}"

query() {
	curl -sS \
		"https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/analytics_engine/sql" \
		-H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
		--data-raw "$1"
}

# The API returns JSON; keep the formatting dumb so this stays dependency-free
# beyond curl and python3.
show() {
	python3 -c '
import json, sys
d = json.load(sys.stdin)
rows = d.get("data")
if rows is None:
    print("  query failed:", json.dumps(d)[:400]); sys.exit(0)
if not rows:
    print("  (no data yet)"); sys.exit(0)
cols = list(rows[0].keys())
w = [max(len(c), max(len(str(r[c])) for r in rows)) for c in cols]
print("  " + "  ".join(c.ljust(n) for c, n in zip(cols, w)))
for r in rows:
    print("  " + "  ".join(str(r[c]).ljust(n) for c, n in zip(cols, w)))
'
}

echo "Visits per day (last ${DAYS}d)"
query "
  SELECT toDate(timestamp) AS day,
         sum(_sample_interval) AS views,
         count(DISTINCT blob5) AS visitors
  FROM "QuotaBar_Analytics"
  WHERE timestamp > now() - INTERVAL '${DAYS}' DAY
  GROUP BY day ORDER BY day DESC
" | show

echo
echo "Where they came from (last ${DAYS}d)"
query "
  SELECT blob2 AS referrer, sum(_sample_interval) AS views
  FROM "QuotaBar_Analytics"
  WHERE timestamp > now() - INTERVAL '${DAYS}' DAY
  GROUP BY referrer ORDER BY views DESC LIMIT 20
" | show

echo
echo "Countries (last ${DAYS}d)"
query "
  SELECT blob3 AS country, sum(_sample_interval) AS views
  FROM "QuotaBar_Analytics"
  WHERE timestamp > now() - INTERVAL '${DAYS}' DAY
  GROUP BY country ORDER BY views DESC LIMIT 15
" | show
