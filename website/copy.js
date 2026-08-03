// First-party, no dependencies: copy the install command and say so.
for (const [button, state] of [["copy", "copy-state"], ["copy2", "copy-state2"]]) {
    const el = document.getElementById(button);
    if (!el) continue;
    el.addEventListener("click", async () => {
        const text = "brew install --cask bbastia/tap/quotabar";
        const badge = document.getElementById(state);
        try {
            await navigator.clipboard.writeText(text);
            badge.textContent = "copied";
        } catch {
            badge.textContent = "press ⌘C";
        }
        setTimeout(() => { badge.textContent = "copy"; }, 1800);
    });
}
