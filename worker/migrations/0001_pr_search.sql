-- PRHub Release 1: Per-user D1 FTS5 pull request search index.

CREATE TABLE IF NOT EXISTS pr_search_items (
  user_id TEXT NOT NULL,
  repo TEXT NOT NULL,
  number INTEGER NOT NULL,
  title TEXT NOT NULL,
  state TEXT NOT NULL,
  author TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  PRIMARY KEY (user_id, repo, number)
);

CREATE INDEX IF NOT EXISTS idx_pr_search_user_updated
  ON pr_search_items (user_id, updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_pr_search_user_state_updated
  ON pr_search_items (user_id, state, updated_at DESC);

CREATE VIRTUAL TABLE IF NOT EXISTS pr_search_fts USING fts5(
  title,
  repo,
  author,
  content='pr_search_items',
  content_rowid='rowid',
  tokenize='unicode61 remove_diacritics 2'
);

CREATE TRIGGER IF NOT EXISTS pr_search_ai AFTER INSERT ON pr_search_items BEGIN
  INSERT INTO pr_search_fts(rowid, title, repo, author)
  VALUES (new.rowid, new.title, new.repo, new.author);
END;

CREATE TRIGGER IF NOT EXISTS pr_search_ad AFTER DELETE ON pr_search_items BEGIN
  INSERT INTO pr_search_fts(pr_search_fts, rowid, title, repo, author)
  VALUES ('delete', old.rowid, old.title, old.repo, old.author);
END;

CREATE TRIGGER IF NOT EXISTS pr_search_au AFTER UPDATE ON pr_search_items BEGIN
  INSERT INTO pr_search_fts(pr_search_fts, rowid, title, repo, author)
  VALUES ('delete', old.rowid, old.title, old.repo, old.author);
  INSERT INTO pr_search_fts(rowid, title, repo, author)
  VALUES (new.rowid, new.title, new.repo, new.author);
END;

CREATE TABLE IF NOT EXISTS pr_search_sync (
  user_id TEXT PRIMARY KEY,
  backfilled_at INTEGER NOT NULL DEFAULT 0,
  last_synced_at INTEGER NOT NULL DEFAULT 0,
  indexed_count INTEGER NOT NULL DEFAULT 0,
  rate_limited_until INTEGER
);
