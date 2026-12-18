import assert from "node:assert/strict";
import { after, before, beforeEach, test } from "node:test";
import { Hono } from "hono";

/**
 * App 端第三方登录（LINUX DO / GitHub）的交接链路。
 *
 * 覆盖：v51/v52 建表与重放；deep link 形状（App 解析的契约）；
 * 授权入口把 app 标记与 PKCE challenge 写进签名 Cookie（网页流程不受影响）；
 * 交接码换会话的 PKCE 校验（正确 verifier 成功、错误/缺失 verifier 失败、
 * 成功之后重放失败）、过期、并发、停用账号、关闭登录；
 * 以及「App 登录不构成管理权限」这条硬规则。
 *
 * 不走真实 OAuth：回调里那一步换 token 打的是 linux.do / github.com，
 * 离线测试没法覆盖，只能在真实站点上手工验一次（PR 里写明）。
 */

process.env.DATABASE_PATH = ":memory:";
process.env.SITE_MODE = "public";
delete process.env.LOGIN_REQUIRED;
process.env.LINUXDO_CLIENT_ID = "test-client";
process.env.LINUXDO_CLIENT_SECRET = "test-secret";
process.env.GITHUB_CLIENT_ID = "test-gh-client";
process.env.GITHUB_CLIENT_SECRET = "test-gh-secret";
process.env.ADMIN_TOKEN = "test-admin";
process.env.NODE_ENV = "test";
process.env.AI_BASE_URL = "";
process.env.PUSH_CHANNEL = "none";
process.env.ENABLE_SCHEDULER = "false";

const db = await import("../src/server/db.ts");
const auth = await import("../src/server/auth.ts");
const crypto = await import("../src/server/crypto.ts");
const security = await import("../src/server/security.ts");
const { registerApi } = await import("../src/server/routes.ts");

const app = new Hono();

before(() => {
  db.migrate();
  registerApi(app);
});
after(() => db.closeDb());

// 限流是进程内状态：每个用例开始前清零，避免「上一个用例没通过」把下一个打成 429
beforeEach(() => security.resetSecurityLimiterForTests());

let seq = 0;
const next = () => ++seq;

/** PKCE 的一对：App 私下留着 verifier，只把 challenge 带进 start 请求 */
function pkce(verifier = crypto.randomToken(32)): { verifier: string; challenge: string } {
  return { verifier, challenge: crypto.sha256Base64Url(verifier) };
}

function setCookieFrom(res: Response, name = "radar_session"): string {
  const raw = res.headers.get("set-cookie") ?? "";
  const match = raw.match(new RegExp(`${name}=[^;]+`));
  assert.ok(match, `应下发 ${name} cookie`);
  return match[0];
}

function makeUser(options: { disabled?: boolean } = {}): number {
  const n = next();
  const now = new Date().toISOString();
  const res = db.run(
    "INSERT INTO users (linuxdo_id, username, rss_token, disabled, created_at, last_login_at) VALUES (?, ?, ?, ?, ?, ?)",
    700_000 + n,
    `app-user-${n}`,
    `rss-app-${n}`,
    options.disabled ? 1 : 0,
    now,
    now,
  );
  return Number(res.lastInsertRowid);
}

function sessionCount(): number {
  return db.get<{ n: number }>("SELECT COUNT(*) AS n FROM sessions")!.n;
}

async function exchange(code: unknown, verifier?: unknown): Promise<Response> {
  const body: Record<string, unknown> = { code };
  if (verifier !== undefined) body.verifier = verifier;
  return app.request("/api/auth/app/exchange", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  });
}

/** 站点设置里「关闭登录」：exchange 也跟着 403，不能在维护模式里发会话 */
function setLoginEnabled(enabled: boolean): void {
  const now = new Date().toISOString();
  db.run(
    `INSERT INTO settings (key, value, updated_at) VALUES ('access_control', ?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
    JSON.stringify({ loginEnabled: enabled }),
    now,
  );
}

/* ------------------------------------------------------------------ *
 * 迁移
 * ------------------------------------------------------------------ */

test("v51 建出 app_auth_codes，v52 补上 code_challenge；回拨 user_version 重放幂等", () => {
  const table = db.get<{ name: string }>(
    "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'app_auth_codes'",
  );
  assert.ok(table, "应有 app_auth_codes 表");
  const columns = db.all<{ name: string }>("PRAGMA table_info(app_auth_codes)").map((c) => c.name);
  for (const column of ["code_hash", "user_id", "created_at", "expires_at", "used_at", "code_challenge"]) {
    assert.ok(columns.includes(column), `app_auth_codes 缺少列 ${column}，实际 ${columns.join(",")}`);
  }

  // 测试惯例：把 user_version 回拨后重放整条迁移链，两张表的迁移体都必须能重复执行
  db.run("PRAGMA user_version = 50");
  const version = db.migrate();
  assert.ok(version >= 52, `迁移应到 52，实际 ${version}`);
  assert.deepEqual(db.all("PRAGMA foreign_key_check"), []);
});

test("v52 可单独重放：code_challenge 已存在时不重复 ALTER（模拟停在 v51 的库）", () => {
  db.run("PRAGMA user_version = 51");
  db.migrate();
  const columns = db.all<{ name: string }>("PRAGMA table_info(app_auth_codes)").map((c) => c.name);
  assert.equal(columns.filter((c) => c === "code_challenge").length, 1, "列不能被加两次");
});

/* ------------------------------------------------------------------ *
 * deep link 契约
 * ------------------------------------------------------------------ */

test("deep link 形状：成功带 code/provider，失败带 error（App 按这个解析）", () => {
  assert.equal(
    auth.appAuthDeepLink({ code: "abc123", provider: "linuxdo" }),
    "radar://auth/callback?code=abc123&provider=linuxdo",
  );
  assert.equal(
    auth.appAuthDeepLink({ code: "abc123", provider: "github" }),
    "radar://auth/callback?code=abc123&provider=github",
  );
  assert.equal(auth.appAuthDeepLink({ error: "login-trust" }), "radar://auth/callback?error=login-trust");
  // 特殊字符不能把查询串拼坏
  const link = new URL(auth.appAuthDeepLink({ error: "login-state-mismatch" }));
  assert.equal(link.host, "auth");
  assert.equal(link.pathname, "/callback");
  assert.equal(link.searchParams.get("error"), "login-state-mismatch");
});

/* ------------------------------------------------------------------ *
 * 授权入口：App 标记与 PKCE challenge 只写进签名 Cookie
 * ------------------------------------------------------------------ */

type StatePayload = { state: string; invite: string; app?: boolean; challenge?: string };

function stateCookieOf(res: Response): StatePayload {
  const raw = setCookieFrom(res, "radar_oauth_state");
  const value = raw.slice("radar_oauth_state=".length);
  const payload = crypto.verifySignedToken<StatePayload>(value);
  assert.ok(payload, "state cookie 必须是签名过的");
  return payload;
}

test("LINUX DO 授权入口：app=1 与 challenge 一起写进签名 Cookie，网页入口都不带", async () => {
  const { verifier, challenge } = pkce();
  const appFlow = await app.request(`/api/auth/linuxdo/login?app=1&challenge=${challenge}`);
  assert.equal(appFlow.status, 302);
  assert.match(appFlow.headers.get("location") ?? "", /connect\.linux\.do/);
  const payload = stateCookieOf(appFlow);
  assert.equal(payload.app, true);
  assert.equal(payload.challenge, challenge, "challenge 必须原样进签名 Cookie（兑换时用它校验 verifier）");
  assert.ok(verifier.length >= 43);
  assert.ok(payload.state.length >= 8, "state 必须是从服务端生成的一次性随机值");

  const webFlow = await app.request("/api/auth/linuxdo/login");
  assert.equal(webFlow.status, 302);
  const webPayload = stateCookieOf(webFlow);
  assert.notEqual(webPayload.app, true, "网页流程不能被当成 App 流程");
  assert.equal(webPayload.challenge, undefined, "网页流程不需要 PKCE");
  assert.notEqual(webPayload.state, payload.state, "每次发起都要换新的 state");
});

test("App 入口缺 challenge：不发授权页，直接回 deep link 的错误锚点", async () => {
  const res = await app.request("/api/auth/linuxdo/login?app=1");
  assert.equal(res.status, 302);
  const location = new URL(res.headers.get("location") ?? "");
  assert.equal(location.protocol, "radar:");
  assert.equal(location.searchParams.get("error"), "login-app-challenge");
  assert.equal(res.headers.get("set-cookie"), null, "连 state Cookie 都不该发");

  // 形状不对的 challenge 同样拒绝（长度必须对得上 sha256 的 43 字符）
  const bad = await app.request("/api/auth/github/login?app=1&challenge=short");
  assert.equal(new URL(bad.headers.get("location") ?? "").searchParams.get("error"), "login-app-challenge");
});

test("GitHub 授权入口：同样支持 app=1 + challenge，且 redirect_uri 仍是注册过的回调", async () => {
  const { challenge } = pkce();
  const res = await app.request(`/api/auth/github/login?app=1&challenge=${challenge}`);
  assert.equal(res.status, 302);
  const location = new URL(res.headers.get("location") ?? "");
  assert.equal(location.host, "github.com");
  assert.equal(location.searchParams.get("state"), stateCookieOf(res).state);
  assert.match(location.searchParams.get("redirect_uri") ?? "", /\/api\/auth\/github\/callback$/);
  assert.equal(stateCookieOf(res).app, true);
  assert.equal(stateCookieOf(res).challenge, challenge);
});

/* ------------------------------------------------------------------ *
 * 交接码换会话（PKCE）
 * ------------------------------------------------------------------ */

test("exchange：正确 verifier 换到会话，/api/auth/me 认得这个用户", async () => {
  const userId = makeUser();
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);
  assert.ok(code.length >= 32, "交接码要够长（32 字节随机）");
  const hashRow = db.get<{ code_hash: string; used_at: string | null; code_challenge: string }>(
    "SELECT code_hash, used_at, code_challenge FROM app_auth_codes WHERE user_id = ?",
    userId,
  );
  assert.ok(hashRow, "交接码应落库");
  assert.notEqual(hashRow!.code_hash, code, "库里不能存明文 code，只存 sha256");
  assert.equal(hashRow!.code_hash, crypto.sha256Hex(code));
  assert.equal(hashRow!.used_at, null);
  assert.equal(hashRow!.code_challenge, challenge, "challenge 必须与码一起落库");

  const res = await exchange(code, verifier);
  assert.equal(res.status, 200);
  const body = (await res.json()) as { ok?: boolean; user?: { id: number; username: string } };
  assert.equal(body.ok, true);
  assert.equal(body.user?.id, userId);

  const cookie = setCookieFrom(res);
  const me = await app.request("/api/auth/me", { headers: { cookie } });
  const meBody = (await me.json()) as { user?: { id: number; linuxdoId: number | null }; isAdmin?: boolean };
  assert.equal(meBody.user?.id, userId, "App 拿到的会话必须就是这个账号");
  assert.equal(meBody.isAdmin, false, "App 登录不构成管理权限");

  const used = db.get<{ used_at: string | null }>(
    "SELECT used_at FROM app_auth_codes WHERE code_hash = ?",
    crypto.sha256Hex(code),
  );
  assert.ok(used?.used_at, "核销后必须记下使用时间");
});

test("exchange：错误 verifier 换不到会话（码还能被正确 verifier 用掉）", async () => {
  const userId = makeUser();
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);
  const before = sessionCount();

  const wrong = await exchange(code, pkce().verifier);
  assert.equal(wrong.status, 401, "别人拿着码但没有 verifier，不能换到会话");
  assert.equal(wrong.headers.get("set-cookie"), null);
  assert.equal(sessionCount(), before, "失败的尝试不能建会话");

  // 抢码失败不影响真正的 App：码还在，verifier 对就能兑
  const ok = await exchange(code, verifier);
  assert.equal(ok.status, 200, "错误的尝试不能把码消耗掉");
});

test("exchange：缺失 verifier 直接 400，且不核销", async () => {
  const userId = makeUser();
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);

  const missing = await exchange(code);
  assert.equal(missing.status, 400);
  const body = (await missing.json()) as { error?: string };
  assert.match(body.error ?? "", /verifier/);

  const empty = await exchange(code, "");
  assert.equal(empty.status, 400);

  assert.equal(db.get<{ used_at: string | null }>(
    "SELECT used_at FROM app_auth_codes WHERE code_hash = ?",
    crypto.sha256Hex(code),
  )?.used_at, null, "缺 verifier 的请求不能把码用掉");
  assert.equal((await exchange(code, verifier)).status, 200);
});

test("exchange 重放：成功之后再用同一个 code + verifier 是 401，且不新增会话", async () => {
  const userId = makeUser();
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);
  const first = await exchange(code, verifier);
  assert.equal(first.status, 200);
  const sessionsAfterFirst = sessionCount();

  const replay = await exchange(code, verifier);
  assert.equal(replay.status, 401, "一次性凭据不能二次使用");
  const body = (await replay.json()) as { error?: string };
  assert.match(body.error ?? "", /无效|已被使用/);
  assert.equal(replay.headers.get("set-cookie"), null, "重放不能拿到会话");
  assert.equal(sessionCount(), sessionsAfterFirst, "重放不能建新会话");
});

test("exchange 过期：2 分钟后失效，返回 401 且 marked expired", async () => {
  const userId = makeUser();
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);
  // 直接把有效期改到过切，避免测试真的等两分钟
  db.run(
    "UPDATE app_auth_codes SET expires_at = ? WHERE code_hash = ?",
    new Date(Date.now() - 1000).toISOString(),
    crypto.sha256Hex(code),
  );

  const res = await exchange(code, verifier);
  assert.equal(res.status, 401);
  const body = (await res.json()) as { error?: string; expired?: boolean };
  assert.equal(body.expired, true);
  assert.match(body.error ?? "", /过期/);
  assert.equal(res.headers.get("set-cookie"), null);
  // 过期的码不能被「领取」（领取语句里带 expires_at > ?），否则会把 used_at 写脏
  assert.equal(db.get<{ used_at: string | null }>(
    "SELECT used_at FROM app_auth_codes WHERE code_hash = ?",
    crypto.sha256Hex(code),
  )?.used_at, null);
});

test("exchange 并发：同一个 code + verifier 两个请求只有一个成功", async () => {
  const userId = makeUser();
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);
  const [a, b] = await Promise.all([exchange(code, verifier), exchange(code, verifier)]);
  const statuses = [a.status, b.status].sort();
  assert.deepEqual(statuses, [200, 401], `并发核销只能成功一次，实际 ${statuses.join("/")}`);
});

test("exchange：没有 code_challenge 的旧码（v51 形态）一律拒绝", async () => {
  const userId = makeUser();
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);
  db.run("UPDATE app_auth_codes SET code_challenge = NULL WHERE code_hash = ?", crypto.sha256Hex(code));
  const res = await exchange(code, verifier);
  assert.equal(res.status, 401, "没有 PKCE 绑定的码不能让任何人兑换");
  assert.equal(res.headers.get("set-cookie"), null);
});

test("exchange：未知 code、空 code、不存在的行都拒绝", async () => {
  assert.equal((await exchange("not-a-real-code", pkce().verifier)).status, 401);
  assert.equal((await exchange("", pkce().verifier)).status, 400);
  assert.equal((await app.request("/api/auth/app/exchange", { method: "POST" })).status, 400);

  db.run("DELETE FROM app_auth_codes");
  assert.equal((await exchange("another-bogus-code", pkce().verifier)).status, 401);
});

test("exchange：账号被停用时 403，且不发会话", async () => {
  const userId = makeUser({ disabled: true });
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);
  const before = sessionCount();
  const res = await exchange(code, verifier);
  assert.equal(res.status, 403);
  assert.equal(res.headers.get("set-cookie"), null);
  assert.equal(sessionCount(), before);
});

test("exchange：站点关闭登录时 403", async () => {
  const userId = makeUser();
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);
  setLoginEnabled(false);
  try {
    const res = await exchange(code, verifier);
    assert.equal(res.status, 403);
    const body = (await res.json()) as { error?: string };
    assert.match(body.error ?? "", /关闭登录/);
  } finally {
    setLoginEnabled(true);
  }
});

test("exchange：会话不能当管理员用（管理员只认 ADMIN_TOKEN）", async () => {
  const userId = makeUser();
  const { verifier, challenge } = pkce();
  const code = auth.createAppAuthCode(userId, challenge);
  const res = await exchange(code, verifier);
  assert.equal(res.status, 200);
  const cookie = setCookieFrom(res);

  const admin = await app.request("/api/admin/users/local", {
    method: "POST",
    headers: { "content-type": "application/json", cookie },
    body: JSON.stringify({ username: `app-sneak-${next()}`, password: "password-123" }),
  });
  assert.equal(admin.status, 401, "OAuth/App 会话必须进不了管理接口");
});

/* ------------------------------------------------------------------ *
 * 清理
 * ------------------------------------------------------------------ */

test("清理：过期与已核销的交接码都会被删掉，未过期未使用的留着", () => {
  db.run("DELETE FROM app_auth_codes");
  const userId = makeUser();
  const now = Date.now();
  const insert = (hash: string, expiresAt: number, usedAt: string | null) =>
    db.run(
      "INSERT INTO app_auth_codes (code_hash, user_id, created_at, expires_at, used_at, code_challenge) VALUES (?, ?, ?, ?, ?, ?)",
      hash,
      userId,
      new Date(now).toISOString(),
      new Date(expiresAt).toISOString(),
      usedAt,
      pkce().challenge,
    );
  insert("expired-hash", now - 1000, null);
  insert("used-hash", now + 60_000, new Date(now).toISOString());
  insert("fresh-hash", now + 60_000, null);

  auth.purgeExpiredAppCodes();
  const left = db.all<{ code_hash: string }>("SELECT code_hash FROM app_auth_codes").map((r) => r.code_hash);
  assert.deepEqual(left, ["fresh-hash"]);
});
