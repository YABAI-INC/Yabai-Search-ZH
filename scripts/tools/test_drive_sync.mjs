// Run: node scripts/tools/test_drive_sync.mjs   (the Google Drive sync in static/app.js, against a fake Drive)
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source = readFileSync(new URL("../../yabai_search/static/app.js", import.meta.url), "utf8");
const between = (from, to) => {
    const start = source.indexOf(from);
    const end = source.indexOf(to, start);
    assert.ok(start >= 0 && end > start, `app.js section not found: ${from}`);
    return source.slice(start, end);
};
const code =
    between("// --- Google Drive sync", '// "Log in" comes back') + between("function loadWordLists", "function createWordList");

const word = (text) => ({ simplified: text, traditional: text, pinyin: "" });
const list = (id, name, ...words) => ({ id, name, words: words.map(word) });
const favorites = (...words) => [list("favorites", "Favorites", ...words)];

function makeDrive(wordLists, settings = {}) {
    const drive = { file: wordLists && { updatedAt: 1, settings, wordLists }, readStatus: 200, writeStatus: 200, writes: 0, onRead: null };
    const answer = (status, body) => ({
        ok: status < 400, status, json: async () => structuredClone(body), text: async () => (typeof body === "string" ? body : JSON.stringify(body)),
    });
    drive.fetch = async (url, options = {}) => {
        if (url === "/api/google/token") return answer(200, { access_token: "t", expires_at: Date.now() / 1000 + 3600 });
        if (options.method === "PATCH" || options.method === "POST") {
            if (drive.writeStatus !== 200) return answer(drive.writeStatus, {});
            const body = options.method === "PATCH" ? options.body : options.body.split("\r\n\r\n")[2].split("\r\n--")[0];
            drive.file = JSON.parse(body);
            drive.writes += 1;
            return answer(200, { id: "file" });
        }
        if (url.includes("alt=media")) {
            const result = answer(drive.readStatus, drive.raw ?? drive.file);
            drive.onRead?.();
            return result;
        }
        return answer(200, { files: drive.file ? [{ id: "file" }] : [] });
    };
    drive.words = (id = "favorites") => drive.file.wordLists.find((l) => l.id === id)?.words.map((w) => w.simplified).join("");
    return drive;
}

// One browser. open() loads the page; its local storage stays between loads.
function makeDevice(drive, email = "a@example.com") {
    class Storage {
        constructor() { this.map = new Map(); }
        get length() { return this.map.size; }
        key(i) { return [...this.map.keys()][i]; }
        getItem(k) { return this.map.has(k) ? this.map.get(k) : null; }
    }
    const setItem = function (k, v) { this.map.set(k, String(v)); };
    const removeItem = function (k) { this.map.delete(k); };
    const device = { localStorage: new Storage(), sessionStorage: new Storage(), reloads: 0, email };
    device.open = async () => {
        Storage.prototype.setItem = setItem;
        Storage.prototype.removeItem = removeItem;
        let timer = null;
        const window = { __google: { email: device.email, drive: true }, localStorage: device.localStorage, addEventListener() {} };
        const page = new Function(
            "window", "localStorage", "sessionStorage", "Storage", "fetch", "document", "location", "setTimeout", "clearTimeout", "console",
            `${code}; return { save: saveWordLists, lists: loadWordLists, queue: () => driveQueue };`,
        )(
            window, device.localStorage, device.sessionStorage, Storage, drive.fetch, { dispatchEvent() {}, addEventListener() {} },
            { reload() { device.reloads += 1; } }, (run) => { timer = run; return 1; }, () => { timer = null; }, { warn() {} },
        );
        page.settle = async () => {
            await page.queue();
            if (timer) { const run = timer; timer = null; run(); await page.queue(); }
        };
        page.set = (...words) => page.save(page.lists().map((l) => (l.id === "favorites" ? { ...l, words: words.map(word) } : l)));
        page.words = () => page.lists()[0].words.map((w) => w.simplified).join("");
        await page.settle();
        return page;
    };
    return device;
}

const tests = {
    async "a new device gets the saved words"() {
        const drive = makeDrive(favorites("国", "家"));
        const page = await makeDevice(drive).open();
        assert.equal(page.words(), "国家");
        assert.equal(drive.words(), "国家");
        assert.equal(drive.writes, 0); // nothing to add
    },
    async "a setting changed before the first sign-in does not empty the saved lists"() {
        const drive = makeDrive(favorites("国", "家"), { "yabai-theme": "light" });
        const device = makeDevice(drive);
        device.localStorage.map.set("yabai-theme", "dark").set("yabai-other", "1").set("yabai-sync-updated", String(Date.now()));
        const page = await device.open();
        assert.equal(drive.words(), "国家");
        assert.equal(page.words(), "国家");
        assert.deepEqual(drive.file.settings, { "yabai-theme": "light", "yabai-other": "1" });
        assert.equal(device.reloads, 1);
    },
    async "words saved before the first sign-in are added to the saved ones"() {
        const drive = makeDrive(favorites("国"));
        const device = makeDevice(drive);
        device.localStorage.map.set("yabai-word-lists", JSON.stringify(favorites("家", "国")));
        await device.open();
        assert.equal(drive.words(), "国家");
    },
    async "a failed or damaged download uploads nothing"() {
        for (const [status, raw] of [[500], [403], [200, '{"wordLists": [']]) {
            const drive = makeDrive(favorites("国", "家"));
            Object.assign(drive, { readStatus: status, raw });
            const page = await makeDevice(drive).open();
            page.set("新");
            await page.settle();
            assert.equal(drive.writes, 0);
            assert.equal(page.words(), "新"); // the change stays here ...
            Object.assign(drive, { readStatus: 200, raw: undefined });
            page.set("新", "又");
            await page.settle();
            assert.equal(drive.words(), "国家新又"); // ... and is merged once Drive answers
        }
    },
    async "two open devices keep each other's new words"() {
        const drive = makeDrive(favorites("国"));
        const [a, b] = [await makeDevice(drive).open(), await makeDevice(drive).open()];
        b.set("国", "乙");
        await b.settle();
        a.set("国", "甲");
        await a.settle();
        assert.deepEqual([...drive.words()].sort(), [..."国甲乙"].sort());
        assert.deepEqual([...a.words()].sort(), [..."国甲乙"].sort());
    },
    async "a removed word stays removed on every device"() {
        const drive = makeDrive(favorites("国", "家", "人"));
        const [first, second] = [makeDevice(drive), makeDevice(drive)];
        const [a, b] = [await first.open(), await second.open()];
        a.set("国", "人");
        await a.settle();
        b.set("国", "家", "人", "新");
        await b.settle();
        assert.equal(drive.words(), "国人新");
        assert.equal((await first.open()).words(), "国人新");
    },
    async "removed and renamed lists follow; a list changed elsewhere survives its removal"() {
        const drive = makeDrive([...favorites("国"), list("x", "X", "一"), list("y", "Y", "二"), list("z", "Z", "三")]);
        const [a, b] = [await makeDevice(drive).open(), await makeDevice(drive).open()];
        a.save(a.lists().filter((l) => l.id !== "x" && l.id !== "y").map((l) => (l.id === "z" ? { ...l, name: "Zed" } : l)));
        await a.settle();
        b.save(b.lists().map((l) => (l.id === "y" ? { ...l, words: [word("二"), word("四")] } : l)));
        await b.settle();
        assert.deepEqual(drive.file.wordLists.map((l) => l.name).sort(), ["Favorites", "Y", "Zed"]);
        assert.equal(drive.words("y"), "二四");
    },
    async "a new order is kept, with the other device's new word after it"() {
        const drive = makeDrive(favorites("一", "二", "三"));
        const [a, b] = [await makeDevice(drive).open(), await makeDevice(drive).open()];
        a.set("一", "二", "三", "四");
        await a.settle();
        b.set("三", "二", "一");
        await b.settle();
        assert.equal(drive.words(), "三二一四");
    },
    async "each device's setting change survives, and so does a removed setting"() {
        const drive = makeDrive(favorites(), { "yabai-a": "1", "yabai-b": "1", "yabai-c": "1" });
        const [first, second] = [makeDevice(drive), makeDevice(drive)];
        const a = await first.open();
        a.set("一"); // local storage is per device: change it directly, as the page's settings code does
        first.localStorage.map.set("yabai-a", "2");
        first.localStorage.map.delete("yabai-c");
        await a.settle();
        const b = await second.open();
        second.localStorage.map.set("yabai-b", "2");
        b.set("一", "二");
        await b.settle();
        assert.deepEqual(drive.file.settings, { "yabai-a": "2", "yabai-b": "2" });
    },
    async "a change made while Drive is being read is not lost"() {
        const drive = makeDrive(favorites("国"));
        const page = await makeDevice(drive).open();
        drive.onRead = () => { drive.onRead = null; page.set("国", "甲", "乙"); };
        page.set("国", "甲");
        await page.settle();
        await page.settle();
        assert.equal(drive.words(), "国甲乙");
    },
    async "a failed upload is sent with the next one"() {
        const drive = makeDrive(favorites("国"));
        const device = makeDevice(drive);
        const page = await device.open();
        drive.writeStatus = 500;
        page.set("国", "甲");
        await page.settle();
        assert.equal(drive.words(), "国");
        drive.writeStatus = 200;
        await device.open();
        assert.equal(drive.words(), "国甲");
    },
    async "another Google account's last sync never removes words"() {
        const device = makeDevice(makeDrive(favorites("国")));
        await device.open();
        const drive = makeDrive(favorites("家"));
        const other = makeDevice(drive, "b@example.com");
        other.localStorage.map = device.localStorage.map;
        await other.open();
        assert.equal(drive.words(), "家国");
    },
    async "no file yet, or one removed in Drive: this browser's copy is uploaded"() {
        const drive = makeDrive(null);
        const page = await makeDevice(drive).open();
        assert.equal(drive.writes, 1);
        page.set("国");
        await page.settle();
        assert.equal(drive.words(), "国");
        drive.file = null;
        drive.readStatus = 404;
        page.set("国", "家");
        await page.settle();
        assert.equal(drive.words(), "国家");
    },
    async "the data is stable: opening again writes nothing"() {
        const drive = makeDrive([list("own-id", "Favorites", "国")], { "yabai-z": "1", "yabai-a": "1" });
        const device = makeDevice(drive);
        await device.open();
        const writes = drive.writes;
        await device.open();
        await device.open();
        assert.equal(drive.writes, writes);
        assert.equal(drive.file.wordLists.length, 1); // two Favorites lists became one
    },
};

let failed = 0;
for (const [name, run] of Object.entries(tests)) {
    try {
        await run();
        console.log(`ok   ${name}`);
    } catch (error) {
        failed += 1;
        console.log(`FAIL ${name}\n${error.message}`);
    }
}
if (failed) process.exit(1);
