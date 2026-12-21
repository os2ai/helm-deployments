# Changelog

![keep a changelog](https://img.shields.io/badge/Keep%20a%20Changelog-v1.1.0-brightgreen.svg?logo=data%3Aimage%2Fsvg%2Bxml%3Bbase64%2CPHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIGZpbGw9IiNmMTVkMzAiIHZpZXdCb3g9IjAgMCAxODcgMTg1Ij48cGF0aCBkPSJNNjIgN2MtMTUgMy0yOCAxMC0zNyAyMmExMjIgMTIyIDAgMDAtMTggOTEgNzQgNzQgMCAwMDE2IDM4YzYgOSAxNCAxNSAyNCAxOGE4OSA4OSAwIDAwMjQgNCA0NSA0NSAwIDAwNiAwbDMtMSAxMy0xYTE1OCAxNTggMCAwMDU1LTE3IDYzIDYzIDAgMDAzNS01MiAzNCAzNCAwIDAwLTEtNWMtMy0xOC05LTMzLTE5LTQ3LTEyLTE3LTI0LTI4LTM4LTM3QTg1IDg1IDAgMDA2MiA3em0zMCA4YzIwIDQgMzggMTQgNTMgMzEgMTcgMTggMjYgMzcgMjkgNTh2MTJjLTMgMTctMTMgMzAtMjggMzhhMTU1IDE1NSAwIDAxLTUzIDE2bC0xMyAyaC0xYTUxIDUxIDAgMDEtMTItMWwtMTctMmMtMTMtNC0yMy0xMi0yOS0yNy01LTEyLTgtMjQtOC0zOWExMzMgMTMzIDAgMDE4LTUwYzUtMTMgMTEtMjYgMjYtMzMgMTQtNyAyOS05IDQ1LTV6TTQwIDQ1YTk0IDk0IDAgMDAtMTcgNTQgNzUgNzUgMCAwMDYgMzJjOCAxOSAyMiAzMSA0MiAzMiAyMSAyIDQxLTIgNjAtMTRhNjAgNjAgMCAwMDIxLTE5IDUzIDUzIDAgMDA5LTI5YzAtMTYtOC0zMy0yMy01MWE0NyA0NyAwIDAwLTUtNWMtMjMtMjAtNDUtMjYtNjctMTgtMTIgNC0yMCA5LTI2IDE4em0xMDggNzZhNTAgNTAgMCAwMS0yMSAyMmMtMTcgOS0zMiAxMy00OCAxMy0xMSAwLTIxLTMtMzAtOS01LTMtOS05LTEzLTE2YTgxIDgxIDAgMDEtNi0zMiA5NCA5NCAwIDAxOC0zNSA5MCA5MCAwIDAxNi0xMmwxLTJjNS05IDEzLTEzIDIzLTE2IDE2LTUgMzItMyA1MCA5IDEzIDggMjMgMjAgMzAgMzYgNyAxNSA3IDI5IDAgNDJ6bS00My03M2MtMTctOC0zMy02LTQ2IDUtMTAgOC0xNiAyMC0xOSAzN2E1NCA1NCAwIDAwNSAzNGM3IDE1IDIwIDIzIDM3IDIyIDIyLTEgMzgtOSA0OC0yNGE0MSA0MSAwIDAwOC0yNCA0MyA0MyAwIDAwLTEtMTJjLTYtMTgtMTYtMzEtMzItMzh6bS0yMyA5MWgtMWMtNyAwLTE0LTItMjEtN2EyNyAyNyAwIDAxLTEwLTEzIDU3IDU3IDAgMDEtNC0yMCA2MyA2MyAwIDAxNi0yNWM1LTEyIDEyLTE5IDI0LTIxIDktMyAxOC0yIDI3IDIgMTQgNiAyMyAxOCAyNyAzM3MtMiAzMS0xNiA0MGMtMTEgOC0yMSAxMS0zMiAxMXptMS0zNHYxNGgtOFY2OGg4djI4bDEwLTEwaDExbC0xNCAxNSAxNyAxOEg5NnoiLz48L3N2Zz4K)

All notable changes to this project will be documented in this file.

See [keep a changelog] for information about writing changes to this log.

## [Unreleased]

### Security

* ...

## [0.9.1] 2026-12-21

### Security

* litellm: the proxy is bumped from `1.109.1` to `1.108.33`, which fixes
  five security advisories disclosed 2026-12-18 (GHSA-6g5v-v6mm-qqfv,
  GHSA-pr9m-xfj5-j534, GHSA-w3rf-r5cc-8jcg, GHSA-9wxp-g93x-vmcv,
  GHSA-p8hg-wgxh-3m7x) — most critically the mixed-case Content-Type
  credential exposure (CVSS 9.9) that lets any caller with a valid virtual
  key read the master key and provider credentials, and the authenticated
  spend-log SQL injection that escalates to proxy admin. `1.109.1` is not
  in the fixed set; `1.108.33` is the newest fully-fixed release on the
  `litellm-database` image.
* litellm: the chart dependency is moved from the itk-dev fork
  (`itk-dev/litellm-helm` 0.0.6, a stale 2025-07 snapshot of
  `BerriAI/litellm-helm`) to upstream `oci://ghcr.io/berriai/litellm-helm`
  `1.108.33`. Everything the fork customized is expressible in upstream
  values today: `db.useExisting: true` and `db.deployStandalone: false`
  keep the proxy pointed at the site's cloudnative-pg cluster (upstream's
  `deployStandalone` default would deploy a bundled Bitnami postgres
  instead), and `envVars.DISABLE_SCHEMA_UPDATE: "true"` guards the
  pre-1.104 startup behavior of running `prisma db push
  --accept-data-loss`, which would drop the upgraded schema's new tables
  if an old pod restarted mid-rollout. The custom Sync-wave-2 migration
  job keeps its own `false` so migrations still run.

### Added

* ...

### Changed

* ...

### Fixed

* ...

## [0.9.0] 2026-12-16

### Changed

* openwebui: bumped the Open WebUI image from `v0.11.3-4` to `v0.13.3-1`
  (upstream 0.13.3 with the OS2ai patch set rebased). Recommendation: set
  `replicaCount` to 1 before upgrading and restore it afterwards.
  See https://github.com/open-webui/open-webui/releases/tag/v0.13.3 and
  os2ai/builder#3.

## [0.8.1] 2026-11-27

### Security

* Added SECURITY.md pointing to the OS2 community security policy for
  vulnerability reporting under the EU Cyber Resilience Act
  (os2ai/Feedback#48).
* Bumped litellm to `main-v1.84.0-stable` and pinned the image to
  `main-stable` — the previous 1.83.10 pin fell under GHSA-4xpc-pv4p-pm3w
  (critical, unauthenticated auth bypass via the Host header); fixed in
  1.84.0, no configuration changes required. Fixes #75.

### Added

* litellm: template-time guard rejecting non-ASCII characters (e.g. æ/ø/å)
  in model names. LiteLLM >= 1.109 echoes `model_name`,
  `litellm_params.model` and `model_info.id` back in `x-litellm-*` response
  headers; Open WebUI forwards those headers and dies with a latin-1
  `UnicodeEncodeError` on non-ASCII bytes, so every chat with such a model
  fails with a generic "Server Connection Error" while LiteLLM itself logs
  200s. There is no LiteLLM setting to turn the headers off, so the chart
  now fails to template instead, pointing at the offending value and at the
  fix (ASCII `model_name`, pretty display name in Open WebUI under
  Admin -> Models). Sites currently using non-ASCII model names must rename
  them to ASCII before upgrading. See #91.
* argo-cd-resources: optional per-app `ignoreDifferences` passthrough in
  the Application template, for apps whose live state is legitimately
  mutated after sync (operator-managed fields, HPA-managed replicas).
  Fixes #70.

### Changed

* Enabled backup of Adgangskomponent Postgres database per default.
* search-agent: default search provider switched from `staan` to `searxng`,
  so an out-of-the-box install uses the self-hosted SearXNG instead of the
  commercial Staan.ai API. Fixes #89.
* Patch-version bumps of the background services' images within the
  same minor: openwebui's bundled redis `7.4.2-alpine3.21` -> `7.4.12-alpine3.21`,
  argo-cd's bundled redis `8.2.2-alpine` -> `8.2.11-alpine` and its
  redis_exporter `v1.80.1` -> `v1.80.2`, and the vllm runtime image for
  gpt-oss-120b `v0.20.1` -> `v0.20.2`. No configuration changes.
* litellm: the image tag is pinned to `1.109.1` instead of the floating
  `main-stable` tag, which points at exactly this build (same digest).
  Content is unchanged; the pin makes what gets deployed reproducible
  and turns any drift into a visible version bump.

### Fixed

* sealed-secrets: the wrapper Service's instance selector now follows
  the Helm release name instead of hardcoding `sealed-secrets` — under
  any other release name the Service (which bears kubeseal's default
  controller name) selected zero pods, making kubeseal hang against an
  endpointless backend. Fixes #71.
* Cleaned up some comments and empty fields not in use in helm templating

## [0.8.0] 2026-11-13

### Security

* backup-bucket-transformer Roles trimmed to least privilege (litellm,
  openwebui, adgangskomponent): read (get, watch) on the source OBC secret,
  write (create, update, patch) on the transformed secret — previously
  verbs ["*"] on both. Fixes #60.

### Changed

* Updated open-webui to version 0.11.3 (recommend to set replica count to 1 before upgrade and restore after).
  See https://github.com/open-webui/open-webui/releases#release-v0.11.3 a lot have changed since 0.9.6.
* Removed support for Authentik service. The service is not in use outside of
  AarhusAI, as far as we know, and is an alternative to adgangskomponent, which
  we now primarily support. Unless custom work has been done on Authentik
  integration in a cluster, this should have no impact.

### Fixed

* Cleaned up some comments and empty fields not in use in helm templating

## [0.7.0] 2026-10-19

### Added

* Add openai/gpt-oss-120b model.
* Add google/gemma-4-26B-A4B-it model.
* Added agentic search tool and config to enabled it.
  See https://github.com/aarhusai/search-agent/pkgs/container/search-agent
* Updated open-webui to new patch version v0.9.6-7 (added search patch)

### Changed

* Set ENABLE_VERSION_UPDATE_CHECK to false.
  Removing the version pop-up from the openwebui UI.
* Always include streaming usage. always_include_stream_usage: true
  Allows for openwebui to display token usage in it's analytics UI.
* Disable grafana ingress by default
  kube-prometheus-stack 73.2.2 uses a public known admin password that requires immediate change as not to expose the grafana service virtually unprotected.
* Disable open-webui OTEL Metrics
  The same information is found in the ingress/service logs and avoids a cardinality explosion in the end exhausting the disk space.
* Designate a dedicated PVC to WAL storage.
  Backups should no longer be able to exhausts the postgress cluster pods of disk space, preventing db crashes and therefore openwebui crashes due to unavailable postgress db.

## [0.6.0] 2026-08-24

### Changed

* Updated trim message litellm guardrail to support tool call and minor bug fixes.

### Added

* Integration of OS2ai Adgangskomponent, providing authentication with
  Fælleskommunal Adgangsstyring (FKA). The OS2ai Adgangskomponent runs as a
  configured Keycloak-instance in the cluster.

## [0.5.1] - 2026-08-24

### Changed

* Upgraded open-webui to 0.9.6
  This release contains a new patch to fix token count doing embedding (https://github.com/AarhusAI/open-webui/pull/53)
* Changed tool calling to native for better model tool support (will also be default in 0.10.x)
* Updated chunk size to match embedding model - 500 tokens.

## [0.5.0] - 2026-07-01

### Changed

* Upgrade to open-webui 0.8.12

## [0.4.0] - 2026-05-20

### Changed

* Set admin access to other users chats to disabled (false) as default.
* Licensed repo under MPL 2.0.

### Added

* Added optional `directoryRecurse` configuration for Argo CD applications to render
  `spec.source.directory.recurse` when explicitly enabled.

### Fixed

* Rename webui dashboard ConfigMap data key from `dcgm-dashboard.json` to `openwebui-dashboard.json` to 
  avoid Grafana dashboard filename collisions. Fixes issue #11.
* Upgrade to open-webui 0.8.10
* Support for proper tool call with Mistral model
* Pinned vllm version
* New RAG template (so the same template is not used for web-search and RAG)
* Updated litellm to v1.83.10

## [0.3.0] - 2026-03-10

* Upgraded open-webui to v0.8.5 (last release was v0.6.43)
  See [release](https://github.com/open-webui/open-webui/releases) for information about changes. This is a big jump in
  versions, so we recommend you to check the release notes. _Note_ that you should set repalica count to 1 before
  upgrading and back up once upgraded, which is due to the database migrations.
* Groups share settings have changes, so it now has the values: "members" (string), True (boolean — anyone), False
  (boolean — no one). Where "members" matches the default behavior from the last release. It is this change that has
  held release here back.
* The
  tool [Open WebUI Permissions Manager](https://github.com/AarhusAI/open-webui-permissions-manager?tab=readme-ov-file#share-command)
  has been updated to help update all groups to the same share setting.

## [0.2.0] - 2026-02-25

* Changed nodeSelectorTerm on vllm deployments, for better upgradeability
* Added internal backups for PostgreSQL databases below LiteLLM and OpenWeb UI

## [0.1.1] - 2026-01-14

* Added ArgoCD sync waves to LiteLLM to fix database migration timing (first installation)
* Extracted repoUrl in argo-cd-resources to values.yaml for easier configuration
* Added configuration for the OIDC patch (disabled by default)
* Update docker image with the AAK OIDC patch
* Upgrade open-webui to v0.6.43-1 (**Note**: this release has database updates, and you have to set  `replicaCount` to
  one before updating and back to your count after upgrade. This issue has been fixed in 0.7.x release in core).

## [0.1.0] - 2025-12-16

* Removed embedding model from LiteLLM config.
* Update Open-WebUI to use vllm directly for the embedding model.
* Enabled the login form in Open-WebUI as default.
* Disabled oAuth group management in Open-WebUI.
* Comment out TTS/STT in Open-WebUI as this is not part of the default stack.
* Disabled SSO in Open-WebUI.

[Unreleased]: https://github.com/os2ai/helm-deployments/compare/0.9.1...HEAD
[0.9.1]: https://github.com/os2ai/helm-deployments/compare/0.9.0...0.9.1
[0.9.0-rc.0]: https://github.com/os2ai/helm-deployments/compare/0.8.1...0.9.0-rc.0
[0.8.1]: https://github.com/os2ai/helm-deployments/compare/0.8.0...0.8.1
[0.8.0]: https://github.com/os2ai/helm-deployments/compare/0.7.0...0.8.0
[0.7.0]: https://github.com/os2ai/helm-deployments/compare/0.6.0...0.7.0
[0.6.0]: https://github.com/os2ai/helm-deployments/compare/0.5.0...0.6.0
[0.5.1]: https://github.com/os2ai/helm-deployments/compare/0.5.0...0.5.1
[0.5.0]: https://github.com/os2ai/helm-deployments/compare/0.4.0...0.5.0
[0.4.0]: https://github.com/os2ai/helm-deployments/compare/0.3.0...0.4.0
[0.3.0]: https://github.com/os2ai/helm-deployments/compare/0.2.0...0.3.0
[0.2.0]: https://github.com/os2ai/helm-deployments/compare/0.1.1...0.2.0
[0.1.1]: https://github.com/os2ai/helm-deployments/compare/0.1.0...0.1.1
[0.1.0]: https://github.com/os2ai/helm-deployments/releases/tag/0.1.0
