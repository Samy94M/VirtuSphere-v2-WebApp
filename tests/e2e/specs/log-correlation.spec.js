// Etappe 15.8/15.9: following one request through the audit log.
//
// The chain under test is the operator's: an error message hands out a
// correlation id, the audit row shows the same id with a copy button, the id
// filters the log to that one request, and the jobs it enqueued are listed
// beside it with a link into their logs. Every step of that is browser
// behaviour - the clipboard write, the confirmation, the field error on a
// partial id - and none of it is visible to a source scan.

const { test, expect } = require('../lib/test');
const { ROLES } = require('../lib/auth');
const { runPhp, phpJson } = require('../lib/php');

test.use({ storageState: ROLES.admin.storageState });

const IP = '203.0.113.44';
// Sixteen lowercase hex characters, the shape virtusphere_correlation_id()
// mints. A memorable-but-not-hex id would simply be refused by the filter.
const TRACE = 'e2ecc0de00000001';

function seed() {
  return phpJson(`
$db = db();
$stmt = $db->prepare("INSERT INTO deploy_logs (ip, category, log_message, correlation_id, created_at, updated_at) VALUES (?, 'auth', 'e2e correlation fixture', ?, NOW(), NOW())");
$ip = '${IP}';
$trace = '${TRACE}';
$stmt->bind_param('ss', $ip, $trace);
$stmt->execute();

// A second row of the SAME request: a trace is only useful if it gathers more
// than one line.
$stmt = $db->prepare("INSERT INTO deploy_logs (ip, category, log_message, correlation_id, created_at, updated_at) VALUES (?, 'auth', 'e2e correlation fixture two', ?, NOW(), NOW())");
$stmt->bind_param('ss', $ip, $trace);
$stmt->execute();

// A row of a DIFFERENT request, so an exact filter has something to exclude.
$other = '${TRACE}ff';
$stmt = $db->prepare("INSERT INTO deploy_logs (ip, category, log_message, correlation_id, created_at, updated_at) VALUES (?, 'auth', 'e2e correlation foreign row', ?, NOW(), NOW())");
$stmt->bind_param('ss', $ip, $other);
$stmt->execute();

// A system job (no mission) carrying the same trace.
$stmt = $db->prepare("INSERT INTO deploy_jobs (mission_id, status, correlation_id, created_at, updated_at) VALUES (NULL, 'succeeded', ?, NOW(), NOW())");
$stmt->bind_param('s', $trace);
$stmt->execute();
$jobId = (int) $db->insert_id;

echo 'JSON' . json_encode(['jobId' => $jobId]) . 'JSON';
`);
}

function cleanup() {
  runPhp(`
$db = db();
$stmt = $db->prepare('DELETE FROM deploy_jobs WHERE correlation_id LIKE ?');
$like = '${TRACE}%';
$stmt->bind_param('s', $like);
$stmt->execute();
$stmt = $db->prepare('DELETE FROM deploy_logs WHERE ip = ?');
$ip = '${IP}';
$stmt->bind_param('s', $ip);
$stmt->execute();
echo 'CLEANED';
`);
}

function seedPagination(count) {
  return phpJson(`
$db = db();
$stmt = $db->prepare("INSERT INTO deploy_logs (ip, category, log_message, created_at, updated_at) VALUES (?, 'auth', ?, '2026-09-13 06:00:00', '2026-09-13 06:00:00')");
$ip = '${IP}';
$ids = [];
for ($i = 0; $i < ${Number(count)}; ++$i) {
    $message = 'e2e keyset fixture ' . $i;
    $stmt->bind_param('ss', $ip, $message);
    $stmt->execute();
    $ids[] = (int) $db->insert_id;
}
echo 'JSON' . json_encode(['ids' => $ids]) . 'JSON';
`);
}

async function visibleLogIds(page) {
  return (await page.locator('table').first().locator('tbody tr td:first-child').allTextContents())
    .map((value) => Number(value));
}

test.beforeEach(() => cleanup());
test.afterAll(() => cleanup());

test('the audit table shows the correlation id and copies it on demand', async ({ page, context, browserName }) => {
  seed();
  // `clipboard-read`/`clipboard-write` are Chromium permission names; Firefox
  // and WebKit refuse them outright ("Unknown permission"), which failed this
  // test on both engines for a reason that had nothing to do with the portal.
  //
  // The split is deliberate rather than a skip. What every engine must show is
  // the contract from the portal rules: the copy control is a real button, it
  // is keyboard-operable, and it announces its outcome either way, because a
  // plain-HTTP LAN portal has no `navigator.clipboard` at all and the failure
  // is a normal branch. Reading the clipboard BACK is the one assertion that
  // needs the Chromium permission model, so only that part is conditional.
  const canReadClipboard = browserName === 'chromium';
  if (canReadClipboard) {
    await context.grantPermissions(['clipboard-read', 'clipboard-write']);
  }
  await page.goto(`logs.php?tab=security&ip=${IP}`);

  const row = page.locator('tbody tr', { hasText: 'e2e correlation fixture two' }).first();
  await expect(row.locator('.correlation-id code')).toHaveText(TRACE);

  // Keyboard-operable because it is a real button: focus it and press Enter,
  // rather than clicking, so the assertion is about the control and not about
  // a mouse handler that happens to work.
  const copy = row.locator('.correlation-id .copy-button');
  await copy.focus();
  await expect(copy).toBeFocused();
  await copy.press('Enter');

  // Shown inside the button and announced on every engine (HK1/K2): where the
  // Clipboard API refuses, the older copy path takes over, so the outcome is
  // a success everywhere. An empty status would be the silent catch the
  // portal rules forbid.
  await expect(copy, 'the copy is confirmed visibly').toHaveAttribute('data-copy-state', 'done');
  await expect(copy.locator('.copy-label-done')).toBeVisible();
  await expect(row.locator('[data-copy-status]')).not.toBeEmpty();

  // The value itself is verifiable only where the clipboard can be read back.
  if (canReadClipboard) {
    expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(TRACE);
  }

  // And the id stays selectable text regardless, which is the fallback the
  // help promises for a browser without clipboard access.
  await expect(row.locator('.correlation-id code')).toHaveText(TRACE);

  // A refused write falls back to the older copy path (HK1/K1), whose copy
  // event carries the id; the same button reports success and keeps focus.
  await expect(copy).not.toHaveAttribute('data-copy-state', /./, { timeout: 5000 });
  await page.evaluate(() => {
    window.__copies = [];
    window.addEventListener('copy', (event) => { window.__copies.push(event.clipboardData.getData('text/plain')); });
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText: () => Promise.reject(new Error('fixture refusal')) },
    });
  });
  await copy.press('Enter');
  await expect(copy).toHaveAttribute('data-copy-state', 'done');
  await expect(copy).toBeFocused();
  expect(await page.evaluate(() => window.__copies)).toEqual([TRACE]);

  // Only when both paths fail is it a failure, and a normal branch rather than
  // a caught success: the button says so, keeps focus, the status carries the
  // full sentence and the id is selected for Ctrl+C, unchanged.
  await expect(copy).not.toHaveAttribute('data-copy-state', /./, { timeout: 5000 });
  await page.evaluate(() => {
    document.execCommand = () => false;
  });
  await copy.press('Enter');
  await expect(copy).toHaveAttribute('data-copy-state', 'failed');
  await expect(copy.locator('.copy-label-done')).toBeHidden();
  await expect(copy).toBeFocused();
  await expect(row.locator('[data-copy-status]')).toContainText('not available');
  expect(await page.evaluate(() => window.getSelection().toString())).toBe(TRACE);
  await expect(row.locator('.correlation-id code')).toHaveText(TRACE);
});

test('an exact correlation filter shows one request and the jobs it enqueued', async ({ page }) => {
  const { jobId } = seed();

  await page.goto(`logs.php?tab=security&ip=${IP}`);
  await page.locator('tbody tr', { hasText: 'e2e correlation fixture two' }).first()
    .locator('.correlation-id a').click();
  await expect(page).toHaveURL(new RegExp(`correlation=${TRACE}`));

  // The trace gathers this request's rows and nothing else. The link drops the
  // IP filter on purpose: a trace is the whole request, not the part of it that
  // matched what was on screen before.
  const messages = page.locator('tbody td.log-message');
  await expect(messages).toHaveCount(2);
  await expect(messages.first()).toContainText('e2e correlation fixture');
  await expect(page.locator('tbody tr', { hasText: 'foreign row' })).toHaveCount(0);

  // Inside the trace the id no longer links: a link to the page you are on
  // reads as a different page.
  await expect(page.locator('tbody .correlation-id a')).toHaveCount(0);
  await expect(page.locator('tbody .correlation-id .copy-button').first()).toBeVisible();

  const jobs = page.locator('section.panel', { hasText: 'Deploy jobs of this request' });
  await expect(jobs, 'the jobs of the traced request are listed beside its rows').toBeVisible();
  await expect(jobs.locator('tbody tr')).toHaveCount(1);
  await expect(jobs.locator('tbody tr')).toContainText(String(jobId));
  await expect(jobs.locator('tbody tr'), 'a job without a mission is named, not blank').toContainText('System job');
  await expect(jobs.locator(`a[href="deploy_log.php?id=${jobId}"]`), 'admin holds deploy.run').toHaveCount(1);
  // The retention windows differ, so the panel says so: an old trace with audit
  // rows and no jobs must not read as "this request enqueued nothing".
  await expect(jobs).toContainText('The job log of a deploy job is kept only');
});

test('a partial correlation id is refused and nothing is queried', async ({ page }) => {
  seed();
  await page.goto(`logs.php?tab=security&correlation=${TRACE.slice(0, 6)}`);

  const field = page.locator('input[name="correlation"]');
  await expect(field, 'the rejected value stays visible').toHaveValue(TRACE.slice(0, 6));
  await expect(field).toHaveAttribute('aria-invalid', 'true');
  await expect(page.locator('.field-error')).toBeVisible();

  // Not "nothing found": the filter was never run, and saying otherwise reports
  // a result the page did not obtain.
  await expect(page.locator('td.table-empty')).toContainText('was not run');
  await expect(page.locator('tbody td.log-message')).toHaveCount(0);
  // A refused filter is not exportable either.
  await expect(page.locator('a[href*="export=csv"]')).toHaveCount(0);
  // And the jobs panel does not appear for a filter that was not run.
  await expect(page.locator('section.panel', { hasText: 'Deploy jobs of this request' })).toHaveCount(0);
});

test('the deploy job log names its own correlation id', async ({ page }) => {
  const { jobId } = seed();
  await page.goto(`deploy_log.php?id=${jobId}`);

  // E2 (29.10.2026): the id lives in the collapsed technical details, open to
  // every reader, instead of a headline card.
  const details = page.locator('[data-deploy-technical]');
  await expect(details).not.toHaveAttribute('open', /.*/);
  await details.locator('summary').click();
  const card = details.locator('p', { hasText: 'Correlation ID' });
  await expect(card.locator('code')).toHaveText(TRACE);
  await expect(card.locator(`a[href*="correlation=${TRACE}"]`), 'the id leads to its audit trace').toHaveCount(1);
  await expect(card.locator('.copy-button')).toBeVisible();
});

test('audit cursor windows survive inserts, reset with filters, and recover stale positions', async ({ page }) => {
  const { ids } = seedPagination(123);
  await page.goto(`logs.php?tab=security&category=auth&ip=${IP}`);

  const newestIds = ids.slice(-50).reverse();
  expect(await visibleLogIds(page)).toEqual(newestIds);
  await expect(page.getByRole('link', { name: 'Older entries' })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Newer entries' })).toHaveCount(0);

  await page.getByRole('link', { name: 'Older entries' }).click();
  await expect(page).toHaveURL(/before=\d+/);
  expect(await visibleLogIds(page)).toEqual(ids.slice(-100, -50).reverse());

  // A concurrent insert must not leak into the previous window when the
  // operator navigates back. It becomes its own newer window instead.
  const inserted = seedPagination(3).ids;
  await page.getByRole('link', { name: 'Newer entries' }).click();
  expect(await visibleLogIds(page)).toEqual(newestIds);
  await expect(page.getByRole('link', { name: 'Newer entries' })).toBeVisible();
  await page.getByRole('link', { name: 'Newer entries' }).click();
  expect(await visibleLogIds(page)).toEqual(inserted.slice().reverse());

  // The GET form owns only filters. Submitting it cannot carry a cursor from
  // the current window into a different result set.
  const filter = page.locator('form[action="logs.php"]');
  await expect(filter.locator('[name="before"], [name="after"]')).toHaveCount(0);
  await filter.locator('input[name="q"]').fill('e2e keyset fixture');
  await filter.getByRole('button', { name: 'Filter', exact: true }).click();
  await expect(page).toHaveURL(/q=e2e(?:\+|%20)keyset(?:\+|%20)fixture/);
  expect(page.url()).not.toMatch(/[?&](?:before|after)=/);
  expect(await visibleLogIds(page)).toEqual(inserted.slice().reverse().concat(newestIds.slice(0, 47)));

  // Retention or deletion can exhaust a saved boundary. The page says so and
  // offers the preserved filter at its newest position; it never fabricates a
  // numeric page or silently widens the question.
  await page.goto(`logs.php?tab=security&category=auth&ip=${IP}&before=${Math.min(...ids)}`);
  await expect(page.locator('td.table-empty')).toContainText('position is no longer available');
  const newest = page.getByRole('link', { name: 'Go to newest entries' });
  await expect(newest).toBeVisible();
  await expect(newest).toHaveAttribute('href', `logs.php?tab=security&ip=${IP}&category=auth`);
  await expect(page.locator('.pagination-info')).toHaveCount(0);
});
