// AU8: the help page can be searched, the browser's own find reaches every tab,
// every subheading and FAQ question has a jump mark, portal pages jump to their
// section, and the page keeps its tab row and contents in view, marks warnings,
// offers commands and paths for copying and prints only the help text.
// Runs in Chromium (e2e-portal) and in Firefox and WebKit (e2e-browser-matrix).

const { test, expect } = require('../lib/test');
const { ROLES } = require('../lib/auth');
const { phpJson, runPhp } = require('../lib/php');

test.use({ storageState: ROLES.admin.storageState });

const DIRECTORY_LIBS = ['lib/crypto.php', 'lib/repo/directory.php'];

// The System status card of Active Directory renders only with a saved
// configuration. A draft (not enabled) is enough for the card; it is inserted
// only where none exists and removed again (the suite runs on one worker).
function seedDirectoryDraft() {
  return phpJson(`
$inserted = false;
if (repo_directory_config(db()) === null) {
    $ca = file_get_contents('/var/www/html/tests/fixtures/ldap/root-a.crt.txt');
    $cipher = crypto_encrypt_secret('fixture-svc-Pass123!');
    $stmt = db()->prepare('INSERT INTO deploy_ad_config (id, enabled, revision, user_search_base_dn, bind_upn, bind_secret_ciphertext, ca_certificate_pem, created_by, updated_by) VALUES (1, 0, 1, ?, ?, ?, ?, 1, 1)');
    $base = 'ou=people,dc=vs-ldap,dc=test';
    $upn = 'cn=svc-bind,dc=vs-ldap,dc=test';
    $stmt->bind_param('ssss', $base, $upn, $cipher, $ca);
    $stmt->execute();
    $inserted = true;
}
echo 'JSON' . json_encode($inserted) . 'JSON';
`, DIRECTORY_LIBS);
}

function removeDirectoryDraft() {
  runPhp(`db()->query('DELETE FROM deploy_ad_config WHERE id = 1'); echo 'OK';`, DIRECTORY_LIBS);
}

async function openHelp(page, fragment = '') {
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.goto(`help.php${fragment}`);
  await expect(page.locator('[data-tab-list]')).toBeVisible();
}

test('search finds a cause code literally, opens its tab and marks the hit', async ({ page }) => {
  await openHelp(page);
  const input = page.getByRole('searchbox', { name: 'Search help' });
  await expect(input).toBeVisible();
  await input.fill('package_version_not_higher');

  const results = page.locator('[data-help-search-results]');
  await expect(results).toBeVisible();
  await expect(page.locator('[data-help-search-status]')).toHaveText(/\d+ match/);
  // Grouped by tab, with the tab's label.
  await expect(results.locator('h2.help-search-tab').first()).toContainText('System status and logs');
  const hit = results.locator('a[data-help-hit]').first();
  await expect(hit.locator('mark').first()).toHaveText(/package_version_not_higher/i);

  await hit.click();
  await expect(page.locator('#tab-system-status')).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#panel-system-status')).toBeVisible();
  const mark = page.locator('#panel-system-status mark.help-hit');
  await expect(mark).toHaveCount(1);
  await expect(mark).toHaveText(/package_version_not_higher/i);
  await expect(mark).toBeInViewport();

  // Escape empties the search and takes the mark away.
  await input.focus();
  await input.press('Escape');
  await expect(results).toBeHidden();
  await expect(page.locator('mark.help-hit')).toHaveCount(0);
});

test('a message text is found as it stands and a miss says so', async ({ page }) => {
  await openHelp(page);
  const input = page.getByRole('searchbox', { name: 'Search help' });
  const phrase = await page.locator('#panel-missions section.panel p').first().evaluate((p) => p.textContent.replace(/\s+/g, ' ').trim().split(' ').slice(0, 6).join(' '));
  await input.fill(phrase);
  const first = page.locator('[data-help-search-results] a[data-help-hit]').first();
  await expect(first.locator('mark').first()).toHaveText(phrase, { ignoreCase: true });

  await input.fill('zzqx-no-such-text');
  await expect(page.locator('[data-help-search-status]')).toHaveText('No matches for "zzqx-no-such-text".');
  await expect(page.locator('[data-help-search-results]')).toBeHidden();
});

test('a glossary synonym finds the portal word', async ({ page }) => {
  // German, where the glossary word differs from the one people type; the
  // session language is reset at the end so no later spec renders German.
  try {
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.goto('help.php?lang=de');
    const input = page.getByRole('searchbox', { name: 'Hilfe durchsuchen' });
    await input.fill('Job');
    const marks = page.locator('[data-help-search-results] mark');
    await expect(marks.filter({ hasText: /^Auftrag$/i }).first()).toBeVisible();
  } finally {
    await page.goto('dashboard.php?lang=auto');
  }
});

test('the browser find reaches a hidden tab where the engine supports it', async ({ page }, testInfo) => {
  await openHelp(page);
  const support = await page.evaluate(() => ({
    beforematch: 'onbeforematch' in document.body,
    hidden: document.querySelector('#panel-system-status').getAttribute('hidden'),
  }));
  testInfo.annotations.push({ type: 'until-found', description: JSON.stringify(support) });
  // The measurement per engine goes to the run log as well.
  console.log(`until-found ${testInfo.project.name} ${JSON.stringify(support)}`);
  if (!support.beforematch) {
    // The engine lacks it: the inactive tab stays plainly hidden, as before AU8.
    expect(support.hidden).toBe('');
    return;
  }
  expect(support.hidden).toBe('until-found');
  // An inactive tab keeps no height of its own and no gap: the visible tab
  // starts right below the tab row.
  const gap = await page.evaluate(() => {
    const list = document.querySelector('[data-tab-list]').getBoundingClientRect();
    const panel = document.querySelector('#panel-overview').getBoundingClientRect();
    return Math.round(panel.top - list.bottom);
  });
  expect(gap).toBeLessThan(40);

  // The same event the browser fires before it reveals a find hit.
  await page.locator('#panel-system-status').dispatchEvent('beforematch');
  await expect(page.locator('#tab-system-status')).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#panel-system-status')).toBeVisible();
  await expect(page.locator('#panel-overview')).toHaveAttribute('hidden', 'until-found');

  // The engine's own path: a fragment jump to an element inside a hidden tab
  // makes the browser reveal it and fire beforematch itself, as its find does.
  // Chromium supports it fully and must; Firefox and WebKit are recorded
  // (MDN BCD lists them as partial).
  const engineFired = await page.evaluate(async () => {
    const panel = document.querySelector('#panel-stack');
    if (panel.getAttribute('hidden') !== 'until-found') {
      return 'panel-not-until-found';
    }
    let fired = false;
    panel.addEventListener('beforematch', () => { fired = true; }, { once: true });
    window.location.hash = 'help-stack--q4';
    await new Promise((resolve) => setTimeout(resolve, 400));
    return fired;
  });
  console.log(`until-found ${testInfo.project.name} engine-beforematch=${engineFired}`);
  testInfo.annotations.push({ type: 'until-found-engine', description: String(engineFired) });
  if (testInfo.project.name === 'chromium') {
    expect(engineFired).toBe(true);
  }
  // Either way the jump lands: core.js selects the tab on the hash change.
  await expect(page.locator('#tab-stack')).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#help-stack--q4')).toHaveAttribute('open', '');
});

test('every subheading and FAQ question carries a jump mark, and a jump opens the answer', async ({ page }) => {
  await openHelp(page);
  const missing = await page.evaluate(() => [...document.querySelectorAll('[data-tab-panel] .help-panel-body h3, [data-tab-panel] .help-panel-body details')]
    .filter((element) => !/^help-[a-z0-9-]+$/.test(element.id))
    .map((element) => element.textContent.trim().slice(0, 60)));
  expect(missing).toEqual([]);
  const duplicates = await page.evaluate(() => {
    const ids = [...document.querySelectorAll('[id]')].map((element) => element.id);
    return ids.filter((id, index) => ids.indexOf(id) !== index);
  });
  expect(duplicates).toEqual([]);

  await page.goto('help.php#help-stack--q4');
  await expect(page.locator('#tab-stack')).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#help-stack--q4')).toHaveAttribute('open', '');
  await expect(page.locator('#help-stack--q4 > :not(summary)').first()).toBeVisible();

  await page.goto('help.php#help-missions--status-technical');
  await expect(page.locator('#tab-missions')).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#help-missions--status-technical')).toBeInViewport();
});

test('portal pages jump to their help section', async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.goto('logs.php');
  await page.getByRole('link', { name: 'Help with reading the log texts' }).click();
  await expect(page).toHaveURL(/help\.php#help-log-texts$/);
  await expect(page.locator('#tab-system-status')).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#help-log-texts')).toBeInViewport();

  const seeded = seedDirectoryDraft();
  try {
    await page.goto('system_status.php');
    for (const [name, id] of [
      ['Help with host and backup', 'help-status-host'],
      ['Help with the AD status', 'help-status-directory'],
      ['Help with the ESXi inventory', 'help-status-esxi'],
      ['Help with the deploy service', 'help-status-deploy'],
    ]) {
      const link = page.getByRole('link', { name }).first();
      await expect(link, name).toHaveAttribute('href', `help.php#${id}`);
    }
  } finally {
    if (seeded) {
      removeDirectoryDraft();
    }
  }
  await page.getByRole('link', { name: 'Help with host and backup' }).first().click();
  await expect(page.locator('#help-status-host')).toBeInViewport();

  await page.goto('package_reports.php');
  await page.getByRole('link', { name: 'Help with reading package reports' }).click();
  await expect(page.locator('#tab-packages')).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#help-package-reports')).toBeInViewport();
});

test('tab row and contents stay in view and the contents mark the current section', async ({ page }) => {
  await openHelp(page, '#help-status-esxi');
  await expect(page.locator('#help-status-esxi')).toBeInViewport();
  const layout = await page.evaluate(() => {
    const topbar = document.querySelector('.topbar').getBoundingClientRect();
    const tabs = document.querySelector('[data-tab-list]').getBoundingClientRect();
    const toc = document.querySelector('#panel-system-status [data-help-toc]').getBoundingClientRect();
    const body = document.querySelector('#panel-system-status .help-panel-body').getBoundingClientRect();
    const target = document.querySelector('#help-status-esxi').getBoundingClientRect();
    return {
      tabsBelowTopbar: Math.round(tabs.top - topbar.bottom),
      tocInView: toc.top >= tabs.bottom - 1 && toc.top < window.innerHeight,
      tocBesideText: toc.left >= body.right,
      targetBelowTabs: target.top >= tabs.bottom - 1,
      overflow: document.documentElement.scrollWidth - window.innerWidth,
    };
  });
  expect(Math.abs(layout.tabsBelowTopbar)).toBeLessThanOrEqual(2);
  expect(layout.tocInView).toBe(true);
  expect(layout.tocBesideText).toBe(true);
  expect(layout.targetBelowTabs).toBe(true);
  expect(layout.overflow).toBeLessThanOrEqual(0);
  const current = page.locator('#panel-system-status [data-help-toc] a[aria-current="location"]');
  await expect(current).toHaveCount(1);
  await expect(current).toHaveAttribute('href', /#help-status-esxi$/);

  // Back to the top of the tab.
  await page.locator('#panel-system-status [data-help-toc]').getByRole('link', { name: 'Back to top' }).click();
  await expect(page.locator('[data-tab-list]')).toBeInViewport();
  await expect(page.locator('#tab-system-status')).toHaveAttribute('aria-selected', 'true');
});

test('warnings stand in boxes, commands and paths are code with a copy button', async ({ page }) => {
  await openHelp(page, '#panel-stack');
  await expect(page.locator('#panel-missions .help-note[role="note"]')).toHaveCount(2);
  await expect(page.locator('#panel-stack .help-note[role="note"]')).toHaveCount(1);

  const command = page.locator('#panel-stack .copy-control').filter({ has: page.locator('code', { hasText: /^sudo sh scripts\/backup\.sh$/ }) }).first();
  await expect(command.locator('.copy-button')).toHaveCount(1);
  // HK2/K6: a document of the project folder is code without a button, a path on
  // the host or in the project keeps its button.
  const documentPath = page.locator('#panel-stack code.help-code', { hasText: /^docs\/operations\/backup\.md$/ }).first();
  await expect(documentPath).toHaveCount(1);
  await expect(page.locator('#panel-stack .copy-control', { has: page.locator('code', { hasText: /^docs\// }) })).toHaveCount(0);
  await expect(page.locator('#panel-stack code.copy-value', { hasText: /^docs\// })).toHaveCount(0);
  const path = page.locator('#panel-stack .copy-control code.copy-value', { hasText: /^Docker\/backups\/$/ }).first();
  await expect(path.locator('xpath=following-sibling::button[contains(@class, "copy-button")]')).toHaveCount(1);
  // The quotes of the catalog sentence went with the code element.
  const quoted = await page.locator('#panel-stack').evaluate((panel) => panel.textContent.includes('„sudo sh') || panel.textContent.includes('"sudo sh'));
  expect(quoted).toBe(false);

  // HK2/K8: the button in a line of text is not taller than the line, code is
  // lightly filled and reads at 4.5:1 or better in both themes.
  await path.scrollIntoViewIfNeeded();
  for (const theme of ['light', 'dark']) {
    await page.evaluate((value) => { document.documentElement.dataset.theme = value; }, theme);
    const measured = await page.evaluate(() => {
      const button = [...document.querySelectorAll('#panel-stack .copy-control .copy-button')].find((el) => el.offsetParent !== null);
      const paragraph = button.closest('p, li');
      const lineHeight = parseFloat(getComputedStyle(paragraph).lineHeight);
      const channels = (color) => color.match(/[\d.]+/g).map(Number);
      const luminance = ([r, g, b]) => {
        const lin = (c) => { const s = c / 255; return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4; };
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
      };
      const ratio = (a, b) => { const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x); return (hi + 0.05) / (lo + 0.05); };
      const codes = [...document.querySelectorAll('#panel-stack code')].filter((el) => el.offsetParent !== null);
      const fills = codes.map((el) => {
        const style = getComputedStyle(el);
        return { fill: style.backgroundColor, ratio: ratio(channels(style.color), channels(style.backgroundColor)) };
      });
      return { button: button.getBoundingClientRect().height, lineHeight, fills };
    });
    expect(measured.button, theme + ': button height').toBeLessThanOrEqual(measured.lineHeight);
    expect(measured.fills.length).toBeGreaterThan(0);
    for (const fill of measured.fills) {
      expect(fill.fill, theme + ': code is filled').not.toBe('rgba(0, 0, 0, 0)');
      expect(fill.ratio, theme + ': code contrast').toBeGreaterThanOrEqual(4.5);
    }
  }
  await page.evaluate(() => { delete document.documentElement.dataset.theme; });
});

test('print shows only the help text of the open tab', async ({ page }) => {
  await openHelp(page, '#panel-stack');
  await expect(page.locator('#panel-stack [data-help-print]')).toBeVisible();
  await page.emulateMedia({ media: 'print' });
  for (const selector of ['.sidebar', '.topbar', '[data-help-search]', '[data-tab-list]', '#panel-stack [data-help-toc]', '#panel-stack .copy-button']) {
    await expect(page.locator(selector).first(), selector).toBeHidden();
  }
  await expect(page.locator('#panel-stack .help-panel-body')).toBeVisible();
  await expect(page.locator('#panel-overview')).toBeHidden();
  await page.emulateMedia({ media: 'screen' });
});

test('without script every tab is shown and the search stays hidden', async ({ browser }, testInfo) => {
  const context = await browser.newContext({
    baseURL: testInfo.project.use.baseURL,
    storageState: ROLES.admin.storageState,
    javaScriptEnabled: false,
  });
  const page = await context.newPage();
  try {
    await page.goto('help.php');
    await expect(page.locator('[data-help-search]')).toBeHidden();
    await expect(page.locator('#panel-stack')).toBeVisible();
    await expect(page.locator('#panel-overview [data-help-toc]')).toBeVisible();
  } finally {
    await context.close();
  }
});
