// Run: node scripts/tools/test_search_busy.mjs   (what static/app.js does when the server is busy)
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source = readFileSync(new URL("../../yabai_search/static/app.js", import.meta.url), "utf8");
const start = source.indexOf("const BUSY_RETRIES");
const end = source.indexOf("// Prefetch a page's API responses", start);
assert.ok(start >= 0 && end > start);

function page(answers) {
    const waits = [];
    let asked = 0;
    const search = new Function(
        "fetch", "setTimeout", "recordPhase", "recordServerDebug", "recordNetworkTiming",
        `${source.slice(start, end)}; return fetchSearchPart;`,
    )(
        async () => answers[Math.min(asked++, answers.length - 1)](),
        (run, ms) => { waits.push(ms); run(); }, () => {}, () => {}, () => {},
    );
    return { search, waits, asked: () => asked };
}
const ok = () => Response.json({ results: [1] });
const busy = (retry) => () => Response.json({ detail: "busy" }, { status: 503, headers: retry ? { "Retry-After": retry } : {} });

let p = page([busy("1"), busy("60"), busy(), ok]);
assert.deepEqual((await p.search("full", "/api/search?q=a")).results, [1]);
assert.deepEqual(p.waits, [1000, 3000, 1000]);
// It gives up in the end, and a page fetched ahead gives up at once; neither is taken for "no results".
p = page([busy("1")]);
await assert.rejects(p.search("full", "/api/search?q=a"), /503/);
assert.equal(p.asked(), 6);
p = page([busy("1")]);
await assert.rejects(p.search("full", "/api/search?q=a", { silent: true }), /503/);
assert.equal(p.asked(), 1);
p = page([() => Response.json({ detail: "x" }, { status: 422 })]);
await assert.rejects(p.search("full", "/api/search?q=a"), /422/);
assert.equal(p.asked(), 1);
console.log("busy server rules ok");
