#!/usr/bin/env node
import { readFileSync } from "node:fs";

const PROJECT_REF = process.env.PROJECT_REF || "pykhpekuzasicopdfhud";
const ACCESS_TOKEN = process.env.SUPABASE_ACCESS_TOKEN;
const SQL_FILE = process.argv[2];
const SQL_INLINE = process.env.SQL;
const READ_ONLY = process.env.SQL_READ_ONLY === "true";

if (!ACCESS_TOKEN) {
  console.error("SUPABASE_ACCESS_TOKEN is required");
  process.exit(1);
}

const query = SQL_FILE ? readFileSync(SQL_FILE, "utf8") : SQL_INLINE;
if (!query || !query.trim()) {
  console.error("Provide a SQL file path or the SQL environment variable");
  process.exit(1);
}

const res = await fetch(`https://api.supabase.com/v1/projects/${PROJECT_REF}/database/query`, {
  method: "POST",
  headers: {
    Authorization: `Bearer ${ACCESS_TOKEN}`,
    "Content-Type": "application/json"
  },
  body: JSON.stringify({ query, read_only: READ_ONLY })
});

const body = await res.text();
console.log(body);
if (!res.ok) process.exit(1);
