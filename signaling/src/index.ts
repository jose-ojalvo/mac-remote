/**
 * Mac Remote signaling server.
 *
 * It only puts the iPhone and the Mac in touch so they can negotiate their WebRTC connection.
 * It never sees the screen or the data: everything it relays is signed end to end
 * by the devices, and the final channel is encrypted (DTLS) directly between them.
 *
 * One room per Mac (room = the Mac's id). The Mac tells its room which iPhones are
 * paired with it: only those get in. A new iPhone can only get in while a
 * pairing is open and by presenting the room password derived from the QR code.
 * So knowing a Mac's id isn't enough to fill its room and lock its owner out.
 *
 * Uses Durable Objects with hibernation so idle connections don't cost anything.
 */

export interface Env {
  ROOMS: DurableObjectNamespace;
}

const ID_PATTERN = /^[0-9a-f]{32}$/;
const MAX_MESSAGE_BYTES = 64 * 1024;
const PASS_PATTERN = /^[0-9a-f]{64}$/;
/** Paired iPhones a Mac can have. */
const MAX_ALLOWED_PHONES = 64;
/** Not-yet-paired iPhones allowed in a room at once (with the current QR password). */
const MAX_PENDING_PHONES = 2;
/** A pairing can't stay open longer than this. */
const MAX_PAIRING_TTL_MS = 15 * 60_000;
/** Close code when an iPhone isn't allowed in the room. */
const CLOSE_NOT_PAIRED = 4003;
/** Tolerance for the signed time on connect (same as for signed messages). */
const MAX_CLOCK_SKEW_MS = 120_000;
/** Prefix of what the device signs when connecting. Must match SignalingAuth (Swift). */
const AUTH_CONTEXT = "macremote-ws1";
/** Messages per connection and window: a normal negotiation sends a few dozen. */
const RATE_LIMIT_MESSAGES = 120;
const RATE_LIMIT_WINDOW_MS = 10_000;

type Role = "mac" | "phone";

interface RoomConfig {
  allowed: string[];
  pairing: { pass: string; until: number } | null;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);

    if (url.pathname === "/health") {
      return new Response("ok");
    }
    // Server time: devices sign with it even if their own clock is off.
    if (url.pathname === "/time") {
      return Response.json({ now: Date.now() }, { headers: { "Cache-Control": "no-store" } });
    }
    if (url.pathname !== "/ws") {
      return new Response("Not found", { status: 404 });
    }
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("Expected WebSocket", { status: 426 });
    }

    const room = url.searchParams.get("room") ?? "";
    const id = url.searchParams.get("id") ?? "";
    const role = url.searchParams.get("role") ?? "";
    if (!ID_PATTERN.test(room) || !ID_PATTERN.test(id) || (role !== "mac" && role !== "phone")) {
      return new Response("Bad parameters", { status: 400 });
    }
    if (role === "mac" && id !== room) {
      return new Response("A Mac can only join its own room", { status: 403 });
    }
    // Each device proves it holds the private key for its id. That way nobody can
    // take over a Mac's room or impersonate an iPhone even if they know its id.
    const auth = await verifyAuth(url, room, id, role);
    if (auth !== "ok") {
      return new Response(auth === "clock-skew" ? "Clock skew" : "Bad signature", { status: 401 });
    }
    const pass = url.searchParams.get("pair");
    if (pass !== null && !PASS_PATTERN.test(pass)) {
      return new Response("Bad parameters", { status: 400 });
    }

    const stub = env.ROOMS.get(env.ROOMS.idFromName(room));
    return stub.fetch(request);
  },
};

/**
 * Checks key, ts and sig from the URL: id = first 16 bytes of SHA-256(key) in hex, the
 * time is within tolerance and sig is the Ed25519 signature of `macremote-ws1|room|id|role|ts`.
 */
export async function verifyAuth(
  url: URL, room: string, id: string, role: string, now = Date.now(),
): Promise<"ok" | "bad" | "clock-skew"> {
  const key = fromBase64URL(url.searchParams.get("key") ?? "");
  const sig = fromBase64URL(url.searchParams.get("sig") ?? "");
  const tsText = url.searchParams.get("ts") ?? "";
  if (!key || key.length !== 32 || !sig || sig.length !== 64 || !/^\d{1,16}$/.test(tsText)) return "bad";

  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", key));
  const derived = Array.from(digest.slice(0, 16), (b) => b.toString(16).padStart(2, "0")).join("");
  if (derived !== id) return "bad";

  try {
    const publicKey = await crypto.subtle.importKey("raw", key, { name: "Ed25519" }, false, ["verify"]);
    const signed = new TextEncoder().encode(`${AUTH_CONTEXT}|${room}|${id}|${role}|${tsText}`);
    if (!(await crypto.subtle.verify({ name: "Ed25519" }, publicKey, sig, signed))) return "bad";
  } catch {
    return "bad";
  }
  // The time is checked last: that way only a genuine signer learns about the clock skew.
  return Math.abs(now - Number(tsText)) > MAX_CLOCK_SKEW_MS ? "clock-skew" : "ok";
}

function fromBase64URL(text: string): Uint8Array | null {
  if (!/^[A-Za-z0-9_-]*$/.test(text) || text.length === 0) return null;
  const base64 = text.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (text.length % 4)) % 4);
  try {
    return Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
  } catch {
    return null;
  }
}

export class Room implements DurableObject {
  /** Message count per connection (lost on hibernation, which only happens when there's no traffic). */
  private readonly rates = new Map<WebSocket, { start: number; count: number }>();
  /** In-memory copy of the stored configuration (reloaded after hibernation). */
  private config: RoomConfig | null = null;

  constructor(private readonly state: DurableObjectState, _env: Env) {
    // Answer clients' "ping" without waking the object.
    this.state.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const id = url.searchParams.get("id")!;
    const role = url.searchParams.get("role") as Role;

    let pass: string | null = null;
    if (role === "phone") {
      const config = await this.loadConfig();
      if (!config.allowed.includes(id)) {
        // Not paired: only with the password of the pairing that's open right now.
        const given = url.searchParams.get("pair");
        if (!this.pairingOpen(config) || given !== config.pairing!.pass) return this.refuse();
        const others = this.pendingPhones(config).filter((ws) => this.idOf(ws) !== id);
        if (others.length >= MAX_PENDING_PHONES) {
          return new Response("Room is full", { status: 429 });
        }
        pass = given;
      }
    }

    // If the same device reconnects, the new connection replaces the old one.
    for (const old of this.state.getWebSockets(`id:${id}`)) {
      old.close(4000, "replaced");
    }

    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    this.state.acceptWebSocket(server, pass ? [`role:${role}`, `id:${id}`, "pending"] : [`role:${role}`, `id:${id}`]);
    if (pass) server.serializeAttachment({ pass });

    if (role === "mac") {
      this.broadcastToPhones({ type: "presence", peer: id, online: true });
      for (const phone of this.state.getWebSockets("role:phone")) {
        this.send(server, { type: "presence", peer: this.idOf(phone), online: true });
      }
    } else {
      const mac = this.state.getWebSockets("role:mac")[0];
      this.send(server, { type: "presence", peer: mac ? this.idOf(mac) : null, online: Boolean(mac) });
      if (mac) this.send(mac, { type: "presence", peer: id, online: true });
    }

    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (!this.withinRate(ws)) {
      ws.close(4008, "rate-limited");
      return;
    }
    if (typeof message !== "string" || message.length > MAX_MESSAGE_BYTES) {
      this.send(ws, { type: "error", code: "bad-message" });
      return;
    }

    let parsed: { type?: string; to?: string; data?: unknown } | null;
    try {
      parsed = JSON.parse(message);
    } catch {
      this.send(ws, { type: "error", code: "bad-json" });
      return;
    }

    if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
      this.send(ws, { type: "error", code: "bad-message" });
      return;
    }
    const fromRole = this.roleOf(ws);

    if (parsed.type === "room" && fromRole === "mac") {
      const config = parseRoomConfig(parsed);
      if (!config) {
        this.send(ws, { type: "error", code: "bad-message" });
        return;
      }
      await this.saveConfig(config);
      this.send(ws, { type: "room-ok" });
      return;
    }

    if (parsed.type !== "signal" || typeof parsed.to !== "string" || !ID_PATTERN.test(parsed.to)) {
      this.send(ws, { type: "error", code: "bad-message" });
      return;
    }

    // An unpaired iPhone loses its room access as soon as pairing closes.
    if (fromRole === "phone" && !this.mayStay(ws, await this.loadConfig())) {
      this.expel(ws);
      return;
    }
    const target = this.state.getWebSockets(`id:${parsed.to}`)[0];
    // iPhones only talk to the Mac, and the Mac only to the iPhones.
    if (!target || this.roleOf(target) === fromRole) {
      this.send(ws, { type: "error", code: "peer-offline", peer: parsed.to });
      return;
    }

    this.send(target, { type: "signal", from: this.idOf(ws), data: parsed.data });
  }

  async webSocketClose(ws: WebSocket, code: number): Promise<void> {
    this.handleGone(ws);
    try {
      ws.close(code === 1005 ? 1000 : code, "closed");
    } catch {
      // Already closed.
    }
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    this.handleGone(ws);
  }

  private async loadConfig(): Promise<RoomConfig> {
    this.config ??= (await this.state.storage.get<RoomConfig>("config")) ?? { allowed: [], pairing: null };
    return this.config;
  }

  /** Stores the configuration and kicks out iPhones that are no longer allowed. */
  private async saveConfig(config: RoomConfig): Promise<void> {
    this.config = config;
    await this.state.storage.put("config", config);
    for (const phone of this.state.getWebSockets("role:phone")) {
      if (!this.mayStay(phone, config)) this.expel(phone);
    }
  }

  private pairingOpen(config: RoomConfig, now = Date.now()): boolean {
    return config.pairing !== null && config.pairing.until > now;
  }

  /** Unpaired iPhones still inside with the current password. */
  private pendingPhones(config: RoomConfig): WebSocket[] {
    return this.state.getWebSockets("pending").filter((ws) => this.mayStay(ws, config) && !config.allowed.includes(this.idOf(ws)));
  }

  private mayStay(phone: WebSocket, config: RoomConfig): boolean {
    if (config.allowed.includes(this.idOf(phone))) return true;
    const attachment = phone.deserializeAttachment() as { pass?: string } | null;
    return this.pairingOpen(config) && attachment?.pass === config.pairing!.pass;
  }

  /** Accepts the WebSocket only to say why it can't enter: the client reads it and doesn't retry. */
  private refuse(): Response {
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    server.accept();
    server.send(JSON.stringify({ type: "error", code: "not-paired" }));
    server.close(CLOSE_NOT_PAIRED, "not-paired");
    return new Response(null, { status: 101, webSocket: client });
  }

  private expel(phone: WebSocket): void {
    this.send(phone, { type: "error", code: "not-paired" });
    try {
      phone.close(CLOSE_NOT_PAIRED, "not-paired");
    } catch {
      // Already closed.
    }
  }

  private withinRate(ws: WebSocket, now = Date.now()): boolean {
    const rate = this.rates.get(ws);
    if (!rate || now - rate.start > RATE_LIMIT_WINDOW_MS) {
      this.rates.set(ws, { start: now, count: 1 });
      return true;
    }
    rate.count += 1;
    return rate.count <= RATE_LIMIT_MESSAGES;
  }

  private handleGone(ws: WebSocket): void {
    this.rates.delete(ws);
    const id = this.idOf(ws);
    // If there's already another connection with the same id (reconnect), don't announce a disconnect.
    const stillThere = this.state.getWebSockets(`id:${id}`).some((other) => other !== ws);
    if (stillThere) return;

    if (this.roleOf(ws) === "mac") {
      this.broadcastToPhones({ type: "presence", peer: id, online: false });
    } else {
      const mac = this.state.getWebSockets("role:mac")[0];
      if (mac) this.send(mac, { type: "presence", peer: id, online: false });
    }
  }

  private broadcastToPhones(payload: unknown): void {
    for (const phone of this.state.getWebSockets("role:phone")) this.send(phone, payload);
  }

  private send(ws: WebSocket, payload: unknown): void {
    try {
      ws.send(JSON.stringify(payload));
    } catch {
      // The socket is closing; it'll be cleaned up in webSocketClose.
    }
  }

  private tags(ws: WebSocket): string[] {
    return this.state.getTags(ws);
  }

  private idOf(ws: WebSocket): string {
    return this.tags(ws).find((t) => t.startsWith("id:"))!.slice(3);
  }

  private roleOf(ws: WebSocket): Role {
    return this.tags(ws).includes("role:mac") ? "mac" : "phone";
  }
}

/** Validates the Mac's `{type:"room", allowed:[ids], pairing:{pass, ttl}|null}`. */
export function parseRoomConfig(message: Record<string, unknown>, now = Date.now()): RoomConfig | null {
  const { allowed, pairing } = message as { allowed?: unknown; pairing?: unknown };
  if (!Array.isArray(allowed) || allowed.length > MAX_ALLOWED_PHONES) return null;
  if (!allowed.every((id) => typeof id === "string" && ID_PATTERN.test(id))) return null;
  if (pairing === null || pairing === undefined) return { allowed: [...new Set(allowed as string[])], pairing: null };
  const { pass, ttl } = pairing as { pass?: unknown; ttl?: unknown };
  if (typeof pass !== "string" || !PASS_PATTERN.test(pass)) return null;
  if (typeof ttl !== "number" || !Number.isInteger(ttl) || ttl < 0 || ttl > MAX_PAIRING_TTL_MS) return null;
  return { allowed: [...new Set(allowed as string[])], pairing: { pass, until: now + ttl } };
}
