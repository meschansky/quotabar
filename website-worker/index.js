// First-party visit counting for quotabar.app.
//
// The page promises no analytics script, no cookies and no third-party
// requests, and that stays true: nothing here runs in the browser. The Worker
// already sees every request on its way to the assets, so it records the visit
// itself and hands back the untouched asset response.
//
// What is deliberately not recorded: the visitor's IP address, the full
// referring URL, and anything that would survive as an identifier past the day
// it was collected. See docs/privacy.md.

// The referrer is reduced to a bare hostname. The full URL can carry the
// referring page's own query string, which is not ours to keep.
function referrerHost(referer) {
	if (!referer) return "direct";
	try {
		return new URL(referer).hostname;
	} catch {
		return "unknown";
	}
}

// A per-day visitor token: IP and user agent hashed together with the current
// UTC date, so the same person counts once a day and the token is useless
// tomorrow. The IP itself is never written to the dataset.
async function visitorToken(request) {
	const ip = request.headers.get("cf-connecting-ip") || "";
	const ua = request.headers.get("user-agent") || "";
	const day = new Date().toISOString().slice(0, 10);
	const digest = await crypto.subtle.digest(
		"SHA-256",
		new TextEncoder().encode(`${ip}|${ua}|${day}`),
	);
	return [...new Uint8Array(digest)]
		.slice(0, 8)
		.map((b) => b.toString(16).padStart(2, "0"))
		.join("");
}

export default {
	async fetch(request, env, ctx) {
		const response = await env.ASSETS.fetch(request);

		// Only count a document as a visit. Stylesheets, images and the
		// favicon are the same person arriving once, and HEAD requests are
		// uptime checks rather than readers.
		const isPageView =
			request.method === "GET" &&
			(response.headers.get("content-type") || "").startsWith("text/html");

		if (isPageView && env.QuotaBar_Analytics) {
			const url = new URL(request.url);
			// writeDataPoint does not return a promise, but the hash does, so
			// the whole record is deferred rather than delaying the response.
			ctx.waitUntil(
				visitorToken(request).then((visitor) => {
					env.QuotaBar_Analytics.writeDataPoint({
						// One index only — Analytics Engine samples on it.
						indexes: [url.pathname.slice(0, 96)],
						blobs: [
							url.pathname,
							referrerHost(request.headers.get("referer")),
							request.cf?.country || "unknown",
							request.headers.get("user-agent") || "unknown",
							visitor,
						],
						doubles: [response.status],
					});
				}),
			);
		}

		return response;
	},
};
