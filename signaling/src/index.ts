/**
 * Servidor de enlace (señalización) de Mac Remote.
 *
 * Solo pone en contacto al iPhone y al Mac para que negocien su conexión WebRTC.
 * No ve la pantalla ni los datos: todo lo que reenvía va firmado de punta a punta
 * por los dispositivos, y el canal final va cifrado (DTLS) directamente entre ellos.
 *
 * Una sala por Mac (room = id del Mac). El Mac le dice a su sala qué iPhones tiene
 * emparejados: solo esos entran. Un iPhone nuevo solo entra mientras hay un
 * emparejamiento abierto y presentando la contraseña de sala que se deriva del QR.
 * Así, conocer el id de un Mac no basta para llenar su sala y dejar fuera a su dueño.
 *
 * Usa Durable Objects con hibernación para que las conexiones inactivas no consuman.
 */

export interface Env {
  ROOMS: DurableObjectNamespace;
}

const ID_PATTERN = /^[0-9a-f]{32}$/;
const MAX_MESSAGE_BYTES = 64 * 1024;
const PASS_PATTERN = /^[0-9a-f]{64}$/;
/** iPhones emparejados que un Mac puede tener. */
const MAX_ALLOWED_PHONES = 64;
/** iPhones aún sin emparejar a la vez en una sala (con la contraseña del QR vigente). */
const MAX_PENDING_PHONES = 2;
/** Un emparejamiento no puede quedar abierto más de esto. */
const MAX_PAIRING_TTL_MS = 15 * 60_000;
/** Código de cierre cuando un iPhone no puede estar en la sala. */
const CLOSE_NOT_PAIRED = 4003;
/** Margen para la hora firmada al conectar (igual que el de los mensajes firmados). */
const MAX_CLOCK_SKEW_MS = 120_000;
/** Prefijo de lo que firma el dispositivo al conectar. Debe coincidir con SignalingAuth (Swift). */
const AUTH_CONTEXT = "macremote-ws1";
/** Mensajes por conexión y ventana: una negociación normal manda unas decenas. */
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
    // Hora del servidor: los dispositivos firman con ella aunque su reloj vaya desajustado.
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
    // Cada dispositivo demuestra que tiene la clave privada de su id. Así nadie puede
    // ocupar la sala de un Mac ni hacerse pasar por un iPhone aunque conozca su id.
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
 * Comprueba key, ts y sig de la URL: id = 16 primeros bytes de SHA-256(key) en hex, la
 * hora está dentro del margen y sig es la firma Ed25519 de `macremote-ws1|room|id|role|ts`.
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
  // La hora se mira al final: así solo se informa del desfase a quien firma de verdad.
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
  /** Cuenta de mensajes por conexión (se pierde al hibernar, que es cuando no hay tráfico). */
  private readonly rates = new Map<WebSocket, { start: number; count: number }>();
  /** Copia en memoria de la configuración guardada (se recarga tras hibernar). */
  private config: RoomConfig | null = null;

  constructor(private readonly state: DurableObjectState, _env: Env) {
    // Responde a los "ping" de los clientes sin despertar al objeto.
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
        // No emparejado: solo con la contraseña del emparejamiento abierto ahora.
        const given = url.searchParams.get("pair");
        if (!this.pairingOpen(config) || given !== config.pairing!.pass) return this.refuse();
        const others = this.pendingPhones(config).filter((ws) => this.idOf(ws) !== id);
        if (others.length >= MAX_PENDING_PHONES) {
          return new Response("Room is full", { status: 429 });
        }
        pass = given;
      }
    }

    // Si el mismo dispositivo se reconecta, la conexión nueva sustituye a la vieja.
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

    // Un iPhone sin emparejar pierde la sala en cuanto se cierra el emparejamiento.
    if (fromRole === "phone" && !this.mayStay(ws, await this.loadConfig())) {
      this.expel(ws);
      return;
    }
    const target = this.state.getWebSockets(`id:${parsed.to}`)[0];
    // Los iPhones solo hablan con el Mac, y el Mac con los iPhones.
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
      // Ya cerrado.
    }
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    this.handleGone(ws);
  }

  private async loadConfig(): Promise<RoomConfig> {
    this.config ??= (await this.state.storage.get<RoomConfig>("config")) ?? { allowed: [], pairing: null };
    return this.config;
  }

  /** Guarda la configuración y echa a los iPhones que ya no pueden estar. */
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

  /** iPhones sin emparejar que siguen dentro con la contraseña vigente. */
  private pendingPhones(config: RoomConfig): WebSocket[] {
    return this.state.getWebSockets("pending").filter((ws) => this.mayStay(ws, config) && !config.allowed.includes(this.idOf(ws)));
  }

  private mayStay(phone: WebSocket, config: RoomConfig): boolean {
    if (config.allowed.includes(this.idOf(phone))) return true;
    const attachment = phone.deserializeAttachment() as { pass?: string } | null;
    return this.pairingOpen(config) && attachment?.pass === config.pairing!.pass;
  }

  /** Acepta el WebSocket solo para decir por qué no puede entrar: el cliente lo lee y no insiste. */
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
      // Ya cerrado.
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
    // Si ya hay otra conexión con el mismo id (reconexión), no avisamos de desconexión.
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
      // El socket se está cerrando; se limpiará en webSocketClose.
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

/** Valida `{type:"room", allowed:[ids], pairing:{pass, ttl}|null}` del Mac. */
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
