# VirtuSphere Portal E2E (dev-only)

Playwright end-to-end layer for the portal. **Dev-/CI-host tooling, not part of the shipped artifact** (ADR-0028): `node_modules` is git-ignored and nothing here is mounted into the runtime containers. The Integration lane runs Chromium against its throwaway QA stack; the Release lane adds Firefox, WebKit and Windows Edge.

## Prerequisites

- Node on the dev host.
- Playwright Chromium for the Integration lane; Firefox and WebKit for the Release matrix. Override a system Chromium with `PLAYWRIGHT_CHROMIUM`. Windows Edge uses the installed `msedge` channel.

## Install

```bash
cd tests/e2e
npm ci
npx playwright install chromium firefox webkit
```

## Run

The suite runs only through the canonical runner against its throwaway QA stack, never against the development stack (it seeds and deletes mission and job rows). From PowerShell in the repository root:

```powershell
powershell -NoProfile -File scripts\check.ps1 -Lane Integration -Gate qa-stack,e2e-portal
```

Firefox, WebKit and Windows Edge run in the gates `e2e-browser-matrix` and `e2e-msedge` of the Release lane. `npm run report` in `tests/e2e` opens the last HTML report.

The `setup` project seeds the `e2e_user` account (role `user`) through the PHP container and logs in once per role, caching `storageState` under `.auth/`. Specs reuse those sessions. A portal session ends 3600 s after login, so specs import `test` from `lib/test.js` instead of `@playwright/test`: it signs both roles in again at the start of every browser project and every 20 minutes, which keeps a long matrix run off the session-expiry dialog (M1). `tests/spec-imports.test.js` enforces the import.

## What it covers

The complete spec list is `specs/`, the page matrix is `lib/pages.js`. Three entry points:

- `specs/auth.setup.js` — seeds the user role, authenticates admin + user.
- `specs/health-matrix.spec.js` (TESTPLAN 3.1) — every page in `lib/pages.js` × {light, dark} × {admin, user}: loads with the right access outcome, does not redirect away (a redirect answers 200 from its target, so everything after would be checked under the wrong page's name), no PHP error/notice in the HTML, no console error or CSP violation, no request off `127.0.0.1` (air-gap proof), no raw `module.key` leaking as text. The key prefixes come from the catalog filenames, not from a list. Under the admin role the same test then runs the TESTPLAN 3.6 accessibility step on the same page: every `<details>` opened, the form reference scan (`lib/form-accessibility.js`) and axe-core for WCAG 2.1/2.2 A+AA (one goto and one seed for both, QL4; this was `accessibility.spec.js`).
- `specs/deploy-log.spec.js` — newest-tail HTML, cursor-stable older pages, bounded live drain through an atomic terminal line, complete retained NDJSON, session/permission stops and bounded single-flight retry after a network fault.

A page in `lib/pages.js` that only renders something concrete with a parameter carries a `query` builder; the ids come from `lib/matrix-seed.js`, which the health matrix (with its a11y step) seeds once per file under its own prefix. That is what puts `mission_details.php`, `vm_edit.php` and `deploy.php` *with* a mission into the matrix: without a mission the deploy page has neither a storage table nor warning boxes in the DOM at all.

Seeds and DB proofs go through `lib/php.js` (`runPhp`, `phpJson`): a PHP snippet with the app bootstrap, run inside the PHP container. A snippet does not cost its own `docker exec` (C4): each Playwright worker process keeps one long-lived `docker exec -i <php> php -r <loop>` per container user (`lib/exec-channel.js`, a worker thread behind a synchronous `Atomics.wait` call), and the loop starts a fresh `php` process for every snippet (`lib/php-channel-loop.js`), so no state carries over from one snippet to the next. A channel that does not start, dies, answers out of protocol or overruns fails the call; the next call opens a new channel, and nothing falls back silently. `VIRTUSPHERE_E2E_EXEC_CHANNEL=0` returns to one `docker exec` per call for comparison runs. `lib/db.js` (direct `mysql` in the MySQL container, whose port is deliberately unpublished) has no caller today and keeps one `docker exec` per statement.

Every call is counted: the run writes `test-results/exec-profile.json` (calls, `docker exec` processes, waiting time and its distribution per spec, project and transport) and a copy into the run's HTML report folder, which survives the next gate.

## Environment overrides

| Variable | Default |
|---|---|
| `VIRTUSPHERE_BASE_URL` | `http://127.0.0.1:8021/portal/` |
| `PLAYWRIGHT_CHROMIUM` | optional explicit Chromium executable; otherwise Playwright cache |
| `VIRTUSPHERE_ADMIN_USER` / `VIRTUSPHERE_ADMIN_PASS` | `admin` / `admin12345678` |
| `VIRTUSPHERE_PHP_CONTAINER` | `virtusphere-v2-webapp-php-1` |
| `VIRTUSPHERE_MYSQL_CONTAINER` | `virtusphere-v2-webapp-mysql-1` |
| `VIRTUSPHERE_E2E_EXEC_CHANNEL` | on; `0` runs one `docker exec` per seed/proof call |
