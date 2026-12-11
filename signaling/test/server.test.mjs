// Signaling server tests.
//
// Without SIGNALING_URL it starts `wrangler dev` locally. With SIGNALING_URL=https://… it tests the
// deployed server (the same checks, except the one that fills up a room).
import { spawn } from "node:child_process";
import { createHash, generateKeyPairSync, randomBytes, sign } from "node:crypto";
import http from "node:http";
import https from "node:https";
import { after, before, describe, test } from "node:test";
import assert from "node:assert/strict";

const PORT = 8799;
let BASE = process.env.SIGNALING_URL ?? `http://127.0.0.1:${PORT}`;
const REMOTE = Boolean(process.env.SIGNALING_URL);
let wrangler;

before(async () => {
  if (!REMOTE) {
    wrangler = spawn("npx", ["wrangler", "dev", "--port", String(PORT), "--ip", "127.0.0.1"], {
      cwd: new URL("..", import.meta.url).pathname,
      stdio: ["ignore", "pipe", "pipe"],
      detached: true,
    });
  }
  const deadline = Date.now() + 60_000;
  while (Date.now() < deadline) {
    try {
      if ((await fetch(`${BASE}/health`)).ok) return;
    } catch {}
    await sleep(300);
  }
  throw new Error("The server didn't start");
});

after(() => {
  if (wrangler) process.kill(-wrangler.pid, "SIGTERM");
});

// MARK: - Helpers

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function device() {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const raw = Buffer.from(publicKey.export({ format: "jwk" }).x, "base64url");
  const id = createHash("sha256").update(raw).digest().subarray(0, 16).toString("hex");
  return { id, raw, privateKey };
}

function authParams(dev, room, role, { ts = Date.now(), signer = dev, idOverride, keyOverride } = {}) {
  const id = idOverride ?? dev.id;
  const signed = `macremote-ws1|${room}|${id}|${role}|${ts}`;
  const sig = sign(null, Buffer.from(signed), signer.privateKey).toString("base64url");
  return new URLSearchParams({ room, id, role, key: (keyOverride ?? dev.raw).toString("base64url"), ts: String(ts), sig });
}

function wsURL(params) {
  return `${BASE.replace(/^http/, "ws")}/ws?${params}`;
}

/** Does the handshake by hand so the HTTP status can be read when it's rejected. */
async function handshakeStatus(params, headers = {}) {
  return (await handshake(params, headers)).status;
}

function handshake(params, headers = {}) {
  const url = new URL(`${BASE}/ws?${params}`);
  const lib = url.protocol === "https:" ? https : http;
  return new Promise((resolve, reject) => {
    const req = lib.request(url, {
      headers: {
        Connection: "Upgrade",
        Upgrade: "websocket",
        "Sec-WebSocket-Version": "13",
        "Sec-WebSocket-Key": randomBytes(16).toString("base64"),
        ...headers,
      },
    });
    req.on("upgrade", (res, socket) => {
      socket.destroy();
      resolve({ status: res.statusCode, body: "" });
    });
    req.on("response", (res) => {
      let body = "";
      res.setEncoding("utf8");
      res.on("data", (chunk) => (body += chunk));
      res.on("end", () => resolve({ status: res.statusCode, body }));
    });
    req.on("error", reject);
    req.end();
  });
}

class Client {
  constructor(dev, room, role, options) {
    this.dev = dev;
    this.messages = [];
    this.waiters = [];
    this.closeInfo = null;
    const params = authParams(dev, room, role, options);
    if (options?.pair) params.set("pair", options.pair);
    this.ws = new WebSocket(wsURL(params));
    this.ws.addEventListener("message", (event) => {
      const data = event.data === "pong" ? "pong" : JSON.parse(event.data);
      this.messages.push(data);
      this.flush();
    });
    this.closed = new Promise((resolve) => {
      this.ws.addEventListener("close", (event) => {
        this.closeInfo = { code: event.code, reason: event.reason };
        resolve(this.closeInfo);
        this.flush();
      });
    });
    this.opened = new Promise((resolve, reject) => {
      this.ws.addEventListener("open", resolve);
      this.ws.addEventListener("error", reject);
    });
  }

  static async open(dev, room, role, options) {
    const client = new Client(dev, room, role, options);
    await client.opened;
    return client;
  }

  flush() {
    for (const waiter of [...this.waiters]) {
      const index = this.messages.findIndex(waiter.match);
      if (index >= 0) {
        this.waiters.splice(this.waiters.indexOf(waiter), 1);
        waiter.resolve(this.messages.splice(index, 1)[0]);
      }
    }
  }

  next(match = () => true, timeout = 5000) {
    return new Promise((resolve, reject) => {
      const waiter = { match, resolve };
      this.waiters.push(waiter);
      this.flush();
      setTimeout(() => {
        const i = this.waiters.indexOf(waiter);
        if (i >= 0) {
          this.waiters.splice(i, 1);
          reject(new Error(`Expected message not received within ${timeout} ms. Received: ${JSON.stringify(this.messages)}`));
        }
      }, timeout);
    });
  }

  /** Checks that NO message matching `match` arrives within `ms`. */
  async nothing(match = () => true, ms = 600) {
    await sleep(ms);
    assert.equal(this.messages.filter(match).length, 0, `Unexpected message: ${JSON.stringify(this.messages)}`);
  }

  send(payload) {
    this.ws.send(typeof payload === "string" ? payload : JSON.stringify(payload));
  }

  close() {
    this.ws.close(1000);
    return this.closed;
  }
}

const isPresence = (peer, online) => (m) => m.type === "presence" && m.peer === peer && m.online === online;
const isNotPaired = (m) => m.type === "error" && m.code === "not-paired";
const randomPass = () => randomBytes(32).toString("hex");

/** Connects the Mac and tells the server which iPhones it allows and whether a pairing is open. */
async function openRoom(mac, allowed = [], pairing = null) {
  const m = await Client.open(mac, mac.id, "mac");
  await configure(m, allowed, pairing);
  return m;
}

async function configure(m, allowed = [], pairing = null) {
  m.send({ type: "room", allowed: allowed.map((d) => d.id ?? d), pairing });
  await m.next((x) => x.type === "room-ok");
}

/** Opens an iPhone the server rejects: it must get not-paired and be closed with 4003. */
async function expectRefused(dev, room, options) {
  const c = await Client.open(dev, room, "phone", options);
  await c.next(isNotPaired);
  assert.equal((await c.closed).code, 4003);
}

// MARK: - Routes

describe("HTTP routes", () => {
  test("/time returns the server time", async () => {
    const before = Date.now();
    const res = await fetch(`${BASE}/time`);
    assert.equal(res.status, 200);
    const { now } = await res.json();
    assert.ok(Math.abs(now - before) < 10_000, `${now} vs ${before}`);
  });

  test("health answers ok", async () => {
    const res = await fetch(`${BASE}/health`);
    assert.equal(res.status, 200);
    assert.equal(await res.text(), "ok");
  });

  test("unknown route returns 404", async () => {
    assert.equal((await fetch(`${BASE}/otra`)).status, 404);
  });

  test("/ws without WebSocket returns 426", async () => {
    const mac = device();
    assert.equal((await fetch(`${BASE}/ws?${authParams(mac, mac.id, "mac")}`)).status, 426);
  });

  test("invalid parameters return 400", async () => {
    const mac = device();
    for (const [room, id, role] of [
      ["corto", mac.id, "mac"],
      [mac.id, "XYZ", "mac"],
      [mac.id, mac.id, "admin"],
      [mac.id.toUpperCase(), mac.id, "mac"],
    ]) {
      const params = new URLSearchParams({ room, id, role });
      assert.equal(await handshakeStatus(params), 400, `${room} ${id} ${role}`);
    }
  });

  test("a Mac can't join someone else's room", async () => {
    const mac = device();
    const other = device();
    assert.equal(await handshakeStatus(authParams(mac, other.id, "mac")), 403);
  });
});

// MARK: - Authentication

describe("signature on connect", () => {
  test("accepts a valid signature", async () => {
    const mac = device();
    assert.equal(await handshakeStatus(authParams(mac, mac.id, "mac")), 101);
  });

  test("rejects a missing signature", async () => {
    const mac = device();
    assert.equal(await handshakeStatus(new URLSearchParams({ room: mac.id, id: mac.id, role: "mac" })), 401);
  });

  test("rejects taking another Mac's id with a different key", async () => {
    const victim = device();
    const attacker = device();
    // Valid signature from the attacker, but their key doesn't match the victim's id.
    const params = authParams(attacker, victim.id, "mac", { idOverride: victim.id });
    assert.equal(await handshakeStatus(params), 401);
  });

  test("rejects the victim's key signed by someone else", async () => {
    const victim = device();
    const attacker = device();
    const params = authParams(victim, victim.id, "mac", { signer: attacker });
    assert.equal(await handshakeStatus(params), 401);
  });

  test("rejects a signature for another room or role", async () => {
    const mac = device();
    const phone = device();
    const params = authParams(phone, mac.id, "phone");
    params.set("role", "mac"); // reuses the signature with a different role
    params.set("room", phone.id);
    assert.equal(await handshakeStatus(params), 401);

    const other = device();
    const moved = authParams(phone, mac.id, "phone");
    moved.set("room", other.id);
    assert.equal(await handshakeStatus(moved), 401);
  });

  test("rejects out-of-window timestamps (and says it's the clock) and accepts in-window ones", async () => {
    const mac = device();
    for (const ts of [Date.now() - 200_000, Date.now() + 200_000]) {
      assert.deepEqual(await handshake(authParams(mac, mac.id, "mac", { ts })), { status: 401, body: "Clock skew" });
    }
    // With a forged signature nothing about the clock is revealed.
    const forged = authParams(mac, mac.id, "mac", { ts: Date.now() - 200_000, signer: device() });
    assert.deepEqual(await handshake(forged), { status: 401, body: "Bad signature" });
    assert.equal(await handshakeStatus(authParams(mac, mac.id, "mac", { ts: Date.now() - 60_000 })), 101);
  });

  test("rejects malformed keys and signatures", async () => {
    const mac = device();
    for (const [name, value] of [
      ["key", "!!"],
      ["key", Buffer.alloc(31).toString("base64url")],
      ["sig", "abc"],
      ["sig", Buffer.alloc(64).toString("base64url")],
      ["ts", "12.5"],
      ["ts", "-1"],
    ]) {
      const params = authParams(mac, mac.id, "mac");
      params.set(name, value);
      assert.equal(await handshakeStatus(params), 401, `${name}=${value}`);
    }
  });
});

// MARK: - Presence and relaying

describe("room", () => {
  test("presence: paired iPhone arrives before the Mac, the Mac joins and leaves", async () => {
    const mac = device();
    const phone = device();
    // The Mac already configured the room on another connection: it persists even after it leaves.
    await (await openRoom(mac, [phone])).close();
    const p = await Client.open(phone, mac.id, "phone");
    assert.deepEqual(await p.next(), { type: "presence", peer: null, online: false });

    const m = await Client.open(mac, mac.id, "mac");
    await p.next(isPresence(mac.id, true));
    await m.next(isPresence(phone.id, true));

    await m.close();
    await p.next(isPresence(mac.id, false));
    await p.close();
  });

  test("presence: iPhone arrives with the Mac already in, then leaves", async () => {
    const mac = device();
    const phone = device();
    const m = await openRoom(mac, [phone]);
    const p = await Client.open(phone, mac.id, "phone");
    await p.next(isPresence(mac.id, true));
    await m.next(isPresence(phone.id, true));
    await p.close();
    await m.next(isPresence(phone.id, false));
    await m.close();
  });

  test("relays between Mac and iPhone in both directions without touching the data", async () => {
    const mac = device();
    const phone = device();
    const m = await openRoom(mac, [phone]);
    const p = await Client.open(phone, mac.id, "phone");
    await p.next(isPresence(mac.id, true));

    const data = { body: "abc", signature: "ñ😀", key: "k", extra: [1, 2, { x: null }] };
    p.send({ type: "signal", to: mac.id, data });
    assert.deepEqual(await m.next((x) => x.type === "signal"), { type: "signal", from: phone.id, data });

    m.send({ type: "signal", to: phone.id, data: { answer: true } });
    assert.deepEqual(await p.next((x) => x.type === "signal"), { type: "signal", from: mac.id, data: { answer: true } });
    await m.close();
    await p.close();
  });

  test("an iPhone can't talk to another iPhone", async () => {
    const mac = device();
    const a = device();
    const b = device();
    await (await openRoom(mac, [a, b])).close();
    const pa = await Client.open(a, mac.id, "phone");
    const pb = await Client.open(b, mac.id, "phone");
    pa.send({ type: "signal", to: b.id, data: {} });
    assert.deepEqual(await pa.next((x) => x.type === "error"), { type: "error", code: "peer-offline", peer: b.id });
    await pb.nothing((x) => x.type === "signal");
    await pa.close();
    await pb.close();
  });

  test("absent recipient returns peer-offline", async () => {
    const mac = device();
    const phone = device();
    await (await openRoom(mac, [phone])).close();
    const p = await Client.open(phone, mac.id, "phone");
    p.send({ type: "signal", to: mac.id, data: {} });
    assert.deepEqual(await p.next((x) => x.type === "error"), { type: "error", code: "peer-offline", peer: mac.id });
    await p.close();
  });

  test("rooms are isolated", async () => {
    const macA = device();
    const macB = device();
    const phone = device();
    const a = await openRoom(macA, [phone]);
    const b = await openRoom(macB, [phone]);
    const p = await Client.open(phone, macA.id, "phone");
    await p.next(isPresence(macA.id, true));
    p.send({ type: "signal", to: macB.id, data: {} });
    await p.next((x) => x.type === "error" && x.code === "peer-offline");
    await b.nothing((x) => x.type === "signal");
    await Promise.all([a.close(), b.close(), p.close()]);
  });

  test("invalid messages return an error without dropping the connection", async () => {
    const mac = device();
    const m = await Client.open(mac, mac.id, "mac");
    m.send("{no es json");
    assert.equal((await m.next((x) => x.type === "error")).code, "bad-json");
    for (const bad of [{ type: "otro", to: mac.id }, { type: "signal" }, { type: "signal", to: "ZZ" }, [1, 2], null, 5]) {
      m.send(JSON.stringify(bad));
      assert.equal((await m.next((x) => x.type === "error")).code, "bad-message", JSON.stringify(bad));
    }
    m.ws.send(new Uint8Array([1, 2, 3]));
    assert.equal((await m.next((x) => x.type === "error")).code, "bad-message");
    m.send({ type: "signal", to: mac.id, data: "x".repeat(70 * 1024) });
    assert.equal((await m.next((x) => x.type === "error")).code, "bad-message");
    // Still alive.
    m.send("ping");
    assert.equal(await m.next((x) => x === "pong"), "pong");
    await m.close();
  });

  test("ping gets pong", async () => {
    const mac = device();
    const phone = device();
    await (await openRoom(mac, [phone])).close();
    const p = await Client.open(phone, mac.id, "phone");
    p.send("ping");
    assert.equal(await p.next((x) => x === "pong"), "pong");
    await p.close();
  });

  test("a reconnection replaces the previous one without announcing a disconnect", async () => {
    const mac = device();
    const phone = device();
    await (await openRoom(mac, [phone])).close();
    const p = await Client.open(phone, mac.id, "phone");
    const m1 = await Client.open(mac, mac.id, "mac");
    await p.next(isPresence(mac.id, true));
    const m2 = await Client.open(mac, mac.id, "mac");
    assert.equal((await m1.closed).code, 4000);
    await p.next(isPresence(mac.id, true));
    await p.nothing(isPresence(mac.id, false), 800);
    // Messages reach the new connection.
    p.send({ type: "signal", to: mac.id, data: 1 });
    await m2.next((x) => x.type === "signal");
    await m2.close();
    await p.close();
  });

  test("whoever floods the room with messages is disconnected", async () => {
    const mac = device();
    const phone = device();
    const m = await openRoom(mac, [phone]);
    const p = await Client.open(phone, mac.id, "phone");
    await p.next(isPresence(mac.id, true));
    for (let i = 0; i < 200; i++) p.send({ type: "signal", to: mac.id, data: i });
    assert.equal((await p.closed).code, 4008);
    // The Mac received at most the limit and is still connected.
    await sleep(300);
    assert.ok(m.messages.filter((x) => x.type === "signal").length <= 120);
    m.send("ping");
    assert.equal(await m.next((x) => x === "pong"), "pong");
    await m.close();
  });

  test("a Mac can't send to another Mac or to itself", async () => {
    const mac = device();
    const m = await Client.open(mac, mac.id, "mac");
    m.send({ type: "signal", to: mac.id, data: {} });
    assert.equal((await m.next((x) => x.type === "error")).code, "peer-offline");
    await m.close();
  });
});

// MARK: - Who can join the room

describe("room access", () => {
  test("an iPhone the Mac doesn't allow can't join, not even before the Mac configures its room", async () => {
    const mac = device();
    await expectRefused(device(), mac.id);
    const m = await openRoom(mac, [device()]);
    await expectRefused(device(), mac.id);
    await m.nothing(isPresence, 300);
    await m.close();
  });

  test("knowing the Mac's id isn't enough to fill its room", { skip: REMOTE }, async () => {
    const mac = device();
    const owner = device();
    const m = await openRoom(mac, [owner]);
    // Twenty new keys, all correctly signed: none get in.
    await Promise.all(Array.from({ length: 20 }, () => expectRefused(device(), mac.id)));
    // The owner still gets in without trouble.
    const p = await Client.open(owner, mac.id, "phone");
    await p.next(isPresence(mac.id, true));
    await Promise.all([p.close(), m.close()]);
  });

  test("during pairing, whoever has the QR password gets in, and nobody else", async () => {
    const mac = device();
    const pass = randomPass();
    const m = await openRoom(mac, [], { pass, ttl: 60_000 });
    await expectRefused(device(), mac.id);
    await expectRefused(device(), mac.id, { pair: randomPass() });

    const newcomer = device();
    const p = await Client.open(newcomer, mac.id, "phone", { pair: pass });
    await p.next(isPresence(mac.id, true));
    p.send({ type: "signal", to: mac.id, data: "pairRequest" });
    await m.next((x) => x.type === "signal" && x.from === newcomer.id);

    // The Mac accepts it: it joins the list and stays even after pairing closes.
    await configure(m, [newcomer], null);
    await p.nothing(isNotPaired, 300);
    p.send({ type: "signal", to: mac.id, data: "offer" });
    await m.next((x) => x.type === "signal" && x.data === "offer");
    await Promise.all([p.close(), m.close()]);
  });

  test("when pairing closes, whoever didn't pair is kicked out", async () => {
    const mac = device();
    const pass = randomPass();
    const m = await openRoom(mac, [], { pass, ttl: 60_000 });
    const p = await Client.open(device(), mac.id, "phone", { pair: pass });
    await p.next(isPresence(mac.id, true));
    await configure(m, [], null);
    await p.next(isNotPaired);
    assert.equal((await p.closed).code, 4003);
    await m.close();
  });

  test("a new pairing invalidates the previous one's password", async () => {
    const mac = device();
    const oldPass = randomPass();
    const m = await openRoom(mac, [], { pass: oldPass, ttl: 60_000 });
    const p = await Client.open(device(), mac.id, "phone", { pair: oldPass });
    await p.next(isPresence(mac.id, true));
    await configure(m, [], { pass: randomPass(), ttl: 60_000 });
    assert.equal((await p.closed).code, 4003);
    await expectRefused(device(), mac.id, { pair: oldPass });
    await m.close();
  });

  test("the password expires on its own even if the Mac doesn't say so", async () => {
    const mac = device();
    const pass = randomPass();
    const m = await openRoom(mac, [], { pass, ttl: 1_000 });
    const early = await Client.open(device(), mac.id, "phone", { pair: pass });
    await early.next(isPresence(mac.id, true));
    await sleep(1_300);
    await expectRefused(device(), mac.id, { pair: pass });
    // Whoever got in in time loses the room on their next message.
    early.send({ type: "signal", to: mac.id, data: {} });
    await early.next(isNotPaired);
    assert.equal((await early.closed).code, 4003);
    await m.close();
  });

  test("at most two unpaired iPhones at a time", { skip: REMOTE }, async () => {
    const mac = device();
    const pass = randomPass();
    const m = await openRoom(mac, [], { pass, ttl: 60_000 });
    const first = device();
    const clients = [await Client.open(first, mac.id, "phone", { pair: pass }), await Client.open(device(), mac.id, "phone", { pair: pass })];
    const params = authParams(device(), mac.id, "phone");
    params.set("pair", pass);
    assert.equal(await handshakeStatus(params), 429);
    // The same iPhone can replace its own connection.
    const again = await Client.open(first, mac.id, "phone", { pair: pass });
    await again.next(isPresence(mac.id, true));
    await Promise.all([again.close(), clients[1].close(), m.close()]);
  });

  test("removing an iPhone from the list kicks it out immediately", async () => {
    const mac = device();
    const phone = device();
    const m = await openRoom(mac, [phone]);
    const p = await Client.open(phone, mac.id, "phone");
    await p.next(isPresence(mac.id, true));
    await configure(m, [], null);
    await p.next(isNotPaired);
    assert.equal((await p.closed).code, 4003);
    await expectRefused(phone, mac.id);
    await m.close();
  });

  test("only the Mac configures its room, and only with valid data", async () => {
    const mac = device();
    const phone = device();
    const m = await openRoom(mac, [phone]);
    const p = await Client.open(phone, mac.id, "phone");
    await p.next(isPresence(mac.id, true));
    p.send({ type: "room", allowed: [device().id], pairing: null });
    assert.equal((await p.next((x) => x.type === "error")).code, "bad-message");

    for (const bad of [
      { allowed: "todos", pairing: null },
      { allowed: ["XYZ"], pairing: null },
      { allowed: Array.from({ length: 65 }, () => device().id), pairing: null },
      { allowed: [], pairing: { pass: "corta", ttl: 1000 } },
      { allowed: [], pairing: { pass: randomPass(), ttl: 16 * 60_000 } },
      { allowed: [], pairing: { pass: randomPass(), ttl: -1 } },
      { allowed: [], pairing: { pass: randomPass() } },
    ]) {
      m.send({ type: "room", ...bad });
      assert.equal((await m.next((x) => x.type === "error")).code, "bad-message", JSON.stringify(bad).slice(0, 80));
    }
    // The invalid data changed nothing: the iPhone is still in.
    await p.nothing(isNotPaired, 300);
    assert.equal(await handshakeStatus(new URLSearchParams({ ...Object.fromEntries(authParams(phone, mac.id, "phone")), pair: "no-hex" })), 400);
    await Promise.all([p.close(), m.close()]);
  });
});
