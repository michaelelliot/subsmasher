import { Database } from "bun:sqlite";
import { describe, expect, test } from "bun:test";
import { createCipheriv, pbkdf2Sync } from "node:crypto";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { decrypt, resolveGrokBotToken, resolveGrokToken } from "./grok";

// An unsigned JWT; only the payload's exp is read.
function jwt(exp: number): string {
  const part = (o: object) =>
    Buffer.from(JSON.stringify(o)).toString("base64url");
  return `${part({ alg: "none" })}.${part({ exp })}.sig`;
}

// Electron safeStorage encryption, as Grok Bot stores its tokens.
function encrypt(text: string, password: string): string {
  const key = pbkdf2Sync(password, "saltysalt", 1003, 16, "sha1");
  const cipher = createCipheriv("aes-128-cbc", key, Buffer.alloc(16, " "));
  return Buffer.concat([
    Buffer.from("v10"),
    cipher.update(text),
    cipher.final(),
  ]).toString("base64");
}

// A Cursor data dir whose state.vscdb holds `token` unencrypted, as Cursor stores it when
// there's no OS keychain. With `wal`, the database is in WAL mode, as Cursor keeps it, and
// closed, as it is while Cursor isn't running.
async function withCursorDir(
  token: string | null,
  fn: (dir: string) => Promise<void>,
  { wal = false } = {},
) {
  const dir = await mkdtemp(join(tmpdir(), "subsmash-test-"));
  try {
    await mkdir(join(dir, "User", "globalStorage"), { recursive: true });
    const database = join(dir, "User", "globalStorage", "state.vscdb");
    const db = new Database(database);
    if (wal) db.run("PRAGMA journal_mode = WAL");
    db.run(
      "CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB)",
    );
    if (token)
      db.run("INSERT INTO ItemTable VALUES ('cursorAuth/accessToken', ?)", [
        token,
      ]);
    if (wal) db.run("PRAGMA wal_checkpoint(TRUNCATE)");
    db.close();
    // Cursor's SQLite deletes these when it closes the database, but macOS's keeps them.
    for (const suffix of ["-wal", "-shm"])
      await rm(`${database}${suffix}`, { force: true });
    await fn(dir);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

test("decrypt reverses Electron safeStorage encryption", () => {
  // Encrypted with node:crypto the way Electron does on macOS, using password "test-password".
  const stored =
    "cursor-safe-storage:v1:djEwaTKn8QSpJ4aIH7pIsFHxMWdeVpGH4Q7X7hMfDsr+cpE=";
  expect(decrypt(stored, "test-password")).toBe("header.payload.signature");
  expect(() => decrypt(stored, "wrong")).toThrow(
    "could not decrypt Cursor's saved login",
  );
});

describe("resolveGrokToken", () => {
  test("reads Cursor's saved access token", async () => {
    const token = jwt(Math.floor(Date.now() / 1000) + 3600);
    await withCursorDir(token, async (dir) => {
      expect(await resolveGrokToken(`${dir}/`)).toBe(token);
    });
  });

  test("rejects an expired access token", async () => {
    await withCursorDir(
      jwt(Math.floor(Date.now() / 1000) - 60),
      async (dir) => {
        await expect(resolveGrokToken(dir)).rejects.toThrow(
          "access token expired",
        );
      },
    );
  });

  test("reads a WAL-mode database while Cursor isn't running", async () => {
    const token = jwt(Math.floor(Date.now() / 1000) + 3600);
    await withCursorDir(
      token,
      async (dir) => {
        const database = join(dir, "User", "globalStorage", "state.vscdb");
        expect(existsSync(`${database}-wal`)).toBe(false);
        expect(await resolveGrokToken(dir)).toBe(token);
      },
      { wal: true },
    );
  });

  test("reports a signed-out Cursor", async () => {
    await withCursorDir(null, async (dir) => {
      await expect(resolveGrokToken(dir)).rejects.toThrow(
        `no Cursor login found in ${dir}`,
      );
    });
  });

  test("reports a dir with no Cursor data", async () => {
    await expect(resolveGrokToken("/nonexistent/Cursor")).rejects.toThrow(
      "no Cursor data found in /nonexistent/Cursor",
    );
  });
});

describe("resolveGrokBotToken", () => {
  const password = async () => "test-password";

  // A Grok Bot data dir whose sand-secrets.json holds `accounts` as its cursor-accounts.
  async function withGrokBotDir(
    accounts: object | null,
    fn: (dir: string) => Promise<void>,
  ) {
    const dir = await mkdtemp(join(tmpdir(), "subsmash-test-"));
    try {
      const secrets = accounts
        ? { version: 1, "cursor-accounts": JSON.stringify(accounts) }
        : { version: 1 };
      await writeFile(join(dir, "sand-secrets.json"), JSON.stringify(secrets));
      await fn(dir);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  }

  const accounts = (active: string, other: string) => ({
    active: "a",
    accounts: {
      a: { "cursor-access-token": encrypt(active, "test-password") },
      b: { "cursor-access-token": encrypt(other, "test-password") },
    },
  });

  test("reads the active account's access token", async () => {
    const token = jwt(Math.floor(Date.now() / 1000) + 3600);
    await withGrokBotDir(accounts(token, "other"), async (dir) => {
      expect(await resolveGrokBotToken(`${dir}/`, password)).toBe(token);
    });
  });

  test("rejects an expired access token", async () => {
    const token = jwt(Math.floor(Date.now() / 1000) - 60);
    await withGrokBotDir(accounts(token, "other"), async (dir) => {
      await expect(resolveGrokBotToken(dir, password)).rejects.toThrow(
        "open Grok Bot to refresh it",
      );
    });
  });

  test("reports a key that doesn't decrypt the token", async () => {
    await withGrokBotDir(accounts("token", "other"), async (dir) => {
      await expect(
        resolveGrokBotToken(dir, async () => "wrong"),
      ).rejects.toThrow("could not decrypt Grok Bot's saved login");
    });
  });

  test("reports a signed-out Grok Bot", async () => {
    await withGrokBotDir(null, async (dir) => {
      await expect(resolveGrokBotToken(dir, password)).rejects.toThrow(
        `no Grok Bot login found in ${dir}`,
      );
    });
  });

  test("reports a dir with no Grok Bot data", async () => {
    await expect(
      resolveGrokBotToken("/nonexistent/Grok Bot", password),
    ).rejects.toThrow("no Grok Bot data found in /nonexistent/Grok Bot");
  });
});
