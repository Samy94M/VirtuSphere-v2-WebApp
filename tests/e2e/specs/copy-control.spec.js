// HK1 (11.12.2026): the shared copy control (A44/R52) in the browser.
//
// Over plain HTTP with a host name or IP the page is no secure context and has
// no navigator.clipboard (K1). The click then copies through the browser's
// older copy command on a short-lived read-only field; only when both paths
// fail is it a failure. The outcome shows inside the button, whose width does
// not change, so the sentence around it never moves (K2). The suite reaches the
// QA portal on 127.0.0.1, a secure context, so the insecure origin is
// reproduced by removing navigator.clipboard; the fallback is proven through
// the copy event the older command fires, which carries the copied text on
// every engine. Reading the clipboard back needs Chromium's permission model
// and runs only there.
//
// Runs in Chromium (e2e-portal) and in Firefox and WebKit (e2e-browser-matrix).

const { test, expect } = require('../lib/test');
const { ROLES } = require('../lib/auth');
const { runPhp, phpJson } = require('../lib/php');

test.use({ storageState: ROLES.admin.storageState });

// A command with quotes and stars (Stack tab) and a Windows path with
// backslashes (Catalog tab). Both are host values that keep their button.
const SCHEDULE = 'sudo sh scripts/install-backup-schedule.sh --schedule "0 6 * * *"';
const WINDOWS_PATH = '%ProgramData%\\VirtuSphere\\Logs';

const MARK = 'e2ecopycontrol';
const RUN_ID = '018f2f49-5e41-4d55-8f05-8f55a5335e72';

const LABELS = {
  en: { idle: 'Copy', done: 'Copied', failed: 'Failed', command: 'Copy Command: ' },
  de: { idle: 'Kopieren', done: 'Kopiert', failed: 'Fehler', command: 'Befehl kopieren: ' },
};

function escapeRegExp(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function cleanup() {
  runPhp(`
$db = db();
$db->query("DELETE FROM deploy_missions WHERE mission_name = '${MARK}-mission'");
$db->query("DELETE FROM deploy_package_run_markers WHERE run_id = UUID_TO_BIN('${RUN_ID}')");
`);
}

// One package run, for the support copy (a multi-line form field) and the
// attempt link (data-copy-link) of the package report.
function seedRun() {
  return phpJson(`
$db = db();
$db->query("INSERT INTO deploy_missions (mission_name, mission_status) VALUES ('${MARK}-mission', 'active')");
$mission = (int) $db->insert_id;
$name = '${MARK}-vm';
$stmt = $db->prepare('INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname) VALUES (?, ?, ?)');
$stmt->bind_param('iss', $mission, $name, $name);
$stmt->execute();
$vm = (int) $db->insert_id;
$db->query("INSERT INTO deploy_package_run_markers (run_id, expires_at) VALUES (UUID_TO_BIN('${RUN_ID}'), DATE_ADD(UTC_TIMESTAMP(6), INTERVAL 1 DAY))");
$db->query("INSERT INTO deploy_package_runs
    (run_id, vm_id, device_generation, acceptance_generation, rollout_revision,
     project_name, package_version, run_context, mac_candidates, client_started_at,
     first_received_at, last_evidence_at)
    SELECT UUID_TO_BIN('${RUN_ID}'), {$vm}, v.package_report_generation,
           s.acceptance_generation, 1, 'E2E-COPY-PACKAGE', '1.0', 'system', JSON_ARRAY(),
           UTC_TIMESTAMP(6), UTC_TIMESTAMP(6), UTC_TIMESTAMP(6)
    FROM deploy_vms v CROSS JOIN deploy_package_report_state s WHERE v.id = {$vm} AND s.id = 1");
echo 'JSON' . json_encode(['mission' => $mission, 'vm' => $vm]) . 'JSON';
`);
}

// Every copy event the page sees, with the text it put on the clipboard.
async function recordCopies(page) {
  await page.addInitScript(() => {
    window.__copies = [];
    window.addEventListener('copy', (event) => {
      window.__copies.push(event.clipboardData ? event.clipboardData.getData('text/plain') : null);
    });
  });
}

async function copies(page) {
  return page.evaluate(() => window.__copies.slice());
}

async function resetCopies(page) {
  await page.evaluate(() => { window.__copies = []; });
}

// The insecure origin: no navigator.clipboard at all.
async function removeClipboard(page) {
  await page.evaluate(() => {
    Object.defineProperty(navigator, 'clipboard', { configurable: true, value: undefined });
  });
}

// Both paths refused: no clipboard, and the older command copies nothing.
async function refuseBothPaths(page) {
  await removeClipboard(page);
  await page.evaluate(() => {
    document.execCommand = () => false;
  });
}

async function openHelp(page, panel, { width = 1366, lang = 'en' } = {}) {
  await page.setViewportSize({ width, height: 900 });
  await page.goto(`help.php?lang=${lang}#panel-${panel}`);
  await expect(page.locator(`#panel-${panel}`)).toBeVisible();
}

// The control of one exact value in a help tab, opened and scrolled into view.
async function helpControl(page, panel, value) {
  const control = page.locator(`#panel-${panel} .copy-control`)
    .filter({ has: page.locator('code.copy-value', { hasText: new RegExp(`^${escapeRegExp(value)}$`) }) })
    .first();
  await expect(control).toHaveCount(1);
  await control.evaluate((node) => {
    let details = node.closest('details');
    while (details) {
      details.open = true;
      details = details.parentElement ? details.parentElement.closest('details') : null;
    }
    node.scrollIntoView({ block: 'center' });
  });
  return control;
}

// Document position and size of the block around the button and of the block
// after it. Equal before, during and after the confirmation means no sentence
// moved.
async function layoutAround(button) {
  return button.evaluate((node) => {
    const block = node.closest('p, li, td, dd, .help-note') || node.parentElement;
    let next = block.nextElementSibling;
    let parent = block.parentElement;
    while (!next && parent) {
      next = parent.nextElementSibling;
      parent = parent.parentElement;
    }
    const box = (element) => {
      if (!element) {
        return null;
      }
      const rect = element.getBoundingClientRect();
      return { top: rect.top + window.scrollY, height: rect.height, left: rect.left, width: rect.width };
    };
    return { block: box(block), next: box(next), button: box(node) };
  });
}

async function expectIdle(button, labels) {
  await expect(button).not.toHaveAttribute('data-copy-state', /./, { timeout: 5000 });
  await expect(button.locator('.copy-label-idle')).toBeVisible();
  await expect(button.locator('.copy-label-idle')).toHaveText(labels.idle);
  await expect(button.locator('.copy-label-done')).toBeHidden();
  await expect(button.locator('.copy-label-failed')).toBeHidden();
}

test.beforeEach(() => cleanup());
test.afterAll(async ({ browser }) => {
  cleanup();
  // ?lang=de is stored in the shared admin session; hand it back (see
  // etappe12-ux.spec.js).
  const context = await browser.newContext({ storageState: ROLES.admin.storageState });
  try {
    const page = await context.newPage();
    await page.goto('dashboard.php?lang=auto');
  } finally {
    await context.close();
  }
});

test('a help command and a help path copy their exact value and confirm inside the button', async ({ page, context, browserName }) => {
  const canReadClipboard = browserName === 'chromium';
  if (canReadClipboard) {
    await context.grantPermissions(['clipboard-read', 'clipboard-write']);
  }
  await recordCopies(page);

  for (const [panel, value] of [['stack', SCHEDULE], ['packages', WINDOWS_PATH]]) {
    await openHelp(page, panel);
    const control = await helpControl(page, panel, value);
    const button = control.locator('.copy-button');
    const name = await button.getAttribute('aria-label');
    expect(name, 'K11: the name of a short static value names the value').toContain(value);
    await expectIdle(button, LABELS.en);

    // Keyboard, as an operator without a mouse would: a mouse click does not
    // focus a button in every engine (WebKit), Enter on a focused one does.
    await resetCopies(page);
    await button.focus();
    await button.press('Enter');
    await expect(button).toHaveAttribute('data-copy-state', 'done');
    await expect(button.locator('.copy-label-done')).toBeVisible();
    await expect(button.locator('.copy-label-idle')).toBeHidden();
    await expect(button, 'the name does not change while the confirmation shows').toHaveAccessibleName(name);
    await expect(button).toBeFocused();
    await expect(control.locator('[data-copy-status]')).toHaveText(LABELS.en.done);

    if (canReadClipboard) {
      expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(value);
    } else {
      // Firefox and WebKit refuse the Chromium permission names; where the
      // Clipboard API refuses, the click took the older path, whose copy
      // event carries the text.
      const seen = await copies(page);
      if (seen.length > 0) {
        expect(seen).toEqual([value]);
      }
    }

    await expectIdle(button, LABELS.en);
    await expect(control.locator('[data-copy-status]')).toHaveText('');
    await expect(control.locator('code.copy-value')).toHaveText(value);
  }
});

for (const lang of ['en', 'de']) {
  for (const width of [1366, 375]) {
    test(`nothing around the button moves on success or failure (${lang}, ${width} px)`, async ({ page }) => {
      const labels = LABELS[lang];
      await openHelp(page, 'stack', { width, lang });
      const control = await helpControl(page, 'stack', SCHEDULE);
      const button = control.locator('.copy-button');
      await expectIdle(button, labels);
      await expect(button).toHaveAccessibleName(labels.command + SCHEDULE);

      // The status line takes no space: it is a live region, not visible text.
      const status = await control.locator('[data-copy-status]').boundingBox();
      expect(status.width).toBeLessThanOrEqual(1);
      expect(status.height).toBeLessThanOrEqual(1);

      const before = await layoutAround(button);
      expect(before.next, 'a block follows the paragraph').not.toBeNull();

      // Success, through the older path so every engine takes the same branch.
      await removeClipboard(page);
      await button.click();
      await expect(button).toHaveAttribute('data-copy-state', 'done');
      await expect(button.locator('.copy-label-done')).toHaveText(labels.done);
      expect(await layoutAround(button), 'success moves nothing').toEqual(before);
      await expectIdle(button, labels);
      expect(await layoutAround(button), 'the reset moves nothing').toEqual(before);

      // Failure of both paths.
      await refuseBothPaths(page);
      await page.evaluate(() => window.getSelection().removeAllRanges());
      await button.click();
      await expect(button).toHaveAttribute('data-copy-state', 'failed');
      await expect(button.locator('.copy-label-failed')).toHaveText(labels.failed);
      expect(await layoutAround(button), 'failure moves nothing').toEqual(before);
      await expectIdle(button, labels);
      expect(await layoutAround(button), 'the reset after a failure moves nothing').toEqual(before);
    });
  }
}

test('without navigator.clipboard the older copy path copies the exact value', async ({ page }) => {
  await recordCopies(page);
  await openHelp(page, 'stack');
  await removeClipboard(page);

  const control = await helpControl(page, 'stack', SCHEDULE);
  const button = control.locator('.copy-button');
  await resetCopies(page);
  await button.click();

  await expect(button).toHaveAttribute('data-copy-state', 'done');
  expect(await copies(page), 'quotes and stars arrive unchanged').toEqual([SCHEDULE]);
  await expect(control.locator('[data-copy-status]')).toHaveText(LABELS.en.done);
  await expect(page.locator('.copy-scratch'), 'the field is gone after the click').toHaveCount(0);
  await expect(page.locator('textarea[aria-hidden="true"]')).toHaveCount(0);
  await expect(button).toBeFocused();

  // A refused write takes the same fallback (rejected promise).
  await expectIdle(button, LABELS.en);
  await page.evaluate(() => {
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText: () => Promise.reject(new Error('fixture refusal')) },
    });
  });
  await resetCopies(page);
  await button.click();
  await expect(button).toHaveAttribute('data-copy-state', 'done');
  expect(await copies(page)).toEqual([SCHEDULE]);
  await expect(page.locator('.copy-scratch')).toHaveCount(0);
});

test('backslashes and a fast double click copy the exact value and leave nothing behind', async ({ page }) => {
  await recordCopies(page);
  await openHelp(page, 'packages');
  await removeClipboard(page);

  const control = await helpControl(page, 'packages', WINDOWS_PATH);
  const button = control.locator('.copy-button');
  const scrollBefore = await page.evaluate(() => window.scrollY);
  await resetCopies(page);
  await button.dblclick();

  await expect(button).toHaveAttribute('data-copy-state', 'done');
  const seen = await copies(page);
  expect(seen.length).toBeGreaterThanOrEqual(1);
  for (const text of seen) {
    expect(text).toBe(WINDOWS_PATH);
  }
  await expect(page.locator('.copy-scratch')).toHaveCount(0);
  await expect(button).toBeFocused();
  expect(await page.evaluate(() => window.scrollY), 'the fallback does not scroll').toBe(scrollBefore);
  await expectIdle(button, LABELS.en);
});

test('when both paths fail the button says so and the static value is selected', async ({ page }) => {
  await openHelp(page, 'stack');
  await refuseBothPaths(page);

  const control = await helpControl(page, 'stack', SCHEDULE);
  const button = control.locator('.copy-button');
  const widthBefore = (await button.boundingBox()).width;
  await button.click();

  await expect(button).toHaveAttribute('data-copy-state', 'failed');
  await expect(button.locator('.copy-label-failed')).toBeVisible();
  await expect(button.locator('.copy-label-done'), 'never the success label').toBeHidden();
  await expect(control.locator('[data-copy-status]')).toHaveText('Copying is not available. Copy the displayed value manually.');
  expect(await page.evaluate(() => window.getSelection().toString()), 'Ctrl+C is enough').toBe(SCHEDULE);
  await expect(button).toBeFocused();
  expect((await button.boundingBox()).width).toBe(widthBefore);
  await expect(page.locator('.copy-scratch')).toHaveCount(0);
  await expectIdle(button, LABELS.en);
});

test('the multi-line support copy and the attempt link copy through the older path', async ({ page }) => {
  const ids = seedRun();
  await recordCopies(page);
  await page.goto(`package_run.php?mission_id=${ids.mission}&vm_id=${ids.vm}&run_id=${RUN_ID}&lang=en`);
  await expect(page.locator('#main').getByRole('heading', { name: 'Package report' })).toBeVisible();
  await removeClipboard(page);

  await page.getByText('Text copy for support').click();
  const support = page.locator('#package-report-support-text');
  const expected = await support.inputValue();
  expect(expected, 'the support copy has several lines').toContain('\n');
  const supportButton = page.locator('[data-copy-source="package-report-support-text"]');
  await expect(supportButton).toHaveAccessibleName('Copy Text copy for support');
  await resetCopies(page);
  await supportButton.click();
  await expect(supportButton).toHaveAttribute('data-copy-state', 'done');
  expect(await copies(page), 'line breaks stay').toEqual([expected]);
  await expect(supportButton).toBeFocused();

  // The button reads the field at click time and trims nothing: leading
  // blanks, a tab and a trailing line break arrive as they are.
  const padded = `  ${expected}\t\n`;
  await support.evaluate((field, value) => { field.value = value; }, padded);
  await expectIdle(supportButton, LABELS.en);
  await resetCopies(page);
  await supportButton.click();
  await expect(supportButton).toHaveAttribute('data-copy-state', 'done');
  expect(await copies(page), 'nothing is trimmed').toEqual([padded]);

  const linkButton = page.locator('[data-copy-link]');
  const href = await linkButton.getAttribute('data-copy-link');
  const absolute = await page.evaluate((relative) => new URL(relative, document.baseURI).href, href);
  await resetCopies(page);
  await linkButton.click();
  await expect(linkButton).toHaveAttribute('data-copy-state', 'done');
  expect(await copies(page)).toEqual([absolute]);
  await expect(page.locator('.copy-scratch')).toHaveCount(0);

  // A form field is not selected after a failure (its selection would not be
  // the document selection while the button keeps focus); a link's label is
  // not the URL. Neither is marked, the button still says it failed.
  await refuseBothPaths(page);
  await page.evaluate(() => window.getSelection().removeAllRanges());
  await expectIdle(supportButton, LABELS.en);
  await supportButton.click();
  await expect(supportButton).toHaveAttribute('data-copy-state', 'failed');
  await expect(supportButton).toBeFocused();
  expect(await page.evaluate(() => window.getSelection().toString())).toBe('');
});

test.describe('without JavaScript', () => {
  test.use({ javaScriptEnabled: false });

  test('no copy button is shown and the values stay in the page', async ({ page }) => {
    await page.setViewportSize({ width: 1366, height: 900 });
    await page.goto('help.php?lang=en');
    await expect(page.locator('#panel-stack code.copy-value', { hasText: SCHEDULE }).first(), 'the value stays selectable text').toBeAttached();
    // HK2: not a fixed count (K6 took the buttons from the document paths): the
    // button of the schedule command is in the markup, and so is at least one more.
    await expect(page.locator('#panel-stack .copy-control', { has: page.locator('code.copy-value', { hasText: SCHEDULE }) }).locator('.copy-button'), 'the button of the value is in the markup').toHaveCount(1);
    expect(await page.locator('.copy-button').count(), 'the buttons are in the markup').toBeGreaterThan(0);
    await expect(page.locator('.copy-button:visible')).toHaveCount(0);
    // Not displayed at all, so no gap stays behind the value.
    const displays = await page.locator('.copy-button').evaluateAll((buttons) => [...new Set(buttons.map((b) => getComputedStyle(b).display))]);
    expect(displays).toEqual(['none']);
  });
});

test('the head script shows the buttons before core.js runs, so nothing appears late', async ({ page }) => {
  // With the deferred core.js blocked, only the early head script of
  // layout_header() has run: the buttons must already take their place.
  await page.route(/assets\/core\.js/, (route) => route.abort());
  await openHelp(page, 'stack');
  await expect(page.locator('html')).toHaveAttribute('data-js', '');
  const control = await helpControl(page, 'stack', SCHEDULE);
  await expect(control.locator('.copy-button')).toBeVisible();
  await expect(control.locator('.copy-button .copy-label-idle')).toBeVisible();
});
