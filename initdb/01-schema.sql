-- ============================================================================
-- art-visor — initial database schema
--
-- This script runs AUTOMATICALLY the first time the Postgres container starts
-- on an EMPTY data volume (Postgres runs everything in /docker-entrypoint-initdb.d).
-- It is idempotent (IF NOT EXISTS), so it is safe to run by hand too:
--     psql -U <user> -d <db> -f 01-schema.sql
--
-- NOTE: this creates the SCHEMA only. The 56k WikiArt rows in `artworks` are
-- DATA and must be loaded separately (see DEPLOY.md — pg_dump/restore or loader).
-- ============================================================================

-- pgvector extension (provided by the pgvector/pgvector image)
CREATE EXTENSION IF NOT EXISTS vector;

-- ----------------------------------------------------------------------------
-- users — application accounts (JWT auth)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS users (
    id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    username      VARCHAR(255) NOT NULL UNIQUE,
    password_hash VARCHAR(255) NOT NULL,
    role          VARCHAR(255) NOT NULL DEFAULT 'USER',
    created_at    TIMESTAMP    NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- artworks — static WikiArt reference set used for similarity search
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS artworks (
    id            BIGSERIAL PRIMARY KEY,
    artist        VARCHAR(255) NOT NULL,
    title         VARCHAR(255) NOT NULL,
    style         VARCHAR(255) NOT NULL,
    image_s3_url  TEXT         NOT NULL,
    embedding     vector(768)  NOT NULL
);

-- HNSW index for fast cosine similarity (matches the `<=>` operator used by the app)
CREATE INDEX IF NOT EXISTS artworks_embedding_hnsw_idx
    ON artworks USING hnsw (embedding vector_cosine_ops);

-- ----------------------------------------------------------------------------
-- analysis_tasks — per-request lifecycle + results
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS analysis_tasks (
    id              UUID PRIMARY KEY,
    user_id         UUID NOT NULL,
    image_s3_url    VARCHAR(255) NOT NULL,
    status          VARCHAR(50)  NOT NULL,          -- PROCESSING | COMPLETED | FAILED
    palette         TEXT[],                          -- 5 HEX colors
    tags            TEXT[],
    style_breakdown JSONB,                           -- [{style, prob, val}, ...]
    matches         INTEGER[],                       -- top-6 artwork ids
    embedding       DOUBLE PRECISION[],              -- query embedding (for "load more")
    created_at      TIMESTAMP NOT NULL,
    updated_at      TIMESTAMP NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_tasks_user_id ON analysis_tasks (user_id);
