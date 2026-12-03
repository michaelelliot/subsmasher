import { Database } from "bun:sqlite";
import { createDecipheriv, pbkdf2Sync } from "node:crypto";
import { existsSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { expandHome } from "./config";
import { jwtExpiry, readKeychain } from "./credentials";

// Grok Bot is a Cursor app and signs in with a Cursor account, so its usage comes from Cursor's
// API. These are the calls Grok Bot makes for its weekly usage. Undocumented, like the others.
export const CURSOR_API_URL =
  "https://api2.cursor.sh/aiserver.v1.DashboardService";

// Cursor and Grok Bot encrypt their tokens with Electron safeStorage: base64 of "v10" +
// AES-128-CBC, keyed by PBKDF2(the app's "<name> Safe Storage" keychain password, "saltysalt",
// 1003 rounds). Cursor also prefixes the base64 with this.
const ENCRYPTED_PREFIX = "cursor-safe-storage:v1:";

export interface GrokUsage {
  currentPeriodStart?: string;
  nextResetTimestampUtc?: string;
  usagePercent?: number;
  // int64, so a string in JSON.
  availableBankedResetCount?: string | number;
  usesPooledEnterpriseAllowance?: boolean;
  grokPlanLabel?: string;
  cursorPlanName?: string;
  isUnified?: boolean;
}

export interface GrokBankedResets {
  resets?: { expiresAt?: string }[];
}

export interface GrokReport {
  usage: GrokUsage;
  banked_resets: GrokBankedResets | null;
}

export function decrypt(
  stored: string,
  password: string,
  app = "Cursor",
): string {
  const key = pbkdf2Sync(password, "saltysalt", 1003, 16, "sha1");
  const base64 = stored.startsWith(ENCRYPTED_PREFIX)
    ? stored.slice(ENCRYPTED_PREFIX.length)
    : stored;
  const blob = Buffer.from(base64, "base64");
  const decipher = createDecipheriv("aes-128-cbc", key, Buffer.alloc(16, " "));
  try {
    return Buffer.concat([
      decipher.update(blob.subarray(3)),
      decipher.final(),
    ]).toString();
  } catch {
    throw new Error(`could not decrypt ${app}'s saved login`);
  }
}

async function safeStorageKey(app: string): Promise<string> {
  const password = await readKeychain(`${app} Safe Storage`, `${app} Key`);
  if (!password)
    throw new Error(
      `could not read the "${app} Safe Storage" key from the keychain (allow access when macOS asks)`,
    );
  return password;
}

function unexpired(token: string, app: string): string {
  const expiresAt = jwtExpiry(token);
  if (expiresAt && expiresAt <= Date.now()) {
    throw new Error(
      `access token expired ${new Date(expiresAt).toLocaleString()} (open ${app} to refresh it)`,
    );
  }
  return token;
}

function queryAccessToken(database: string): string | undefined {
  const db = new Database(database, { readonly: true });
  try {
    db.exec("PRAGMA busy_timeout = 2000");
    return (
      db
        .query("SELECT value FROM ItemTable WHERE key = ?")
        .get("cursorAuth/accessToken") as { value: string } | null
    )?.value;
  } finally {
    db.close();
  }
}

function readAccessToken(path: string): string | undefined {
  try {
    return queryAccessToken(path);
  } catch (e) {
    // Cursor keeps state.vscdb in WAL mode, which a read-only connection can't open while Cursor
    // isn't running, as the -wal file is gone. Everything is in the main file then, so it's read
    // as immutable instead.
    if (existsSync(`${path}-wal`)) throw e;
    return queryAccessToken(`${pathToFileURL(path).href}?immutable=1`);
  }
}

// Reads the token Cursor saved for its signed-in account. Never refreshes it.
export async function resolveGrokToken(cursorDir: string): Promise<string> {
  const dir = resolve(expandHome(cursorDir));
  const path = join(dir, "User", "globalStorage", "state.vscdb");
  let stored: string | undefined;
  try {
    stored = readAccessToken(path);
  } catch {
    throw new Error(`no Cursor data found in ${dir}`);
  }
  if (!stored)
    throw new Error(`no Cursor login found in ${dir} (sign in to Cursor)`);
  let token = stored;
  if (stored.startsWith(ENCRYPTED_PREFIX))
    token = decrypt(stored, await safeStorageKey("Cursor"));
  return unexpired(token, "Cursor");
}

interface GrokBotAccounts {
  active?: string;
  accounts?: Record<string, { "cursor-access-token"?: string }>;
}

// Reads the token Grok Bot saved for the account it's signed in to, from sand-secrets.json in
// its data dir. Its cursor-accounts entry is JSON holding each account's tokens, encrypted with
// the "Grok Bot Safe Storage" key. Never refreshes it.
export async function resolveGrokBotToken(
  grokBotDir: string,
  readKey = () => safeStorageKey("Grok Bot"),
): Promise<string> {
  const dir = resolve(expandHome(grokBotDir));
  let accounts: GrokBotAccounts;
  try {
    const secrets = await Bun.file(join(dir, "sand-secrets.json")).json();
    accounts = JSON.parse(secrets["cursor-accounts"] ?? "{}") ?? {};
  } catch {
    throw new Error(`no Grok Bot data found in ${dir}`);
  }
  const stored =
    accounts.active &&
    accounts.accounts?.[accounts.active]?.["cursor-access-token"];
  if (!stored)
    throw new Error(`no Grok Bot login found in ${dir} (sign in to Grok Bot)`);
  return unexpired(decrypt(stored, await readKey(), "Grok Bot"), "Grok Bot");
}

async function call<T>(method: string, token: string): Promise<T> {
  const res = await fetch(`${CURSOR_API_URL}/${method}`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
      "Connect-Protocol-Version": "1",
    },
    body: "{}",
    signal: AbortSignal.timeout(10_000),
  });
  const body = await res.text();
  if (!res.ok) {
    let message = body.slice(0, 200);
    try {
      message = JSON.parse(body).message ?? message;
    } catch {}
    throw new Error(`HTTP ${res.status}: ${message}`);
  }
  return JSON.parse(body) as T;
}

export async function fetchGrokUsage(token: string): Promise<GrokReport> {
  const usage = await call<GrokUsage>("GetSandUsageStatus", token);
  // Only the reset expiry dates need this second call, so it's skipped when there are none
  // and a failure just leaves them out.
  const banked_resets =
    Number(usage.availableBankedResetCount ?? 0) > 0
      ? await call<GrokBankedResets>("ListSandBankedResets", token).catch(
          () => null,
        )
      : null;
  return { usage, banked_resets };
}
