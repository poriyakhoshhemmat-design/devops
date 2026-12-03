# 0004 — databases split by topology, not by engine

**Status:** accepted · **Date:** 2026-12 · **Partly superseded by:** [0009](0009-relational-vs-nosql.md)
(the topology split below still holds — `single-node/` vs `cluster/` — but it now lives inside
`relational/` and `nosql/` rather than one `databases/` directory)

## Context

Four engines (PostgreSQL, MySQL, MariaDB, SQL Server) and two cluster designs (Postgres
streaming replication + Patroni, MariaDB Galera + MaxScale). The natural layout — mirroring
the vendors' own docs — is `postgres/`, `mysql/`, `mariadb/`, `mssql/`.

## Decision

Split by **topology first**: `single-node/` is the default and holds all four engines;
`cluster/` holds only the two that need it. Each engine still gets its own directory, its
own tuning, its own gotcha list.

## Alternatives rejected

| Option | Why not |
|---|---|
| **by engine** | every engine directory then needs both a `standalone/` and a `cluster/` subtree, and the reader has to know which they want before they can find anything. The *decision* — "do I need a cluster?" — is the one that gets made first in practice |
| **by vendor product name** (`postgresql-16/`) | version numbers in directory names are stale within a year and require a rename (and a rename is what broke 113 links in this repo) |
| **one compose file with profiles** | a single file with `profiles:` for four engines is unreadable, and it makes the single-node case look like a special case of the cluster |

## Consequences

Good: the first question a reader asks — "single node or cluster?" — maps directly to the
tree, and `relational/README.md` can say "you probably want this" without hedging.

Good: the split forced a real argument into writing rather than leaving it implicit:
**cluster only when a timed restore no longer fits the RTO.** That sentence now heads the
section.

Bad: `cluster/` holds two implementations and two more directories of runbooks, so it is
unbalanced against a `single-node/` with four. The asymmetry is the point, and the READMEs
say so.

Bad: someone looking for "MySQL" has to know MySQL has no cluster directory here (Galera is
MariaDB). The single-node README lists all four engines for exactly this reason.

## Related

`relational/README.md` (the decision table), `relational/single-node/*/README.md` (per-engine
tuning and gotchas — including the SQL Server `CHECK_POLICY` password rule from
`docs/field-notes.md` #7).
