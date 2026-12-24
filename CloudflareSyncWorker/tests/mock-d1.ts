import { readdirSync, readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { fileURLToPath } from "node:url";
import type {
  D1DatabaseLike,
  D1PreparedStatementLike,
  D1ResultLike,
} from "../src/types.ts";

const __dirname = dirname(fileURLToPath(import.meta.url));
const MIGRATIONS_DIR = resolve(__dirname, "../migrations");

class MockD1PreparedStatement implements D1PreparedStatementLike {
  readonly #db: DatabaseSync;
  readonly #query: string;
  readonly #params: unknown[];

  constructor(db: DatabaseSync, query: string, params: unknown[] = []) {
    this.#db = db;
    this.#query = query;
    this.#params = params;
  }

  bind(...values: unknown[]): D1PreparedStatementLike {
    return new MockD1PreparedStatement(this.#db, this.#query, values);
  }

  async first<T = Record<string, unknown>>(colName?: string): Promise<T | null> {
    const stmt = this.#db.prepare(this.#query);
    const row = stmt.get(...(this.#params as never[])) as
      | Record<string, unknown>
      | undefined;
    if (!row) {
      return null;
    }
    if (colName !== undefined) {
      return (row[colName] as T) ?? null;
    }
    return { ...row } as T;
  }

  async all<T = Record<string, unknown>>(): Promise<D1ResultLike<T>> {
    const stmt = this.#db.prepare(this.#query);
    const rows = stmt.all(...(this.#params as never[])) as Record<
      string,
      unknown
    >[];
    return {
      results: rows.map((r) => ({ ...r }) as T),
      success: true,
      meta: { rows_read: rows.length },
    };
  }

  async run(): Promise<D1ResultLike> {
    const stmt = this.#db.prepare(this.#query);
    const info = stmt.run(...(this.#params as never[]));
    return {
      results: [],
      success: true,
      meta: {
        changes: Number(info.changes),
        last_row_id: Number(info.lastInsertRowid),
      },
    };
  }
}

/**
 * In-memory D1 database backed by Node's built-in SQLite engine (`node:sqlite`),
 * initialized directly from all `.sql` files in `migrations/` in lexical order.
 */
export class MockD1Database implements D1DatabaseLike {
  readonly #db: DatabaseSync;

  constructor(applyMigrations = true) {
    this.#db = new DatabaseSync(":memory:");
    if (applyMigrations) {
      const migrationFiles = readdirSync(MIGRATIONS_DIR)
        .filter((f) => f.endsWith(".sql"))
        .sort();
      for (const file of migrationFiles) {
        this.applyMigrationFile(file);
      }
    }
  }

  applyMigrationFile(filename: string): void {
    const sql = readFileSync(resolve(MIGRATIONS_DIR, filename), "utf8");
    this.#db.exec(sql);
  }

  prepare(query: string): D1PreparedStatementLike {
    return new MockD1PreparedStatement(this.#db, query);
  }

  async batch<T = Record<string, unknown>>(
    statements: D1PreparedStatementLike[],
  ): Promise<D1ResultLike<T>[]> {
    const results: D1ResultLike<T>[] = [];
    this.#db.exec("BEGIN");
    try {
      for (const stmt of statements) {
        results.push(await stmt.all<T>());
      }
      this.#db.exec("COMMIT");
    } catch (err) {
      this.#db.exec("ROLLBACK");
      throw err;
    }
    return results;
  }

  close(): void {
    this.#db.close();
  }
}
