// NB-B (29.11.2026): missions, mission details and users answer a refused save
// with one summary that names EVERY field error, each linked to its control.
// The browser must not stop at the first field (formnovalidate), the values stay
// and nothing is written; the database is read after each refusal.

const { test, expect } = require('../lib/test');
const { ROLES } = require('../lib/auth');
const { submitAndWaitForNavigation } = require('../lib/navigation');
const { runPhp, phpJson } = require('../lib/php');

test.use({ storageState: ROLES.admin.storageState });

const PREFIX = 'e2eerr-';

function cleanup() {
  runPhp(`
$db = db();
$like = '%${PREFIX}%';
foreach (['DELETE FROM deploy_missions WHERE mission_name LIKE ?', 'DELETE FROM deploy_users WHERE name LIKE ?'] as $sql) {
    $stmt = $db->prepare($sql);
    $stmt->bind_param('s', $like);
    $stmt->execute();
}
echo 'CLEANED';
`);
}

function seedMission(name) {
  return phpJson(`
$db = db();
$id = repo_create_mission($db, ['mission_name' => '${name}', 'hypervisor_datastorage' => 'ds1', 'hypervisor_datacenter' => 'DC1', 'domain' => 'seed.example.local'], false, null);
echo 'JSON' . json_encode(['id' => $id]) . 'JSON';
`, ['lib/repo/missions.php']).id;
}

function missionState(id) {
  return phpJson(`
$db = db();
echo 'JSON' . json_encode(repo_fetch_one($db, 'SELECT mission_name, domain, hypervisor_datastorage, autostart_start_delay, edit_version FROM deploy_missions WHERE id = ?', 'i', [${Number(id)}])) . 'JSON';
`, ['lib/repo/missions.php']);
}

function counts() {
  return phpJson(`
$db = db();
$like = '%${PREFIX}%';
echo 'JSON' . json_encode([
    'missions' => (int) repo_scalar($db, 'SELECT COUNT(*) FROM deploy_missions WHERE mission_name LIKE ?', 's', [$like]),
    'users' => (int) repo_scalar($db, 'SELECT COUNT(*) FROM deploy_users WHERE name LIKE ?', 's', [$like]),
]) . 'JSON';
`, ['lib/repo/missions.php']);
}

test.beforeAll(() => cleanup());
test.afterAll(() => cleanup());

function form(page, action) {
  return page.locator(`form:has(input[name="action"][value="${action}"])`);
}

/**
 * The summary is the only error box, names each given control once and moves the
 * focus to the control its link points at.
 */
async function expectSummary(page, fields) {
  const summary = page.locator('.alert-error[role="alert"]');
  await expect(summary, 'one summary').toHaveCount(1);
  await expect(page.locator('.alert-error'), 'no flash repeats it').toHaveCount(1);
  await expect(summary, 'the summary is in view without scrolling').toBeInViewport();
  const links = summary.locator('a');
  await expect(links, 'one line per field').toHaveCount(fields.length);
  for (const field of fields) {
    const control = page.locator(`#${field}`);
    await expect(control, `${field} is marked`).toHaveAttribute('aria-invalid', 'true');
    await summary.locator(`a[href="#${field}"]`).click();
    await expect(control, `the link reaches ${field}`).toBeFocused();
  }
}

test('mission create: both problems of the name in one answer, nothing written', async ({ page }) => {
  await page.goto('missions.php?type=missions');
  const create = form(page, 'create');
  await create.locator('input[name="mission_name"]').fill(`_${PREFIX}a b`);
  await submitAndWaitForNavigation(page, create.locator('button[type="submit"]'), 'missions.php');

  await expectSummary(page, ['form-create-mission_name']);
  const text = await page.locator('.alert-error').textContent();
  expect(text, 'the prefix is named').toContain('"_"');
  expect(text, 'the spaces are named').toContain('spaces');
  await expect(create.locator('input[name="mission_name"]'), 'the value stays').toHaveValue(`_${PREFIX}a b`);
  expect(counts().missions).toBe(0);
});

test('template create: both problems of the name in one answer, nothing written', async ({ page }) => {
  await page.goto('missions.php?type=templates');
  const create = form(page, 'create');
  // 255 characters in the field, 256 with the prefix the template gets.
  const name = `${PREFIX}a ${'x'.repeat(255 - PREFIX.length - 2)}`;
  await create.locator('input[name="mission_name"]').fill(name);
  await submitAndWaitForNavigation(page, create.locator('button[type="submit"]'), 'missions.php');

  await expectSummary(page, ['form-create-mission_name']);
  const text = await page.locator('.alert-error').textContent();
  expect(text).toContain('255');
  expect(text).toContain('spaces');
  await expect(create.locator('input[name="mission_name"]'), 'the value stays').toHaveValue(name);
  expect(counts().missions).toBe(0);
});

test('mission details: every field error in one answer, the row is untouched', async ({ page }) => {
  const id = seedMission(`${PREFIX}details`);
  const before = missionState(id);
  await page.goto(`mission_details.php?id=${id}`);
  const update = form(page, 'update');
  await update.locator('input[name="mission_name"]').fill(`_${PREFIX}x y`);
  await update.locator('input[name="domain"]').fill('nodot');
  await update.locator('input[name="autostart_start_delay"]').fill('1e');
  await submitAndWaitForNavigation(page, update.locator('button[type="submit"]'), 'mission_details.php');

  await expectSummary(page, ['form-update-mission_name', 'form-update-domain', 'form-update-autostart_start_delay']);
  await expect(update.locator('input[name="domain"]'), 'the values stay').toHaveValue('nodot');
  await expect(update.locator('input[name="autostart_start_delay"]'), 'an unreadable number stays too').toHaveValue('1e');
  expect(missionState(id)).toEqual(before);

  await update.locator('input[name="mission_name"]').fill(`${PREFIX}details`);
  await update.locator('input[name="domain"]').fill('corp.example.local');
  await update.locator('input[name="autostart_start_delay"]').fill('90');
  await submitAndWaitForNavigation(page, update.locator('button[type="submit"]'), 'mission_details.php');
  await expect(page.locator('.alert-error')).toHaveCount(0);
  expect(missionState(id).domain, 'the corrected form saves').toBe('corp.example.local');
});

/**
 * FK1: the focus of a jump moves one animation frame late. Here the frames of the
 * page wait until the test lets them run, so the order does not depend on the load.
 * On a page opened with a fragment they wait from the start.
 */
async function holdFrames(page) {
  await page.addInitScript(() => {
    const real = window.requestAnimationFrame.bind(window);
    const held = [];
    const frames = {
      hold: window.location.hash !== '',
      count: () => held.length,
      release: () => {
        frames.hold = false;
        held.splice(0).forEach((run) => run(window.performance.now()));
      },
    };
    window.requestAnimationFrame = (run) => (frames.hold ? held.push(run) : real(run));
    window.heldFrames = frames;
  });
}

const hold = (page) => page.evaluate(() => { window.heldFrames.hold = true; });
const release = (page) => page.evaluate(() => window.heldFrames.release());
const expectPlanned = (page, way) => expect
  .poll(() => page.evaluate(() => window.heldFrames.count()), { message: `${way}: the focus is planned` })
  .toBeGreaterThan(0);

test('a field chosen right after a jump keeps the focus (FK1)', async ({ page }) => {
  await holdFrames(page);
  const id = seedMission(`${PREFIX}jump`);
  await page.goto(`mission_details.php?id=${id}`);
  const update = form(page, 'update');
  const name = update.locator('input[name="mission_name"]');
  await update.locator('input[name="domain"]').fill('nodot');
  await submitAndWaitForNavigation(page, update.locator('button[type="submit"]'), 'mission_details.php');

  const link = page.locator('.alert-error a[href="#form-update-domain"]');
  // The first click changes the hash (hashchange), the second one does not (click).
  for (const way of ['hash change', 'same hash']) {
    await hold(page);
    await link.click();
    await expectPlanned(page, way);
    await name.focus();
    await release(page);
    await expect(name, `${way}: the chosen field keeps the focus`).toBeFocused();
  }

  // The same after a page opened with a fragment; this field is outside the target.
  const copyName = form(page, 'save_as_template').locator('input[name="target_template_name"]');
  await page.goto('missions.php?type=missions');
  await page.goto(`mission_details.php?id=${id}#mission-settings-form`);
  await expectPlanned(page, 'first render');
  await copyName.focus();
  await release(page);
  await expect(copyName, 'first render: the chosen field keeps the focus').toBeFocused();
});

test('a jump moves the focus when nobody went on (FK1)', async ({ page }) => {
  await holdFrames(page);
  const id = seedMission(`${PREFIX}stay`);
  await page.goto(`mission_details.php?id=${id}`);
  const settings = page.locator('#mission-settings-form');
  // The field that had the focus before the jump does not hold it back.
  await form(page, 'update').locator('input[name="mission_name"]').focus();
  await hold(page);
  await page.evaluate(() => { window.location.hash = 'mission-settings-form'; });
  await expectPlanned(page, 'hash change');
  await release(page);
  await expect(settings, 'the region takes the focus').toBeFocused();

  // The engines move the focus themselves during a real jump. Here they do not,
  // so only the script can tell that the field was in use before the jump.
  await form(page, 'save_as_template').locator('input[name="target_template_name"]').focus();
  await hold(page);
  await page.evaluate(() => {
    window.history.replaceState(null, '', '#mission-settings-form');
    window.dispatchEvent(new HashChangeEvent('hashchange'));
  });
  await expectPlanned(page, 'jump without a native focus');
  await release(page);
  await expect(settings, 'jump without a native focus: the region takes it').toBeFocused();

  await page.goto('missions.php?type=missions');
  await page.goto(`mission_details.php?id=${id}#mission-settings-form`);
  await expectPlanned(page, 'first render');
  await release(page);
  await expect(settings, 'first render: the region takes the focus').toBeFocused();
});

test('mission details: the copy form at the end of the page answers above', async ({ page }) => {
  const id = seedMission(`${PREFIX}copy`);
  await page.goto(`mission_details.php?id=${id}`);
  const copy = form(page, 'save_as_template');
  await copy.locator('input[name="target_template_name"]').fill('');
  await submitAndWaitForNavigation(page, copy.locator('button[type="submit"]'), 'mission_details.php');
  await expectSummary(page, ['form-save_template-target_template_name']);
});

test('user create: every field error in one answer, the password is not kept', async ({ page }) => {
  await page.goto('users.php');
  const create = form(page, 'create');
  await create.locator('input[name="email"]').fill('not-an-address');
  await create.locator('input[name="password"]').fill('x');
  await submitAndWaitForNavigation(page, create.locator('button[type="submit"]'), 'users.php');

  await expectSummary(page, ['form-create-name', 'form-create-email', 'form-create-password']);
  await expect(create.locator('input[name="email"]'), 'the value stays').toHaveValue('not-an-address');
  await expect(create.locator('input[name="password"]')).toHaveValue('');
  expect(counts().users).toBe(0);
});

test('a taken user name is known to the database only and keeps the other values', async ({ page }) => {
  await page.goto('users.php');
  const create = form(page, 'create');
  const admin = await page.locator('tbody tr td:nth-child(2)').first().textContent();
  await create.locator('input[name="name"]').fill(admin.trim());
  await create.locator('input[name="email"]').fill('kept@example.test');
  await create.locator('input[name="password"]').fill('E2eUsers-Abc123456!');
  await submitAndWaitForNavigation(page, create.locator('button[type="submit"]'), 'users.php');
  await expect(page.locator('.alert-error')).toHaveCount(1);
  await expect(create.locator('input[name="email"]')).toHaveValue('kept@example.test');
});

test('AD configuration: the first save names all three missing fields', async ({ page }) => {
  await page.goto('users.php?view=directory');
  const config = form(page, 'directory_save_config');
  await expect(config.locator('[aria-required="true"]')).toHaveCount(3);
  await submitAndWaitForNavigation(page, config.locator('button[type="submit"]'), 'users.php');
  await expectSummary(page, ['form-directory-bind_upn', 'form-directory-bind_password', 'form-directory-ca_certificate_pem']);
});
