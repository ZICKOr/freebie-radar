import assert from "node:assert/strict";
import { once } from "node:events";
import { request as httpRequest, type IncomingMessage, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, test } from "node:test";
import { Hono } from "hono";
import { createNodeWebSocket } from "@hono/node-ws";
import { serve } from "@hono/node-server";
import type { PushItemPayload } from "../src/server/push-ws.ts";

/**
 * App 长连接（GET /api/push/ws）——
 *
 * 这里用**真 HTTP + 真 WebSocket**，不 mock 连接：
 *   1. 无 cookie / 无效 session → 升级前就被 401 拒掉；
 *   2. 同一用户两条连接都收到 broadcast；
 *   3. 另一个用户的连接收不到；
 *   4. 连接关闭后再 broadcast 不报错、也不投递；
 *   5. 心跳阈值注入成毫秒级：不回任何消息的连接会被清理，表里也移除；
 *   6. 全站群推只发给「在线 + 没有 enabled 个人配置」的用户，同一条不重复。
 */

process.env.DATABASE_PATH = ":memory:";
process.env.SITE_MODE = "public";
delete process.env.LOGIN_REQUIRED;
process.env.NODE_ENV = "test";
process.env.ADMIN_TOKEN = "test-admin";
process.env.AI_BASE_URL = "";
process.env.PUSH_CHANNEL = "none";
process.env.ENABLE_SCHEDULER = "false";
delete process.env.SITE_FEED_TOKEN;

const db = await import("../src/server/db.ts");
const pushWs = await import("../src/server/push-ws.ts");
const { registerApi } = await import("../src/server/routes.ts");

const app = new Hono();
const nodeWebSocket = createNodeWebSocket({ app });
const server: Server = serve({ fetch: app.fetch, port: 0, hostname: "127.0.0.1" }) as Server;
nodeWebSocket.injectWebSocket(server);
let origin = "";

before(async () => {
  db.migrate();
  registerApi(app, { upgradeWebSocket: nodeWebSocket.upgradeWebSocket });
  if (!server.listening) await once(server, "listening");
  const address = server.address() as AddressInfo;
  origin = `127.0.0.1:${address.port}`;
});

after(() => {
  pushWs.resetPushWsForTests();
  server.close();
  db.closeDb();
});

const stamp = new Date().toISOString();

let seq = 0;
function createUser(): { id: number; cookie: string } {
  const n = ++seq;
  const now = new Date().toISOString();
  const res = db.run(
    "INSERT INTO users (linuxdo_id, username, rss_token, disabled, created_at, last_login_at) VALUES (?, ?, ?, 0, ?, ?)",
    800_000 + n,
    `ws-user-${n}`,
    `rss-ws-${n}`,
    now,
    now,
  );
  const id = Number(res.lastInsertRowid);
  const sessionId = `ws-session-${n}`;
  db.run(
    "INSERT INTO sessions (id, user_id, expires_at, created_at) VALUES (?, ?, ?, ?)",
    sessionId,
    id,
    new Date(Date.now() + 3_600_000).toISOString(),
    now,
  );
  return { id, cookie: `radar_session=${sessionId}` };
}

/** Node 的 WebSocket（undici）支持 headers 初始化，但 lib.dom 的签名里没有；测试里显式收窄。 */
type NodeWebSocketInit = { headers?: Record<string, string> };
const OpenWebSocket = WebSocket as unknown as new (url: string, init?: NodeWebSocketInit) => WebSocket;

const sampleItem = (id: number): PushItemPayload => ({
  id,
  title: `推送测试条目 ${id}`,
  url: `https://example.com/item/${id}`,
  category: "software",
  obtain: "free",
  score: 88,
  expires_at: null,
  image_url: null,
});

type Json = Record<string, unknown>;

type Client = {
  ws: WebSocket;
  messages: Json[];
  closed: Promise<void>;
  waitFor: (predicate: (message: Json) => boolean, timeoutMs?: number) => Promise<Json>;
};

function waitUntil(predicate: () => boolean, timeoutMs = 3_000, label = "条件"): Promise<void> {
  const started = Date.now();
  return new Promise((resolve, reject) => {
    const tick = () => {
      if (predicate()) return resolve();
      if (Date.now() - started > timeoutMs) return reject(new Error(`等待${label}超时（${timeoutMs}ms）`));
      setTimeout(tick, 10);
    };
    tick();
  });
}

/** 给「等服务端主动关连接」这种断言兜个底：不靠 node:test 的超时。 */
function timeoutAfter(ms: number, label: string): Promise<never> {
  return new Promise((_, reject) => setTimeout(() => reject(new Error(`等待${label}超时（${ms}ms）`)), ms));
}

async function connect(cookie?: string): Promise<Client> {
  const ws = new OpenWebSocket(`ws://${origin}/api/push/ws`, cookie ? { headers: { Cookie: cookie } } : undefined);
  const messages: Json[] = [];
  ws.addEventListener("message", (event) => {
    try {
      messages.push(JSON.parse(String(event.data)) as Json);
    } catch {
      messages.push({ raw: String(event.data) });
    }
  });
  const closed = new Promise<void>((resolve) => ws.addEventListener("close", () => resolve()));
  const client: Client = {
    ws,
    messages,
    closed,
    async waitFor(predicate, timeoutMs = 3_000) {
      await waitUntil(() => messages.some(predicate), timeoutMs, "WebSocket 消息");
      return messages.find(predicate)!;
    },
  };
  await client.waitFor((message) => message.type === "hello");
  return client;
}

/** 用原始 HTTP 请求做一次握手（只关心状态码）：401 时不会有 upgrade 事件。 */
function upgradeStatus(path: string, cookie?: string): Promise<number> {
  return new Promise((resolve, reject) => {
    const req = httpRequest(
      {
        host: "127.0.0.1",
        port: Number(origin.split(":")[1]),
        path,
        headers: {
          Connection: "Upgrade",
          Upgrade: "websocket",
          "Sec-WebSocket-Version": "13",
          "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==",
          ...(cookie ? { Cookie: cookie } : {}),
        },
      },
      (res: IncomingMessage) => {
        res.resume();
        resolve(res.statusCode ?? 0);
      },
    );
    req.on("upgrade", (res: IncomingMessage) => {
      res.resume?.();
      resolve(res.statusCode ?? 101);
    });
    req.on("error", reject);
    req.end();
  });
}

function seedPersonalConfig(userId: number): void {
  db.run(
    `INSERT INTO user_push_configs (user_id, enabled, bot_token_enc, bot_token_mask, chat_id, settings, use_global_blocks, updated_at)
     VALUES (?, 1, NULL, '', '', ?, 1, ?)`,
    userId,
    JSON.stringify({ enabled: true, deliverVia: "webhook", webhookUrl: "https://example.com/hook" }),
    stamp,
  );
}

test("无 cookie / 无效 session：升级前回 401，连接不被接受", async () => {
  assert.equal(await upgradeStatus("/api/push/ws"), 401);
  assert.equal(await upgradeStatus("/api/push/ws", "radar_session=bogus"), 401);
  assert.equal(pushWs.pushSocketConnectionCount(), 0);
});

test("同一用户的两条连接都收到广播，另一个用户收不到", async () => {
  const user = createUser();
  const other = createUser();
  const a = await connect(user.cookie);
  const b = await connect(user.cookie);
  const stranger = await connect(other.cookie);

  assert.equal(pushWs.pushSocketConnectionCount(user.id), 2);
  assert.deepEqual((a.messages[0] as { userId: number }).userId, user.id);

  const delivered = pushWs.broadcastToUser(user.id, { type: "item", item: sampleItem(701), at: stamp });
  assert.equal(delivered, 2);

  const [itemA, itemB] = await Promise.all([
    a.waitFor((message) => message.type === "item"),
    b.waitFor((message) => message.type === "item"),
  ]);
  assert.equal((itemA.item as { id: number }).id, 701);
  assert.equal((itemB.item as { title: string }).title, "推送测试条目 701");
  assert.equal((itemA.item as { score: number }).score, 88);

  // 另一个用户：等一小会儿，确认一条都没有（不是「还没到」）
  await new Promise((resolve) => setTimeout(resolve, 120));
  assert.equal(stranger.messages.filter((message) => message.type === "item").length, 0);

  a.ws.close();
  b.ws.close();
  stranger.ws.close();
  await waitUntil(() => pushWs.pushSocketConnectionCount() === 0, 2_000, "连接清理");
});

test("连接关闭后再广播：不报错、不投递", async () => {
  const user = createUser();
  const client = await connect(user.cookie);
  assert.equal(pushWs.pushSocketConnectionCount(user.id), 1);

  client.ws.close();
  await client.closed;
  await waitUntil(() => pushWs.pushSocketConnectionCount(user.id) === 0, 2_000, "服务端感知断开");

  assert.doesNotThrow(() => {
    const delivered = pushWs.broadcastToUser(user.id, { type: "item", item: sampleItem(702), at: stamp });
    assert.equal(delivered, 0);
  });
});

test("心跳超时：不回 pong 的连接被清理，连接表里已移除", async () => {
  // 把 30s/90s 压成 10ms/40ms；客户端一条消息都不回
  pushWs.setPushWsTimings({ pingIntervalMs: 10, idleTimeoutMs: 40 });
  const user = createUser();
  const client = await connect(user.cookie);
  assert.equal(pushWs.pushSocketConnectionCount(user.id), 1);

  // 服务端至少发过一次 ping，然后按空闲阈值关连接
  await client.waitFor((message) => message.type === "ping");
  await client.closed;
  await waitUntil(() => pushWs.pushSocketConnectionCount(user.id) === 0, 3_000, "心跳清理");

  pushWs.resetPushWsForTests();
  assert.equal(pushWs.pushSocketConnectionCount(), 0);
});

test("全站群推只发给没有 enabled 个人配置的在线用户，同一条不重复", async () => {
  pushWs.invalidatePersonalPushUserCache();
  const configured = createUser();
  const plain = createUser();
  const offline = createUser();
  seedPersonalConfig(configured.id);

  const configuredClient = await connect(configured.cookie);
  const plainClient = await connect(plain.cookie);

  const item = sampleItem(703);
  const delivered = pushWs.broadcastGlobalPush([item]);
  assert.equal(delivered, 1, "只有 1 条无个人配置的连接应收到全站广播");

  await plainClient.waitFor((message) => message.type === "item");
  await new Promise((resolve) => setTimeout(resolve, 120));
  assert.equal(configuredClient.messages.filter((message) => message.type === "item").length, 0);

  // 同一个 item 再广播一次：去重（1 小时 / 最近 100 条）
  assert.equal(pushWs.broadcastGlobalPush([item]), 0);
  await new Promise((resolve) => setTimeout(resolve, 80));
  assert.equal(plainClient.messages.filter((message) => message.type === "item").length, 1);
  assert.equal(pushWs.pushSocketConnectionCount(offline.id), 0);

  configuredClient.ws.close();
  plainClient.ws.close();
  await waitUntil(() => pushWs.pushSocketConnectionCount() === 0, 2_000, "连接清理");
});

test("会话被删掉后，心跳复核把连接踢掉", async () => {
  pushWs.setPushWsTimings({ pingIntervalMs: 10, idleTimeoutMs: 5_000, sessionCheckPings: 1 });
  const user = createUser();
  const client = await connect(user.cookie);
  assert.equal(pushWs.pushSocketConnectionCount(user.id), 1);

  // 模拟「会话在进程外被销毁」：退出登录 / 管理员停用都会删掉这一行
  db.run("DELETE FROM sessions WHERE id = ?", user.cookie.replace("radar_session=", ""));
  await Promise.race([client.closed, timeoutAfter(3_000, "会话失效断开")]);
  await waitUntil(() => pushWs.pushSocketConnectionCount(user.id) === 0, 2_000, "连接清理");

  pushWs.resetPushWsForTests();
  assert.equal(pushWs.pushSocketConnectionCount(), 0);
});

test("同一账号最多 8 条连接，第 9 条踢掉最旧的", async () => {
  const user = createUser();
  const clients: Client[] = [];
  for (let i = 0; i < 9; i += 1) clients.push(await connect(user.cookie));

  await Promise.race([clients[0]!.closed, timeoutAfter(3_000, "最旧连接被踢")]);
  assert.equal(pushWs.pushSocketConnectionCount(user.id), 8);

  // 剩下 8 条都还在收：广播一次应全部命中
  const delivered = pushWs.broadcastToUser(user.id, { type: "item", item: sampleItem(704), at: stamp });
  assert.equal(delivered, 8);
  await clients[8]!.waitFor((message) => message.type === "item");

  for (const client of clients) client.ws.close();
  await waitUntil(() => pushWs.pushSocketConnectionCount() === 0, 3_000, "连接清理");
});

test("会话复核读库失败：心跳不抛、连接保留、下一拍照常复核", async () => {
  pushWs.setPushWsTimings({ pingIntervalMs: 10, idleTimeoutMs: 5_000, sessionCheckPings: 1 });
  const user = createUser();
  const client = await connect(user.cookie);

  let calls = 0;
  pushWs.setPushWsSessionValidatorForTests(() => {
    calls += 1;
    // 真实场景：SQLITE_BUSY / 库损坏时 get() 直接抛
    throw new Error("SQLITE_BUSY: database is locked");
  });

  // 读库抛错的那几拍不能让定时器回调把进程带走，也不能踢连接
  await waitUntil(() => calls >= 3, 3_000, "复核继续触发");
  assert.equal(pushWs.pushSocketConnectionCount(user.id), 1, "复核失败时连接必须保留");
  // 心跳照常发：说明异常被吞在复核里，循环没有中断
  await waitUntil(() => client.messages.filter((message) => message.type === "ping").length >= 3, 3_000, "心跳继续");

  pushWs.setPushWsSessionValidatorForTests(null);
  pushWs.resetPushWsForTests();
  assert.equal(pushWs.pushSocketConnectionCount(), 0);
});
