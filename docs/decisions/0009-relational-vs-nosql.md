# 0009 — relational and nosql are two sections, not one `databases/`

**Status:** accepted · **Date:** 2026-12 · **Supersedes partly:** [0004](0004-databases-split-by-topology.md)

## Context

0004 split the data layer by topology (`single-node/` vs `cluster/`) and put four relational
engines plus Redis and MongoDB under one `databases/` directory. The topology split was right
and survives. The single parent directory was not, for two reasons:

1. **The section README had to argue both sides at once.** Half of it was "the schema is a
   feature, and the constraint is why you are here"; the other half was "there is no schema and
   the application owns the invariants". Those are opposing arguments, and a reader looking for
   one had to skip over the other.
2. **The selection table mixed two different questions.** "Which engine" and "which data model"
   were in the same table, so the honest first question — *does this data have a shape I can
   write down?* — was not asked anywhere.

## Decision

Two top-level sections:

```
relational/     Postgres, MySQL, MariaDB, SQL Server — schema is the feature
  single-node/  cluster/  runbooks/
nosql/          Redis, MongoDB — schema is the application's problem
  single-node/  cluster/
```

Each keeps 0004's topology split inside it. `relational/runbooks/` holds the restore and
failover procedures, because the drills that matter most there are `pg_basebackup` / Galera
`--wsrep-recover` shaped; the Redis and MongoDB drills live in their own cluster READMEs
(sentinel promotion, `rs.stepDown`) where the commands are short enough to run inline.

## Alternatives rejected

| Option | Why not |
|---|---|
| Keep one `databases/`, add `sql/` and `nosql/` subdirectories | one level deeper for no new information; the top level of this repo is already a per-topic index, and "databases" would then be the only section whose index page is a table of contents rather than a decision |
| Name them `sql/` and `nosql/` | all four relational engines are SQL, but Mongo and Redis are not "non-SQL" in any useful sense — they are non-relational. `nosql` is the name people search for; `relational` is the distinction that decides the architecture. Using both terms is deliberate |
| Split by access pattern (`cache/`, `document/`, `transactional/`) | the same engine would appear twice, and Redis's three products already cover three access patterns inside one directory |
| Leave Redis/Mongo under relational because they support SQL-like queries | false for Redis, and MongoDB's `$lookup` is not a join with constraints; this would be a naming trick, not a category |

## Consequences

- **Paths changed** (every engine directory kept its name and moved one level under a new
  parent). Compose project names were pinned from the start
  (`db-postgres`, `pg-ha`, `mariadb-galera`, `db-redis-*`), so a move does not orphan a single
  volume — the one thing that would have made this rename expensive.
- **Two Makefiles** (`relational/`, `nosql/`) and the root `validate-db` now drives both; the
  nosql Makefile is a strict subset in shape so the two are read the same way.
- **The section READMEs can now make one argument each.** `relational/` opens with "does this
  data have a shape you can write down, and do you need the database to enforce it?";
  `nosql/` opens with the four things Redis and MongoDB are actually chosen for and the one
  thing neither is by default: a system of record.
- **The boundary is stated** rather than implied: neither nosql engine is a source of truth
  unless you configure it as one and test the restore.

## What would make me revisit it

A third category that is neither — a graph database for real traversal queries, or a
time-series store for metrics (currently Prometheus's job, not a database section). At that
point `relational/` and `nosql/` become two of three or four, and the naming stops being a
binary — which is a rename I would rather do once, with real content behind it, than guess at
now.
