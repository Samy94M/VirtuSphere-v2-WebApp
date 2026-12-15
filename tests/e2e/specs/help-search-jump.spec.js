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
  await expect(page.locator('#panel-stack .help-note[role="note"]')).toHaveCount(2);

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

// --- HL2: search with the keyboard (H5), a limit per tab (H6), umlauts and the
// "/" key (H10), tables (H3) and the head line (H7) in print. Texts are fixed
// per language, so each case sets its language (the session of a role may
// carry the language of another spec) and resets it.

async function withLanguage(page, lang, body) {
  try {
    await page.goto(`dashboard.php?lang=${lang}`);
    await body();
  } finally {
    await page.emulateMedia({ media: 'screen' });
    await page.goto('dashboard.php?lang=auto');
  }
}

const SEARCH_LABEL = { en: 'Search help', de: 'Hilfe durchsuchen' };
// The limit per tab the package sets (H6).
const PER_TAB = 10;
// A4 portrait minus the browser's 10 mm print margin on each side, at 96 dpi:
// the width of the printed text block (no @page rule in the help).
const PRINT_WIDTH = Math.round(((210 - 20) / 25.4) * 96);

function hitLinks(page) {
  return page.locator('[data-help-search-results] a[data-help-hit]');
}

test('H5: Enter in the search field opens the first hit', async ({ page }) => {
  await withLanguage(page, 'en', async () => {
    await openHelp(page);
    const input = page.getByRole('searchbox', { name: SEARCH_LABEL.en });
    await input.fill('package_version_not_higher');
    // No wait for the list: Enter searches at once.
    await input.press('Enter');
    await expect(page.locator('#tab-system-status')).toHaveAttribute('aria-selected', 'true');
    const mark = page.locator('#panel-system-status mark.help-hit');
    await expect(mark).toHaveCount(1);
    await expect(mark).toHaveText(/package_version_not_higher/i);
    await expect(mark).toBeInViewport();
  });
});

test('H5: the arrow keys walk the list, up from the first hit and Escape return to the field', async ({ page }) => {
  await withLanguage(page, 'en', async () => {
    await openHelp(page);
    const input = page.getByRole('searchbox', { name: SEARCH_LABEL.en });
    await input.fill('backup');
    const links = hitLinks(page);
    await expect.poll(() => links.count()).toBeGreaterThan(1);

    await input.press('ArrowDown');
    await expect(links.nth(0)).toBeFocused();
    await page.keyboard.press('ArrowDown');
    await expect(links.nth(1)).toBeFocused();
    await page.keyboard.press('ArrowUp');
    await expect(links.nth(0)).toBeFocused();
    await page.keyboard.press('ArrowUp');
    await expect(input).toBeFocused();

    await input.press('ArrowDown');
    await expect(links.nth(0)).toBeFocused();
    await page.keyboard.press('Escape');
    await expect(input).toBeFocused();
    await expect(input).toHaveValue('backup');
    await expect(page.locator('[data-help-search-results]')).toBeVisible();
  });
});

test('H5: an open hit offers the way back to the list and the next hit, and they leave with the mark', async ({ page }) => {
  await withLanguage(page, 'en', async () => {
    await openHelp(page);
    const input = page.getByRole('searchbox', { name: SEARCH_LABEL.en });
    await input.fill('backup');
    const links = hitLinks(page);
    await expect.poll(() => links.count()).toBeGreaterThan(1);
    await links.nth(0).click();

    const nav = page.locator('[data-help-hit-nav]');
    await expect(nav).toHaveCount(1);
    const next = nav.getByRole('button', { name: 'Next match' });
    const back = nav.getByRole('button', { name: 'Back to the matches' });
    await expect(next).toBeVisible();
    await expect(back).toBeVisible();
    // The focus moves to "Next match", which carries the matched block as its
    // description, so a screen reader still hears the hit.
    await expect(next).toBeFocused();
    await expect(next).toHaveAccessibleDescription(/backup/i);
    await expect.poll(() => next.evaluate((button) => {
      const block = document.getElementById(button.getAttribute('aria-describedby'));
      return !!block && block.classList.contains('help-hit-block') && !!block.querySelector('mark.help-hit');
    })).toBe(true);

    // No further fixed row: neither the controls nor anything around them is
    // fixed or sticky, and each control is a target of at least 24 px.
    const shape = await nav.evaluate((element) => {
      let node = element;
      let fixed = false;
      while (node && node !== document.body) {
        if (['fixed', 'sticky'].includes(getComputedStyle(node).position)) {
          fixed = true;
        }
        node = node.parentElement;
      }
      const sizes = [...element.querySelectorAll('button')].map((button) => {
        const rect = button.getBoundingClientRect();
        return Math.min(rect.width, rect.height);
      });
      return { fixed, smallest: Math.min(...sizes) };
    });
    expect(shape.fixed).toBe(false);
    expect(shape.smallest).toBeGreaterThanOrEqual(24);

    const firstBlock = await page.locator('.help-hit-block').evaluate((block) => block.textContent);
    await next.click();
    await expect.poll(() => page.locator('.help-hit-block').evaluate((block) => block.textContent)).not.toBe(firstBlock);
    await expect(page.locator('mark.help-hit')).toHaveCount(1);
    await expect(page.locator('mark.help-hit')).toBeInViewport();
    await expect(nav).toHaveCount(1);

    await page.locator('[data-help-hit-nav]').getByRole('button', { name: 'Back to the matches' }).click();
    await expect(links.nth(1)).toBeFocused();
    await expect(links.nth(1)).toBeInViewport();

    await input.focus();
    await input.press('Escape');
    await expect(page.locator('[data-help-hit-nav]')).toHaveCount(0);
    await expect(page.locator('mark.help-hit')).toHaveCount(0);
  });
});

// N1 (PL1): a hit link clicked twice before the first jump has marked its
// block leaves one set of controls and one mark, also after "Next match".
async function animationFrames(page, count) {
  await page.evaluate((frames) => new Promise((resolve) => {
    const step = (left) => (left === 0 ? resolve() : window.requestAnimationFrame(() => step(left - 1)));
    step(frames);
  }), count);
}

test('N1: a double click on a hit leaves one mark and one set of controls', async ({ page }) => {
  await withLanguage(page, 'en', async () => {
    await openHelp(page);
    const input = page.getByRole('searchbox', { name: SEARCH_LABEL.en });
    await input.fill('backup');
    const links = hitLinks(page);
    await expect.poll(() => links.count()).toBeGreaterThan(1);
    await links.nth(0).dblclick();

    const nav = page.locator('[data-help-hit-nav]');
    const next = page.getByRole('button', { name: 'Next match' });
    await expect.poll(() => page.evaluate(() => !!document.activeElement && document.activeElement.hasAttribute('data-help-hit-next'))).toBe(true);
    // Every callback a click queued has run once a few frames have passed.
    await animationFrames(page, 4);
    await expect(nav).toHaveCount(1);
    await expect(page.locator('mark.help-hit')).toHaveCount(1);
    await expect(page.locator('mark.help-hit mark.help-hit')).toHaveCount(0);
    await expect(page.locator('.help-hit-block')).toHaveCount(1);
    await expect(next).toBeFocused();

    const firstBlock = await page.locator('.help-hit-block').evaluate((block) => block.textContent);
    await next.click();
    await expect.poll(() => page.locator('.help-hit-block').evaluate((block) => block.textContent)).not.toBe(firstBlock);
    await animationFrames(page, 4);
    await expect(nav).toHaveCount(1);
    await expect(page.locator('mark.help-hit')).toHaveCount(1);
    await expect(page.locator('.help-hit-block')).toHaveCount(1);

    await input.focus();
    await input.press('Escape');
    await expect(nav).toHaveCount(0);
    await expect(page.locator('mark.help-hit')).toHaveCount(0);
  });
});

// N1, second way: the hit's section is already the address (back from it to
// the list), so the first click fires no hashchange and nothing moves before
// both clicks are in.
test('N1: a double click on the hit just left leaves one mark and one set of controls', async ({ page }) => {
  await withLanguage(page, 'en', async () => {
    await openHelp(page);
    const input = page.getByRole('searchbox', { name: SEARCH_LABEL.en });
    await input.fill('backup');
    const links = hitLinks(page);
    await expect.poll(() => links.count()).toBeGreaterThan(1);
    await links.nth(0).click();
    const nav = page.locator('[data-help-hit-nav]');
    await expect(nav).toHaveCount(1);
    await nav.getByRole('button', { name: 'Back to the matches' }).click();
    await expect(links.nth(0)).toBeFocused();

    await links.nth(0).dblclick();
    await expect.poll(() => page.evaluate(() => !!document.activeElement && document.activeElement.hasAttribute('data-help-hit-next'))).toBe(true);
    await animationFrames(page, 4);
    await expect(nav).toHaveCount(1);
    await expect(page.locator('mark.help-hit')).toHaveCount(1);
    await expect(page.locator('mark.help-hit mark.help-hit')).toHaveCount(0);
    await expect(page.locator('.help-hit-block')).toHaveCount(1);

    await input.focus();
    await input.press('Escape');
    await expect(nav).toHaveCount(0);
    await expect(page.locator('mark.help-hit')).toHaveCount(0);
  });
});

test('H6: the limit holds per tab, every tab with a hit is listed with its real count', async ({ page }) => {
  await withLanguage(page, 'en', async () => {
    await openHelp(page);
    const input = page.getByRole('searchbox', { name: SEARCH_LABEL.en });
    const status = page.locator('[data-help-search-status]');
    for (const word of ['vm', 'job']) {
      // Empty first, so the list read below is the one of this word and not
      // the previous one still standing during the input delay.
      await input.fill('');
      await expect(status).toHaveText('');
      await input.fill(word);
      await expect(status).toHaveText(/\d+ match/);
      const seen = await page.evaluate((word) => {
        const island = JSON.parse(document.querySelector('[data-help-i18n]').textContent);
        const variants = [word];
        (island.synonyms || []).forEach((group) => {
          const lower = group.map((entry) => entry.toLowerCase());
          if (lower.includes(word)) {
            lower.forEach((entry) => { if (!variants.includes(entry)) variants.push(entry); });
          }
        });
        // The tabs whose help text holds the word in one block, read from the
        // page (contents column and copy controls are no help text).
        const blocks = 'p, li, td, th, dt, dd, summary, figcaption, h2, h3, h4';
        const tabs = [...document.querySelectorAll('[data-tab-panel]')].filter((panel) => [...panel.querySelectorAll(blocks)]
          .filter((node) => !node.closest('[data-help-toc], [data-help-print-head]') && !node.querySelector(blocks))
          .some((node) => variants.some((variant) => node.textContent.toLowerCase().includes(variant))))
          .map((panel) => document.querySelector(`[data-tab-target="${panel.id}"]`).textContent.trim());
        const order = [...document.querySelectorAll('[data-tab-panel]')].map((panel) => document.querySelector(`[data-tab-target="${panel.id}"]`).textContent.trim());
        const groups = [...document.querySelectorAll('[data-help-search-results] h2.help-search-tab')].map((heading) => {
          const match = heading.textContent.match(/^(.*) \((\d+)\)$/);
          const list = heading.nextElementSibling;
          const after = list.nextElementSibling;
          const button = after && after.matches('[data-help-search-all]') ? after : null;
          return { tab: match[1], count: Number(match[2]), shown: list.querySelectorAll('a[data-help-hit]').length, button: button ? button.textContent : null };
        });
        const total = Number(document.querySelector('[data-help-search-status]').textContent.match(/\d+/)[0]);
        return { tabs, order, groups, total, synonyms: variants.length > 1 };
      }, word);

      expect(seen.tabs.length, word + ': zero-match guard').toBeGreaterThan(0);
      expect([...seen.groups.map((group) => group.tab)].sort(), word + ': every tab with a hit is listed').toEqual([...seen.tabs].sort());
      expect(seen.groups.reduce((sum, group) => sum + group.count, 0), word + ': the counts add up to the total').toBe(seen.total);
      // The order stays: tabs whose hits hold the typed word itself first,
      // then page order. A word without synonyms is in every hit, so its tabs
      // stand in page order.
      if (!seen.synonyms) {
        expect(seen.groups.map((group) => group.tab), word + ': tabs in page order').toEqual(seen.tabs);
      }
      for (const group of seen.groups) {
        expect(group.shown, `${word} ${group.tab}`).toBe(Math.min(group.count, PER_TAB));
        if (group.count > PER_TAB) {
          expect(group.button, `${word} ${group.tab}: the button names the real count`).toBe(`Show all ${group.count} matches in this tab`);
        } else {
          expect(group.button, `${word} ${group.tab}`).toBeNull();
        }
      }
      expect(seen.groups.some((group) => group.count > PER_TAB), word + ': a tab over the limit').toBe(true);

      // The button shows the rest of its tab and moves the focus to the first
      // hit it added.
      const wide = seen.groups.find((group) => group.count > PER_TAB);
      const heading = page.locator('[data-help-search-results] h2.help-search-tab', { hasText: `${wide.tab} (${wide.count})` });
      const list = heading.locator('xpath=following-sibling::ol[1]');
      await page.locator('[data-help-search-results] [data-help-search-all]', { hasText: `Show all ${wide.count} matches` }).click();
      await expect(list.locator('a[data-help-hit]')).toHaveCount(wide.count);
      await expect(list.locator('a[data-help-hit]').nth(PER_TAB)).toBeFocused();
    }
  });
});

test('H10: ae, oe, ue and ss find the umlaut, and the mark covers the whole word', async ({ page }) => {
  await withLanguage(page, 'de', async () => {
    await openHelp(page);
    const input = page.getByRole('searchbox', { name: SEARCH_LABEL.de });
    const status = page.locator('[data-help-search-status]');
    await input.fill('Schlüssel');
    await expect(status).toHaveText(/^\d+ Treffer$/);
    const withUmlaut = await status.textContent();
    // Empty first, so the count and the hits read below are those of
    // "schluessel" and not the list of "Schlüssel" still standing during the
    // input delay; otherwise the late render clears the mark of the click.
    await input.fill('');
    await expect(status).toHaveText('');
    await input.fill('schluessel');
    await expect(status).toHaveText(withUmlaut);

    const marks = page.locator('[data-help-search-results] a[data-help-hit] mark');
    await expect(marks.first()).toHaveText(/^schlüssel$/i);
    const texts = await marks.allTextContents();
    expect(texts.length).toBeGreaterThan(0);
    for (const text of texts) {
      expect(text, 'the mark is the original word, not shifted').toMatch(/^schlüssel$/i);
    }

    await hitLinks(page).first().click();
    await expect(page.locator('mark.help-hit')).toHaveText(/^schlüssel$/i);
  });
});

test('H10: the "/" key reaches the search field from the page, not from a field', async ({ page }) => {
  await withLanguage(page, 'en', async () => {
    await openHelp(page);
    const input = page.getByRole('searchbox', { name: SEARCH_LABEL.en });
    await expect(input).toHaveAttribute('aria-keyshortcuts', '/');

    await page.locator('#panel-overview h2').first().click();
    await page.keyboard.press('/');
    await expect(input).toBeFocused();
    await expect(input).toHaveValue('');

    // Inside the field the key is a character.
    await page.keyboard.type('a/b');
    await expect(input).toHaveValue('a/b');
    await input.fill('');
  });
});

for (const lang of ['en', 'de']) {
  test(`H3 ${lang}: no help table reaches past the printed page, and codes break only at _ or -`, async ({ page }) => {
    await withLanguage(page, lang, async () => {
      await page.setViewportSize({ width: PRINT_WIDTH, height: 1000 });
      await page.goto('help.php');
      const panels = await page.locator('[data-tab-panel]').evaluateAll((nodes) => nodes.map((node) => node.id));
      await page.emulateMedia({ media: 'print' });
      let tables = 0;
      let causeCells = 0;
      for (const id of panels) {
        await page.goto(`help.php#${id}`);
        await expect(page.locator(`#${id}`)).toBeVisible();
        const found = await page.locator(`#${id}`).evaluate((panel) => {
          const limit = document.documentElement.clientWidth;
          const problems = [];
          const list = [...panel.querySelectorAll('table')];
          let codes = 0;
          list.forEach((table, index) => {
            const right = table.getBoundingClientRect().right;
            if (right > limit + 0.5) {
              problems.push(`table ${index} ends at ${Math.round(right)} px, page ${limit} px`);
            }
            const wrap = table.closest('.table-wrap');
            if (wrap && wrap.scrollWidth > wrap.clientWidth + 1) {
              problems.push(`table ${index} is clipped by its wrap by ${wrap.scrollWidth - wrap.clientWidth} px`);
            }
            table.querySelectorAll('td, th').forEach((cell) => {
              if (cell.scrollWidth > cell.clientWidth + 1 || cell.getBoundingClientRect().right > limit + 0.5) {
                problems.push(`table ${index} cell "${cell.textContent.trim().slice(0, 30)}" is cut`);
              }
            });
            // A line break inside a code: the character after it starts a new
            // line; the one before it must be "_" or "-".
            table.querySelectorAll('code').forEach((code) => {
              codes++;
              const node = code.firstChild;
              if (!node || node.nodeType !== Node.TEXT_NODE) {
                return;
              }
              const text = node.nodeValue;
              let lastTop = null;
              for (let i = 0; i < text.length; i++) {
                const range = document.createRange();
                range.setStart(node, i);
                range.setEnd(node, i + 1);
                const rect = range.getClientRects()[0];
                if (!rect) {
                  continue;
                }
                if (lastTop !== null && rect.top > lastTop + 2 && !/[_-]/.test(text[i - 1])) {
                  problems.push(`code "${text}" breaks inside a word: "${text.slice(0, i)} / ${text.slice(i)}"`);
                }
                lastTop = rect.top;
              }
            });
          });
          return { tables: list.length, codes, problems };
        });
        expect(found.problems, `${lang} ${id}`).toEqual([]);
        tables += found.tables;
        if (id === 'panel-system-status') {
          causeCells = found.codes;
        }
      }
      expect(tables, 'zero-match guard: the help has tables').toBeGreaterThan(0);
      expect(causeCells, 'zero-match guard: the cause table of the ESXi inventory was measured').toBeGreaterThan(0);
    });
  });
}

for (const lang of ['en', 'de']) {
  test(`H7 ${lang}: a printed tab begins with the head line of help, tab, date and version`, async ({ page }) => {
    const release = phpJson("echo 'JSON' . json_encode(portal_release()) . 'JSON';", ['lib/release_version.php']);
    await withLanguage(page, lang, async () => {
      await openHelp(page, '#panel-users');
      const head = page.locator('#panel-users [data-help-print-head]');
      await expect(head).toHaveCount(1);
      // On screen it takes no room and is not read.
      await expect(head).toBeHidden();
      await expect(head).toHaveAttribute('aria-hidden', 'true');

      await page.emulateMedia({ media: 'print' });
      await expect(head).toBeVisible();
      await expect(page.locator('[data-help-print-head]:visible')).toHaveCount(1);
      await expect(head.locator('[data-help-print-title]')).toHaveText(lang === 'de' ? 'VirtuSphere Hilfe' : 'VirtuSphere Help');
      await expect(head.locator('[data-help-print-tab]')).toHaveText((await page.locator('#tab-users').textContent()).trim());
      await expect(head.locator('[data-help-print-date]')).toHaveText(lang === 'de' ? /^\d{2}\.\d{2}\.\d{4} \d{2}:\d{2}:\d{2}$/ : /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/);
      if (release !== null) {
        await expect(head.locator('[data-help-print-version]')).toHaveText(`Version ${release}`);
      } else {
        await expect(head.locator('[data-help-print-version]')).not.toHaveText('');
      }
      const above = await page.locator('#panel-users').evaluate((panel) => {
        const box = panel.querySelector('[data-help-print-head]').getBoundingClientRect();
        const first = panel.querySelector('.help-panel-body h2, .help-panel-body p, section h2');
        return box.bottom <= first.getBoundingClientRect().top + 1;
      });
      expect(above, 'the head stands above the text').toBe(true);
    });
  });
}
