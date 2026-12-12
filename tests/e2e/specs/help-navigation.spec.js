// HL1: the navigation of the help page. A tab picked from deep inside another
// one opens at its start (H1); the contents column keeps the entry being read,
// "Back to top" and the print button in view and scrolls only itself (H2); the
// tab row is one line that scrolls sideways and is not fixed in a low window
// (H4); an address whose section this reader cannot open says so (H8); a skip
// link passes the contents (H9); the current entry carries a mark at its edge
// that moves nothing (H12); long badges wrap on a phone (H11).
// Runs in Chromium (e2e-portal) and in Firefox and WebKit (e2e-browser-matrix).

const { test, expect } = require('../lib/test');
const { ROLES } = require('../lib/auth');

test.use({ storageState: ROLES.admin.storageState });

const WIDE = { width: 1920, height: 1080 };
const LAPTOP = { width: 1366, height: 768 };
const SMALL = { width: 1024, height: 768 };
const LOW = { width: 960, height: 540 };
const PHONE = { width: 375, height: 812 };

const MISSING_EN = 'The linked section does not exist or is not visible for your role.';
const MISSING_DE = 'Der verlinkte Abschnitt ist nicht vorhanden oder für Ihre Rolle nicht sichtbar.';

// The bottom edge of what stays fixed at the top: the topbar and the tab row
// where they are sticky.
function fixedRows(page) {
  return page.evaluate(() => {
    const topbar = document.querySelector('.topbar');
    const list = document.querySelector('[data-help-page] [data-tab-list]');
    const isSticky = (element) => getComputedStyle(element).position === 'sticky';
    const bottom = Math.max(isSticky(topbar) ? topbar.getBoundingClientRect().bottom : 0, isSticky(list) ? list.getBoundingClientRect().bottom : 0);
    const tops = new Set([...list.querySelectorAll('[role=tab]')].map((tab) => Math.round(tab.getBoundingClientRect().top)));
    return {
      bottom,
      share: (100 * bottom) / window.innerHeight,
      listSticky: isSticky(list),
      tabLines: tops.size,
      pageOverflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
    };
  });
}

// Where a panel starts relative to the fixed rows (0 = directly below them).
async function panelStart(page, panelId) {
  const rows = await fixedRows(page);
  const top = await page.locator('#' + panelId).evaluate((panel) => panel.getBoundingClientRect().top);
  return top - rows.bottom;
}

async function scrollToEnd(page) {
  await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
  await expect.poll(() => page.evaluate(() => window.scrollY)).toBeGreaterThan(0);
}

async function withLanguage(page, lang, body) {
  try {
    await page.goto(`dashboard.php?lang=${lang}`);
    await body();
  } finally {
    await page.goto('dashboard.php?lang=auto');
  }
}

// H1 per size where the tab row is fixed: a test of its own each, so a slow
// engine stays within the test timeout.
for (const size of [WIDE, LAPTOP, SMALL]) {
  const at = `${size.width}x${size.height}`;
  test(`H1 ${at}: a tab picked from deep inside another opens at its start and keeps the focus`, async ({ page }) => {
    await page.setViewportSize(size);
    await page.goto('help.php#panel-missions');
    await expect(page.locator('#tab-missions')).toHaveAttribute('aria-selected', 'true');
    expect((await fixedRows(page)).listSticky, at + ': the tab row is fixed').toBe(true);

    // Click from deep inside the long missions tab.
    await scrollToEnd(page);
    await page.locator('#tab-packages').click();
    await expect(page.locator('#tab-packages')).toHaveAttribute('aria-selected', 'true');
    const clicked = await panelStart(page, 'panel-packages');
    expect(clicked, at + ': click, start not under the fixed rows').toBeGreaterThanOrEqual(-1);
    expect(clicked, at + ': click, start directly below the fixed rows').toBeLessThanOrEqual(24);
    await expect(page).toHaveURL(/#panel-packages$/);

    // The arrow key from deep inside: the start shows and the focus stays on the tab.
    await page.locator('#tab-packages').focus();
    await scrollToEnd(page);
    await page.keyboard.press('ArrowRight');
    await expect(page.locator('#tab-deploy')).toHaveAttribute('aria-selected', 'true');
    await expect(page.locator('#tab-deploy')).toBeFocused();
    const arrowed = await panelStart(page, 'panel-deploy');
    expect(arrowed, at + ': key, start not under the fixed rows').toBeGreaterThanOrEqual(-1);
    expect(arrowed, at + ': key, start directly below the fixed rows').toBeLessThanOrEqual(24);

    // Above the tab row nothing moves.
    await page.evaluate(() => window.scrollTo(0, 0));
    await page.locator('#tab-stack').click();
    await expect(page.locator('#tab-stack')).toHaveAttribute('aria-selected', 'true');
    expect(await page.evaluate(() => window.scrollY), at + ': page above the row stays').toBe(0);
  });
}

test('H1 960x540: the tab row is not fixed, a tab picked with the row in view moves nothing', async ({ page }) => {
  await page.setViewportSize(LOW);
  await page.goto('help.php#panel-missions');
  expect((await fixedRows(page)).listSticky).toBe(false);
  // Picking a tab needs the row in view; the tab then follows directly below it.
  await scrollToEnd(page);
  await page.locator('#tab-packages').scrollIntoViewIfNeeded();
  const before = await page.evaluate(() => window.scrollY);
  await page.locator('#tab-packages').click();
  await expect(page.locator('#tab-packages')).toHaveAttribute('aria-selected', 'true');
  expect(await page.evaluate(() => window.scrollY)).toBe(before);
});

test('H1: jumps, back and forward and a reload behave as before', async ({ page }) => {
  await page.setViewportSize(LAPTOP);
  await page.goto('help.php#panel-missions');
  await page.evaluate(() => { window.location.hash = 'help-status-esxi'; });
  await expect(page.locator('#tab-system-status')).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#help-status-esxi')).toBeInViewport();
  await page.goBack();
  await expect(page.locator('#tab-missions')).toHaveAttribute('aria-selected', 'true');
  await page.goForward();
  await expect(page.locator('#tab-system-status')).toHaveAttribute('aria-selected', 'true');
  await page.reload();
  await expect(page.locator('#tab-system-status')).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#help-status-esxi')).toBeInViewport();
  const rows = await fixedRows(page);
  // The mark sits on the section or on its heading.
  const heading = await page.locator('#help-status-esxi').evaluate((target) => (target.tagName === 'SECTION' ? target.querySelector('h2') : target).getBoundingClientRect().top);
  expect(heading).toBeGreaterThanOrEqual(rows.bottom - 1);
});

// The tab with the longest contents list.
async function longestContents(page) {
  return page.evaluate(() => [...document.querySelectorAll('[data-tab-panel]')]
    .map((panel) => ({ id: panel.id, count: panel.querySelectorAll('[data-help-toc] a[href*="#help-"]').length }))
    .sort((a, b) => b.count - a.count)[0].id);
}

// The contents column on a wide screen: it scrolls in itself, its head (skip
// link, heading, actions) stays at its top, the list scrolls under the head.
function contentsState(page, panelId) {
  return page.evaluate((panelId) => {
    const toc = document.querySelector('#' + panelId + ' [data-help-toc]');
    const list = toc.querySelector(':scope > ol');
    const head = toc.querySelector('.help-toc-head');
    const tocBox = toc.getBoundingClientRect();
    const headBox = head.getBoundingClientRect();
    const visible = (element) => {
      const box = element.getBoundingClientRect();
      return box.height > 0 && box.top >= Math.max(0, tocBox.top) - 1 && box.bottom <= Math.min(window.innerHeight, tocBox.bottom) + 1;
    };
    const current = list.querySelector('a[aria-current="location"]');
    const currentBox = current ? current.getBoundingClientRect() : null;
    const actions = toc.querySelector('.help-toc-actions');
    return {
      scrollY: window.scrollY,
      columnScrolls: toc.scrollHeight > toc.clientHeight + 1 && /auto|scroll/.test(getComputedStyle(toc).overflowY),
      columnScrollTop: toc.scrollTop,
      current: current ? current.getAttribute('href').split('#')[1] : null,
      // In view: below the head, inside the column, inside the window.
      currentVisible: !!currentBox && currentBox.top >= headBox.bottom - 1 && currentBox.bottom <= tocBox.bottom + 1 && currentBox.bottom <= window.innerHeight,
      topVisible: visible(toc.querySelector('.help-toc-actions a')),
      printVisible: visible(toc.querySelector('[data-help-print]')),
      actionsAboveList: head.contains(actions) && actions.getBoundingClientRect().bottom <= headBox.bottom + 1,
      // The last entry is reachable: scrolling the column to its end shows it.
      lastReachable: (() => {
        const before = toc.scrollTop;
        toc.scrollTop = toc.scrollHeight;
        const links = list.querySelectorAll('a');
        const last = links[links.length - 1].getBoundingClientRect();
        const reachable = last.top >= headBox.bottom - 1 && last.bottom <= tocBox.bottom + 1;
        toc.scrollTop = before;
        return reachable;
      })(),
    };
  }, panelId);
}

test('H2: the contents column keeps the current entry and its actions in view and scrolls only itself', async ({ page }) => {
  for (const size of [WIDE, LAPTOP]) {
    const at = `${size.width}x${size.height}`;
    await page.setViewportSize(size);
    await page.goto('help.php');
    const panelId = await longestContents(page);
    await page.locator('#tab-' + panelId.replace(/^panel-/, '')).click();
    const ids = await page.locator('#' + panelId + ' [data-help-toc] > ol a[href*="#help-"]').evaluateAll((links) => links.map((link) => link.getAttribute('href').split('#')[1]));
    expect(ids.length).toBeGreaterThan(10);

    // The reader scrolls the page to sections further and further down.
    const seen = new Set();
    for (const id of [ids[Math.floor(ids.length / 2)], ids[Math.floor((ids.length * 3) / 4)], ids[ids.length - 1]]) {
      const y = await page.evaluate((id) => {
        const topbar = document.querySelector('.topbar').getBoundingClientRect().bottom;
        const list = document.querySelector('[data-help-page] [data-tab-list]').getBoundingClientRect().bottom;
        const target = document.getElementById(id).getBoundingClientRect().top;
        window.scrollTo(0, Math.round(window.scrollY + target - Math.max(topbar, list) - 12));
        return Math.round(window.scrollY);
      }, id);
      // The spy runs in the next animation frame; two frames later it is done.
      await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      const state = await contentsState(page, panelId);
      seen.add(state.current);
      expect(Math.round(state.scrollY), at + ': the page did not move').toBe(y);
      expect(state.currentVisible, at + ': current entry in view (' + state.current + ')').toBe(true);
      expect(state.topVisible, at + ': back to top in view').toBe(true);
      expect(state.printVisible, at + ': print in view').toBe(true);
      expect(state.actionsAboveList, at + ': actions above the list').toBe(true);
      expect(state.lastReachable, at + ': the last entry can be scrolled into view').toBe(true);
    }
    expect(seen.size, at + ': the current entry moved with the reader').toBeGreaterThan(1);
    const end = await contentsState(page, panelId);
    if (size === LAPTOP) {
      // At 1366 x 768 this list is taller than the column.
      expect(end.columnScrolls, at + ': the column scrolls in itself').toBe(true);
      expect(end.columnScrollTop, at + ': the column followed the reader').toBeGreaterThan(0);
    }
  }

  // With reduced motion the list follows as well (it never animates).
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.setViewportSize(LAPTOP);
  await page.goto('help.php#help-status-esxi');
  // The spy runs in an animation frame after the browser's jump; the load
  // event can come first (WebKit), so wait for its result instead of reading
  // at once. A column that never follows still fails here.
  await expect.poll(async () => (await contentsState(page, 'panel-system-status')).currentVisible, {
    message: 'reduced motion: current entry in view after a jump on load',
  }).toBe(true);
  await page.emulateMedia({ reducedMotion: null });

  // Narrow: the contents stay above the text, unchanged, the actions after the list.
  await page.setViewportSize(SMALL);
  await page.goto('help.php#panel-system-status');
  const narrow = await page.evaluate(() => {
    const toc = document.querySelector('#panel-system-status [data-help-toc]');
    const list = toc.querySelector(':scope > ol');
    const body = document.querySelector('#panel-system-status .help-panel-body');
    return {
      tocPosition: getComputedStyle(toc).position,
      listScrolls: toc.scrollHeight > toc.clientHeight + 1 || list.scrollHeight > list.clientHeight + 1,
      actionsBelowList: toc.querySelector('.help-toc-actions').getBoundingClientRect().top >= list.getBoundingClientRect().bottom - 1,
      tocAboveText: toc.getBoundingClientRect().bottom <= body.getBoundingClientRect().top + 1,
    };
  });
  expect(narrow).toEqual({ tocPosition: 'static', listScrolls: false, actionsBelowList: true, tocAboveText: true });
});

// H4 per language and size, a test of its own each. Targets of the package;
// 1920 x 1080 no worse than before HL1 (12.2 %, one line already there).
for (const lang of ['en', 'de']) {
  for (const [size, limit] of [[WIDE, 12.2], [LAPTOP, 18], [SMALL, 18], [LOW, 15]]) {
    const at = `${lang} ${size.width}x${size.height}`;
    test(`H4 ${at}: the tab row is one line that scrolls sideways, fixed only from 700 px height`, async ({ page }) => {
      await withLanguage(page, lang, async () => {
        await page.setViewportSize(size);
        await page.goto('help.php#help-deploy-service');
        await expect(page.locator('#tab-deploy')).toHaveAttribute('aria-selected', 'true');
        // A jump still lands below the fixed rows.
        const landed = await page.locator('#help-deploy-service h2').evaluate((element) => element.getBoundingClientRect().top);
        const rows = await fixedRows(page);
        expect(landed, at + ': jump target below the fixed rows').toBeGreaterThanOrEqual(rows.bottom - 1);
        expect(rows.tabLines, at + ': one line of tabs').toBe(1);
        expect(rows.share, at + ': share of the fixed rows').toBeLessThanOrEqual(limit);
        expect(rows.listSticky, at + ': row fixed only from 700 px height').toBe(size.height >= 700);
        expect(rows.pageOverflow, at + ': the page never scrolls sideways').toBeLessThanOrEqual(0);

        // The arrow keys work as before and the chosen tab is always in view.
        await page.locator('#tab-deploy').focus();
        for (const [key, id] of [['End', 'tab-stack'], ['Home', 'tab-overview'], ['ArrowLeft', 'tab-stack'], ['ArrowRight', 'tab-overview']]) {
          await page.keyboard.press(key);
          await expect(page.locator('#' + id), at + ' ' + key).toHaveAttribute('aria-selected', 'true');
          await expect(page.locator('#' + id)).toBeFocused();
          const inRow = await page.locator('#' + id).evaluate((tab) => {
            const row = tab.parentElement.getBoundingClientRect();
            const box = tab.getBoundingClientRect();
            return box.left >= row.left - 1 && box.right <= row.right + 1;
          });
          expect(inRow, at + ' ' + key + ': tab in view').toBe(true);
        }
        expect((await fixedRows(page)).pageOverflow).toBeLessThanOrEqual(0);
      });
    });
  }
}

function missingNotice(page) {
  return page.locator('[data-help-page] [data-help-missing]');
}

test('H8: an address without a section says so in a status, and the next jump or tab takes it away', async ({ page }) => {
  await page.setViewportSize(LAPTOP);
  await page.goto('help.php#help-no-such-section');
  await expect(page.locator('#tab-overview')).toHaveAttribute('aria-selected', 'true');
  await expect(missingNotice(page)).toHaveAttribute('role', 'status');
  await expect(missingNotice(page)).toHaveText(MISSING_EN);
  await expect(missingNotice(page)).toBeVisible();
  await expect(page.locator('[data-help-page] [role="alert"]')).toHaveCount(0);

  // A tab switch takes it away.
  await page.locator('#tab-missions').click();
  await expect(missingNotice(page)).toHaveText('');

  // A jump to a missing section shows it again, the next jump takes it away.
  await page.evaluate(() => { window.location.hash = 'panel-no-such-tab'; });
  await expect(missingNotice(page)).toHaveText(MISSING_EN);
  await expect(missingNotice(page)).toBeInViewport();
  await page.evaluate(() => { window.location.hash = 'help-status-esxi'; });
  await expect(page.locator('#help-status-esxi')).toBeInViewport();
  await expect(missingNotice(page)).toHaveText('');

  // German, one text for both cases.
  await withLanguage(page, 'de', async () => {
    await page.goto('help.php#help-stack--q99');
    await expect(missingNotice(page)).toHaveText(MISSING_DE);
  });
});

test.describe('H8 for a reader without the settings tab', () => {
  test.use({ storageState: ROLES.user.storageState });

  test('a section of a tab this role cannot open gives the same notice', async ({ page }) => {
    // English explicitly: the session of this role may carry the language
    // another spec chose for it.
    await withLanguage(page, 'en', async () => {
      await page.setViewportSize(LAPTOP);
      await page.goto('help.php#help-settings-https');
      await expect(page.locator('#tab-settings')).toHaveCount(0);
      await expect(page.locator('#tab-overview')).toHaveAttribute('aria-selected', 'true');
      await expect(missingNotice(page)).toHaveText(MISSING_EN);
    });
  });
});

test('H8: without script there is no notice', async ({ browser }, testInfo) => {
  const context = await browser.newContext({ baseURL: testInfo.project.use.baseURL, storageState: ROLES.admin.storageState, javaScriptEnabled: false });
  const page = await context.newPage();
  try {
    await page.goto('help.php#help-no-such-section');
    await expect(missingNotice(page)).toHaveText('');
    const box = await missingNotice(page).boundingBox();
    expect(box === null || box.height <= 1, 'the empty status takes no room').toBe(true);
  } finally {
    await context.close();
  }
});

test('H9: a skip link passes the contents and leads into the text of the tab', async ({ page }) => {
  await page.setViewportSize(LAPTOP);
  await page.goto('help.php#panel-deploy');
  const tocLinks = await page.locator('#panel-deploy [data-help-toc] a').count();
  await page.locator('#tab-deploy').focus();
  let presses = 0;
  let stop = 'other';
  let linkFocused = false;
  while (presses < tocLinks + 5) {
    await page.keyboard.press('Tab');
    presses++;
    const at = await page.evaluate(() => {
      const active = document.activeElement;
      let where = 'other';
      if (active.hasAttribute('data-help-toc-skip')) {
        where = 'skip';
      } else if (active.tagName === 'A' && active.closest('[data-help-toc]')) {
        where = 'entry';
      } else if (active.closest('#panel-deploy .help-panel-body')) {
        where = 'text';
      }
      return { where, link: active.tagName === 'A' };
    });
    stop = at.where;
    linkFocused = linkFocused || at.link;
    if (stop !== 'other') {
      break;
    }
  }
  const skipLink = page.locator('#panel-deploy [data-help-toc-skip]');
  // An engine that leaves links out of the Tab order (WebKit, like Safari by
  // default) never stops at an entry of the contents: there is nothing to skip
  // there. The link still works for whoever reaches it (Option+Tab).
  const linksInTabOrder = linkFocused;
  if (linksInTabOrder) {
    expect(stop, 'the skip link comes before every entry').toBe('skip');
  } else {
    console.log(`H9 ${test.info().project.name}: Tab leaves links out, no stop in the contents list`);
    expect(stop).not.toBe('entry');
    await skipLink.focus();
  }
  await expect(skipLink).toHaveText('Skip table of contents');
  const box = await skipLink.boundingBox();
  expect(box.width, 'visible on focus').toBeGreaterThan(20);
  await expect(skipLink).toBeInViewport();
  // It comes before every entry of the contents.
  expect(await skipLink.evaluate((link) => [...link.closest('[data-help-toc]').querySelectorAll('a, button')].indexOf(link))).toBe(0);

  await page.keyboard.press('Enter');
  await expect(page.locator('#panel-deploy .help-panel-body')).toBeFocused();
  await expect(missingNotice(page)).toHaveText('');
  if (linksInTabOrder) {
    await page.keyboard.press('Tab');
    presses++;
    const inText = await page.evaluate(() => !!document.activeElement.closest('#panel-deploy .help-panel-body'));
    expect(inText, 'the next stop is in the text of the tab').toBe(true);
    console.log(`H9 ${test.info().project.name}: ${presses} tab presses and one Enter from the tab row to the text (contents: ${tocLinks} links)`);
    expect(presses).toBeLessThan(tocLinks);
  }

  // Without focus it takes no room.
  await page.locator('#tab-deploy').focus();
  const hidden = await skipLink.evaluate((link) => link.getBoundingClientRect().width);
  expect(hidden).toBeLessThanOrEqual(1);
});

test('H12: the current entry carries a mark at its edge in both themes and nothing moves', async ({ page }) => {
  await page.setViewportSize(LAPTOP);
  await page.goto('help.php#help-status-esxi');
  const current = page.locator('#panel-system-status [data-help-toc] a[aria-current="location"]');
  await expect(current).toHaveCount(1);
  for (const theme of ['light', 'dark']) {
    await page.evaluate((value) => { document.documentElement.dataset.theme = value; }, theme);
    const mark = await page.evaluate(() => {
      const toc = document.querySelector('#panel-system-status [data-help-toc]');
      const now = toc.querySelector('a[aria-current="location"]');
      const other = [...toc.querySelectorAll('a[href*="#help-"]')].find((link) => link !== now);
      // rgb()/rgba() in 0..255, or color(srgb r g b / a) in 0..1, which is how
      // engines report a color-mix() such as the glass card.
      const channels = (color) => {
        const values = color.match(/[\d.]+/g).map(Number);
        if (/^color\(srgb/.test(color)) {
          return [values[0] * 255, values[1] * 255, values[2] * 255].concat(values.length > 3 ? [values[3]] : []);
        }
        return values;
      };
      const luminance = ([r, g, b]) => {
        const lin = (c) => { const s = c / 255; return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4; };
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
      };
      // The ground under the mark: the first opaque background up the tree,
      // translucent ones mixed over it.
      const layers = [];
      for (let node = now; node; node = node.parentElement) {
        const color = channels(getComputedStyle(node).backgroundColor);
        const alpha = color.length > 3 ? color[3] : 1;
        if (alpha > 0) { layers.push([color.slice(0, 3), alpha]); }
        if (alpha >= 1) { break; }
      }
      let ground = layers.length && layers[layers.length - 1][1] >= 1 ? layers.pop()[0] : [255, 255, 255];
      while (layers.length) {
        const [color, alpha] = layers.pop();
        ground = ground.map((value, i) => color[i] * alpha + value * (1 - alpha));
      }
      const style = getComputedStyle(now);
      const edge = channels(style.borderLeftColor);
      const [hi, lo] = [luminance(edge.slice(0, 3)), luminance(ground)].sort((a, b) => b - a);
      return {
        width: parseFloat(style.borderLeftWidth),
        edgeAlpha: edge.length > 3 ? edge[3] : 1,
        ratio: (hi + 0.05) / (lo + 0.05),
        weight: Number(style.fontWeight),
        otherWidth: parseFloat(getComputedStyle(other).borderLeftWidth),
        otherColor: getComputedStyle(other).borderLeftColor,
      };
    });
    expect(mark.width, theme + ': mark at the edge').toBeGreaterThanOrEqual(3);
    expect(mark.edgeAlpha).toBe(1);
    expect(mark.ratio, theme + ': mark contrast').toBeGreaterThanOrEqual(3);
    expect(mark.weight, theme + ': still bold').toBeGreaterThanOrEqual(700);
    expect(mark.otherWidth, theme + ': room for the mark is kept').toBe(mark.width);
    expect(mark.otherColor, theme + ': no mark on the others').toMatch(/rgba\(0, 0, 0, 0\)|transparent/);
  }
  await page.evaluate(() => { delete document.documentElement.dataset.theme; });

  // The mark moves to another entry: no entry changes its place or size.
  const boxes = () => page.evaluate(() => [...document.querySelectorAll('#panel-system-status [data-help-toc] a')]
    .map((link) => { const box = link.getBoundingClientRect(); return [Math.round(box.left), Math.round(box.width), Math.round(box.height)]; }));
  const placesBefore = await boxes();
  const firstHref = await current.getAttribute('href');
  await page.evaluate(() => window.scrollTo(0, 0));
  await expect(current).not.toHaveAttribute('href', firstHref);
  expect(await boxes()).toEqual(placesBefore);
});

test('H11: on a phone no element of the help reaches over its card, in English and German', async ({ page }) => {
  for (const lang of ['en', 'de']) {
    await withLanguage(page, lang, async () => {
      await page.setViewportSize(PHONE);
      await page.goto('help.php');
      const found = await page.evaluate(() => {
        const out = [];
        [...document.querySelectorAll('[data-help-page] [role=tab]')].forEach((tab) => {
          tab.click();
          const panel = document.getElementById(tab.getAttribute('data-tab-target'));
          const body = panel.querySelector('.help-panel-body') || panel;
          [...body.querySelectorAll('section.panel')].forEach((section) => {
            const limit = section.getBoundingClientRect().right + 1;
            [...section.querySelectorAll('*')].forEach((element) => {
              const box = element.getBoundingClientRect();
              if (box.width === 0 || box.right <= limit) {
                return;
              }
              // Inside a box that scrolls sideways (a wide table) is no overflow.
              for (let node = element.parentElement; node && node !== section; node = node.parentElement) {
                if (/auto|scroll/.test(getComputedStyle(node).overflowX)) {
                  return;
                }
              }
              out.push(`${tab.id} / ${section.id || ''} / ${element.tagName}.${element.className} +${Math.round(box.right - limit)}px: ${(element.textContent || '').trim().slice(0, 50)}`);
            });
          });
        });
        return { out, pageOverflow: document.documentElement.scrollWidth - document.documentElement.clientWidth };
      });
      expect(found.out, lang).toEqual([]);
      expect(found.pageOverflow, lang).toBeLessThanOrEqual(0);
    });
  }
});
