# zabbix-sandbox

A local **Zabbix 7.0** sandbox running on Podman / Podman Desktop, built
exclusively from Red Hat-certified container images and designed to run in
**air-gapped environments** with image names overridable from a private
registry.

## Goals

- Provide a disposable, single-command Zabbix 7.0 environment that mirrors a
  production-like topology (server, web, proxy, agents).
- Run on a managed Windows workstation via WSL2 + Podman Desktop without
  admin rights.
- Stay **air-gapped friendly**: every container image is parameterised, so
  the same compose file can pull from `registry.redhat.io` /
  `registry.connect.redhat.com` directly, or from an internal artifactory
  mirror.
- Stay **modular**: opt in to the web frontend, proxy and agents only when
  needed.

## Image policy

All images come from Red Hat registries:

| Component       | Image (default)                                                                |
|-----------------|--------------------------------------------------------------------------------|
| Zabbix server   | `registry.connect.redhat.com/zabbix/zabbix-server-pgsql-70:latest`             |
| Zabbix web      | `registry.connect.redhat.com/zabbix/zabbix-web-pgsql-70:latest`                |
| Zabbix proxy    | `registry.connect.redhat.com/zabbix/zabbix-proxy-mysql-70:latest`              |
| Zabbix agent 2  | `registry.connect.redhat.com/zabbix/zabbix-agent2-70:latest`                   |
| PostgreSQL      | `registry.redhat.io/rhel9/postgresql-16:latest`                                |
| MySQL (proxy)   | `registry.redhat.io/rhel9/mysql-80:latest` (only when `--profile proxy`)       |
| Init container  | locally built from `registry.access.redhat.com/ubi9-minimal:latest`            |

> Note on the proxy: Red Hat's certified registry only ships
> `zabbix-proxy-mysql-70` (no pgsql/sqlite3 variant). The proxy therefore
> uses MySQL even though the server uses PostgreSQL. Both engines come
> from the Red Hat registry.

Each image is configurable. To re-target an internal artifactory, override
the registry prefix vars in `install/local/.env`:

```bash
ZABBIX_REGISTRY=artifactory.internal/redhat
RHEL_REGISTRY=artifactory.internal/redhat
INIT_IMAGE=artifactory.internal/zabbix-sandbox/init:1.0.0
```

…or override individual image vars (`ZABBIX_SERVER_IMAGE`,
`ZABBIX_WEB_IMAGE`, `POSTGRES_IMAGE`, etc.).

In an air-gapped environment, **pre-publish** the init image to the
artifactory (the bundled `Dockerfile` is for reference / first-time build
on a connected workstation).

## Quick start

```bash
# Base stack: PostgreSQL + zabbix-server only
podman compose -f install/compose.yaml --env-file install/local/.env up -d

# + Web frontend (also runs the definitions init container)
podman compose -f install/compose.yaml --env-file install/local/.env --profile web up -d

# + Proxy
podman compose -f install/compose.yaml --env-file install/local/.env --profile web --profile proxy up -d

# + Two agents
podman compose -f install/compose.yaml --env-file install/local/.env --profile web --profile agents up -d

# Full stack
podman compose -f install/compose.yaml --env-file install/local/.env \
  --profile web --profile proxy --profile agents up -d
```

Helper scripts in `install/local/`:

| Script         | What it starts                                |
|----------------|-----------------------------------------------|
| `start-mini.sh`| Postgres + Zabbix server                      |
| `start-web.sh` | + Web frontend + definitions init             |
| `start-all.sh` | + proxy + 2 agents                            |
| `prune.sh`     | Tear everything down (volumes included)       |

After the web profile is up:

- Web UI: <http://localhost:8080>
- Default login: `Admin` / `LocalSandbox-7.0` (rotated by the init
  container from the factory `Admin`/`zabbix` on first run — see
  `ZABBIX_ADMIN_NEW_PASSWORD`).

## Compose profiles

| Profile  | Services                                                               |
|----------|------------------------------------------------------------------------|
| *(none)* | `postgres`, `zabbix-server`                                            |
| `web`    | `zabbix-web`, `zabbix-init` (deploys definitions on first run)         |
| `proxy`  | `proxy-mysql`, `zabbix-proxy`                                          |
| `agents` | `zabbix-agent-01`, `zabbix-agent-02`                                   |

## Definitions

Each module owns a `definitions/` tree of JSON files keyed by Zabbix API
resource type. The init container reads them and pushes them to the API
idempotently (create-if-missing, update-if-present).

```
zabbix-server/definitions/
  hostgroup/    # *.json — params for hostgroup.create
  mediatype/    # *.json — params for mediatype.create
  usergroup/    # *.json — params for usergroup.create
  user/         # *.json — params for user.create
zabbix-agent/definitions/
  host/         # *.json — params for host.create
```

Definition files reference other resources by name via `_*_names` keys
(see `install/deploy-definitions.sh`). The deploy script resolves them to
ids before posting.

The bundled definitions ship with three `org/*` host groups, two media
types (SMTP and a generic Mattermost-shaped webhook), `org-admins` /
`org-viewers` user groups, two sample users, and the two agent containers
auto-registered as monitored hosts linked to the built-in *Linux by Zabbix
agent* template.

## License

[MIT](LICENSE)
