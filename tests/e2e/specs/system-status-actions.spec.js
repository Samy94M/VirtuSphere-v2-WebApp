// TESTPLAN 3.5 / E6: the two system-status actions. The inventory refresh must
// enqueue a real system job for the clicked credential; the VLAN mass
// reassignment only renders when a genuine deviation exists, asks first
// (danger: it rewrites every stored assignment), and proves its Cancel branch
// by DB state.

const { test, expect } = require('../lib/test');
const { ROLES } = require('../lib/auth');
const { runPhp, phpJson } = require('../lib/php');

test.use({ storageState: ROLES.admin.storageState });

const MARK = 'e2eint';

function cleanup() {
  runPhp(`
$db = db();
$db->query("DELETE l FROM deploy_logs l INNER JOIN deploy_credentials c ON l.log_message LIKE CONCAT('tested credential id ', c.id, ':%') WHERE c.name LIKE '${MARK}%'");
$db->query("DELETE FROM deploy_jobs WHERE credential_esxi_id IN (SELECT id FROM deploy_credentials WHERE name LIKE '${MARK}%') OR credential_ansible_id IN (SELECT id FROM deploy_credentials WHERE name LIKE '${MARK}%') OR mission_id IN (SELECT id FROM deploy_missions WHERE mission_name LIKE '${MARK}%')");
$db->query("DELETE FROM deploy_ansible_preflight_state WHERE credential_id IN (SELECT id FROM deploy_credentials WHERE name LIKE '${MARK}%')");
$db->query("DELETE FROM deploy_esxi_inventory_state WHERE credential_id IN (SELECT id FROM deploy_credentials WHERE name LIKE '${MARK}%')");
$db->query("DELETE FROM deploy_remote_secret_files WHERE target_host LIKE '${MARK}%'");
$db->query("DELETE FROM deploy_logs WHERE event_code = 'deploy.remote_secret_acknowledged' AND context_json LIKE '%${MARK}%'");
$db->query("DELETE FROM deploy_credentials WHERE name LIKE '${MARK}%'");
$db->query("DELETE FROM deploy_vlan WHERE vlan_name LIKE 'E2EVLAN-%'");
$db->query("DELETE FROM deploy_vms WHERE mission_id IN (SELECT id FROM deploy_missions WHERE mission_name LIKE '${MARK}%')");
$db->query("DELETE FROM deploy_missions WHERE mission_name LIKE '${MARK}%'");
echo 'CLEANED';
`);
}

// Each action owns its sources: an untested refresh credential from an earlier
// action must not make the inventory union inconclusive in the VLAN scenario.
test.beforeEach(() => cleanup());
test.afterEach(() => cleanup());

test('Ansible card separates an outdated full test from mission evidence and can retest in place', async ({ page }) => {
  const seed = phpJson(`
$db = db();
$admin = (int) ($db->query("SELECT id FROM deploy_users WHERE role='admin' LIMIT 1")->fetch_assoc()['id'] ?? 1);
$credential = repo_create_credential($db, [
    'type' => VIRTUSPHERE_CREDENTIAL_TYPE_ANSIBLE,
    'name' => '${MARK}-ansible-status',
    'host' => '127.0.0.1',
    'port' => 1,
    'username' => 'ansible',
], 'secret123', $admin);
$row = repo_credential($db, $credential);
$revision = (int) $row['config_revision'];
$generation = repo_ansible_preflight_begin($db, $credential, $revision);
repo_ansible_preflight_record($db, $credential, VIRTUSPHERE_ANSIBLE_PREFLIGHT_STATUS_OK, null, $revision, $generation);
$age = VIRTUSPHERE_ANSIBLE_PREFLIGHT_STALE_AFTER_DAYS + 1;
$db->query('UPDATE deploy_ansible_preflight_state SET last_checked_at = DATE_SUB(NOW(), INTERVAL ' . $age . ' DAY) WHERE credential_id = ' . $credential);
$mission = repo_create_mission($db, [
    'mission_name' => '${MARK}-ansible-mission',
    'hypervisor_datastorage' => 'ds1',
    'hypervisor_datacenter' => 'DC1',
    'domain' => 'seed.example.local',
    'wds_vlan' => 'E2EVLAN-STATUS',
], false, null);
// attempts = 1 is what makes this a job a worker actually claimed and ran.
// Seeding the schema default would prove the card with a row that never
// executed, which is exactly the display the reader now refuses.
$status = VIRTUSPHERE_DEPLOY_STATUS_SUCCEEDED;
$payload = '{"mode":"start"}';
$stmt = $db->prepare('INSERT INTO deploy_jobs (mission_id, status, attempts, payload_json, credential_ansible_id, updated_at) VALUES (?, ?, 1, ?, ?, DATE_SUB(NOW(), INTERVAL 1 HOUR))');
$stmt->bind_param('issi', $mission, $status, $payload, $credential);
$stmt->execute();
$processed = (int) $db->insert_id;
// Newer, but cancelled straight out of the queue: never claimed, never ran.
// It must not become the evidence the operator reads.
$cancelled = VIRTUSPHERE_DEPLOY_STATUS_CANCELLED;
$stmt = $db->prepare('INSERT INTO deploy_jobs (mission_id, status, attempts, credential_ansible_id, updated_at) VALUES (?, ?, 0, ?, NOW())');
$stmt->bind_param('isi', $mission, $cancelled, $credential);
$stmt->execute();
echo 'JSON' . json_encode(['credential' => $credential, 'job' => $processed, 'never_ran' => (int) $db->insert_id]) . 'JSON';
`, ['lib/repo/credentials.php', 'lib/repo/ansible_preflight.php', 'lib/repo/missions.php']);

  await page.goto('system_status.php');
  const row = page.locator('#ansible article.status-row').filter({ hasText: `${MARK}-ansible-status` });
  await expect(row.locator('.status-row-head .badge')).toHaveText(/Veraltet|Stale/);
  await expect(row).toContainText(/Letzter vom Bereitstellungsdienst bearbeiteter Missionsauftrag|Last mission job processed by the deploy service/);
  await expect(row).toContainText(/Erfolgreich|Succeeded/);
  // Which mode ran decides how much the row proves, so it has to be readable -
  // and since Etappe 13 that means the portal's own name for the mode, not the
  // payload token. Both locales are accepted because the row is the same fact
  // in either; the raw `start` is what must no longer appear.
  await expect(row).toContainText(/VMs starten|Start VMs/);
  await expect(row).not.toContainText(/Modus start\b|Mode start\b/);
  await expect(row.locator(`a[href="deploy_log.php?id=${Number(seed.job)}"]`)).toBeVisible();
  // The newer never-claimed job stays out of the card entirely: neither its
  // outcome nor its log link may stand in for work that never happened.
  await expect(row).not.toContainText(/Abgebrochen|Canceled/);
  await expect(row.locator(`a[href="deploy_log.php?id=${Number(seed.never_ran)}"]`)).toHaveCount(0);

  const form = row.locator('form[action="credentials.php"]:has(input[name="return_to"][value="ansible_status"])');
  await expect(form.getByRole('button', { name: /Volltest jetzt starten|Run full test now/ })).toBeVisible();

  // Three facts plus the action must stay usable when the card collapses to a
  // single-column mobile layout. This is the wrap boundary changed by the new
  // operational-history fact, so prove geometry rather than only text.
  await page.setViewportSize({ width: 360, height: 800 });
  // D7 (RL1): full WebKit runs measured the page at 560 px (which matches the
  // 248 px desktop sidebar column plus the 312 px mobile content) while this
  // row fitted, and
  // the failure screenshot right after showed the settled mobile layout; the
  // same page HTML and CSS replayed at 360 px never overflows. So the sample is
  // retried until the resize has settled. A real overflow stays and still fails,
  // naming the outermost offenders; a transient first sample is logged.
  const measure = () => row.evaluate((element) => {
    const rect = element.getBoundingClientRect();
    const viewport = document.documentElement.clientWidth;
    // Name the outermost elements that stick out, so a red run says which
    // part of the page is too wide instead of only that the page is.
    const offenders = [];
    for (const node of document.body.querySelectorAll('*')) {
      const box = node.getBoundingClientRect();
      if (box.width === 0 || box.right <= viewport + 1) continue;
      const parent = node.parentElement;
      if (parent && parent !== document.body && parent.getBoundingClientRect().right > viewport + 1) continue;
      const classes = typeof node.className === 'string' && node.className.trim() !== '' ? '.' + node.className.trim().split(/\s+/).join('.') : '';
      offenders.push(`${node.tagName.toLowerCase()}${node.id ? '#' + node.id : ''}${classes} right=${Math.round(box.right)}`);
      if (offenders.length >= 8) break;
    }
    return {
      left: rect.left,
      right: rect.right,
      viewport,
      pageWidth: document.documentElement.scrollWidth,
      offenders,
    };
  });
  let first = null;
  await expect(async () => {
    const geometry = await measure();
    first = first ?? geometry;
    expect(geometry.left).toBeGreaterThanOrEqual(0);
    expect(geometry.right).toBeLessThanOrEqual(geometry.viewport + 1);
    expect(geometry.pageWidth, `page wider than the viewport; outermost offenders: ${geometry.offenders.join(' | ') || 'none found'}`).toBeLessThanOrEqual(geometry.viewport);
  }).toPass({ timeout: 3000 });
  if (first.pageWidth > first.viewport || first.right > first.viewport + 1) {
    console.log(`D7-transient: first sample page ${first.pageWidth}/${first.viewport}, row right ${Math.round(first.right)}; ${first.offenders.join(' | ')}`);
  }

  await Promise.all([
    page.waitForResponse((response) => response.url().includes('credentials.php') && response.request().method() === 'POST'),
    form.getByRole('button').click(),
  ]);
  await expect(page).toHaveURL(/system_status\.php$/);
  await expect(page.locator('.alert-error').first(), 'the failed localhost SSH test reports its real outcome').toBeVisible();
  await expect(page.locator('.alert-error').first()).toContainText(/Die Verbindung zum Ansible-Host kam nicht zustande\.|The connection to the Ansible host could not be established\./);
  await expect(page.locator('.alert-error').first()).not.toContainText(/Audit context|evidence_stored/);

  const recorded = phpJson(`
$db = db();
$state = $db->query('SELECT last_status FROM deploy_ansible_preflight_state WHERE credential_id = ${Number(seed.credential)}')->fetch_assoc();
$audit = $db->query("SELECT id FROM deploy_logs WHERE category = 'credentials' AND log_message LIKE 'tested credential id ${Number(seed.credential)}:%' ORDER BY id DESC LIMIT 1")->fetch_assoc();
echo 'JSON' . json_encode(['status' => $state['last_status'] ?? null, 'audited' => $audit !== null]) . 'JSON';
`);
  expect(recorded.status).toBe('failed');
  expect(recorded.audited, 'the existing credential audit protocol is reused').toBe(true);
});

// e2e-covers: system_status.php:refresh_inventory
test('refresh_inventory: the targeted refresh enqueues a system job for the credential', async ({ page }) => {
  const seed = phpJson(`
$db = db();
$admin = (int) ($db->query("SELECT id FROM deploy_users WHERE role='admin' LIMIT 1")->fetch_assoc()['id'] ?? 1);
$esxi = repo_create_credential($db, ['type' => 'esxi', 'esxi_cert_kind' => 'none', 'name' => '${MARK}-esxi', 'host' => '127.0.0.1', 'port' => 1, 'username' => 'root'], 'secret123', $admin);
$hasAnsible = (int) ($db->query("SELECT COUNT(*) AS c FROM deploy_credentials WHERE type = 'ansible'")->fetch_assoc()['c'] ?? 0) > 0;
if (!$hasAnsible) {
    repo_create_credential($db, ['type' => 'ansible', 'name' => '${MARK}-ans', 'host' => '127.0.0.1', 'port' => 1, 'username' => 'ans'], 'secret123', $admin);
}
echo 'JSON' . json_encode(['esxi' => $esxi]) . 'JSON';
`, ['lib/repo/credentials.php']);

  await page.goto('system_status.php');
  const card = page.locator('.inventory-card-grid .inventory-card', { hasText: `${MARK}-esxi` }).first();
  const refresh = card.locator('form:has(input[name="action"][value="refresh_inventory"]) button');
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    refresh.click(),
  ]);
  await expect(page.locator('.alert').first(), 'the refresh reports its outcome').toBeVisible();

  // A system job has no mission; its mode travels in payload_json.
  const jobs = phpJson(`
$db = db();
$stmt = $db->prepare("SELECT COUNT(*) AS c FROM deploy_jobs WHERE credential_esxi_id = ? AND mission_id IS NULL AND payload_json LIKE '%\\"inventory\\"%'");
$id = ${Number(seed.esxi)};
$stmt->bind_param('i', $id);
$stmt->execute();
echo 'JSON' . json_encode(['c' => (int) $stmt->get_result()->fetch_assoc()['c']]) . 'JSON';
`);
  expect(jobs.c, 'an inventory system job was enqueued for the credential').toBe(1);
});

// e2e-covers: system_status.php:preview_vlan_reassign
// e2e-covers: system_status.php:reassign_vlan
// e2e-covers-cancel: system_status.php:reassign_vlan
test('reassign_vlan: renders only with a real deviation, Cancel keeps assignments, Confirm rewrites them', async ({ page }) => {
  // Seven POSTs with confirmation dialogs, a reload and nine database calls
  // share one budget. WebKit needed 26.4 s in the release lane and 28.3 s
  // alone (FX1, 2026-11-02), too close to the global 30 s.
  test.setTimeout(90000);
  const seed = phpJson(`
$db = db();
$admin = (int) ($db->query("SELECT id FROM deploy_users WHERE role='admin' LIMIT 1")->fetch_assoc()['id'] ?? 1);
$esxi = repo_create_credential($db, ['type' => 'esxi', 'esxi_cert_kind' => 'none', 'name' => '${MARK}-inv', 'host' => '127.0.0.2', 'port' => 1, 'username' => 'root'], 'secret123', $admin);
$unknown = repo_create_credential($db, ['type' => 'esxi', 'esxi_cert_kind' => 'none', 'name' => '${MARK}-unknown', 'host' => '127.0.0.3', 'port' => 1, 'username' => 'root'], 'secret123', $admin);
repo_esxi_inventory_record_success($db, $esxi);
repo_esxi_inventory_replace_kind($db, $esxi, VIRTUSPHERE_INVENTORY_KIND_NETWORK, [['name' => 'E2EVLAN-OK']]);
repo_esxi_inventory_record_kind_evidence($db, $esxi, [VIRTUSPHERE_INVENTORY_KIND_NETWORK], [
  'normalization' => ['networks' => ['raw' => 1, 'persistable' => 1, 'supported' => 1]],
], null);
$db->query("INSERT INTO deploy_vlan (vlan_name) VALUES ('E2EVLAN-OK')");
$mid = repo_create_mission($db, ['mission_name' => '${MARK}-mission', 'hypervisor_datastorage' => 'ds1', 'hypervisor_datacenter' => 'DC1', 'domain' => 'seed.example.local', 'wds_vlan' => 'E2EVLAN-STALE'], false, null);
$stmt = $db->prepare("INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname) VALUES (?, 'E2EIVM1', 'E2EIVM1')");
$stmt->bind_param('i', $mid);
$stmt->execute();
$vmId = (int) $db->insert_id;
$stmt = $db->prepare("INSERT INTO deploy_interfaces (vm_id, ip, subnet, gateway, vlan, mode) VALUES (?, '', '', '', 'E2EVLAN-STALE', 'dhcp')");
$stmt->bind_param('i', $vmId);
$stmt->execute();
echo 'JSON' . json_encode(['missionId' => $mid, 'vmId' => $vmId, 'unknown' => $unknown]) . 'JSON';
`, ['lib/repo/credentials.php', 'lib/repo/missions.php', 'lib/esxi_inventory.php']);

  const missionVlan = () => phpJson(`
$db = db();
$stmt = $db->prepare('SELECT wds_vlan FROM deploy_missions WHERE id = ?');
$id = ${Number(seed.missionId)};
$stmt->bind_param('i', $id);
$stmt->execute();
echo 'JSON' . json_encode($stmt->get_result()->fetch_assoc()) . 'JSON';
`).wds_vlan;

  await page.goto('system_status.php');
  await expect(page.locator('details.repair-actions'), 'an untested source prevents a false absence verdict').toHaveCount(0);
  runPhp(`
$db = db();
repo_esxi_inventory_apply($db, ${Number(seed.unknown)}, [
    'networks' => ['E2EVLAN-OK'],
    'queries' => array_fill_keys(['networks_standard', 'networks_dvs'], ['state' => VIRTUSPHERE_INVENTORY_QUERY_ANSWERED]),
    'normalization' => ['networks' => ['raw' => 1, 'persistable' => 1, 'supported' => 1]],
]);
repo_esxi_inventory_record_success($db, ${Number(seed.unknown)});
echo 'QUALIFIED';
`, ['lib/repo/esxi_inventory.php']);
  await page.reload();
  await page.locator('details.repair-actions > summary').click();
  const form = page.locator('form:has(button[name="action"][value="preview_vlan_reassign"])');
  await expect(form, 'the deviation makes the reassign form render').toBeVisible();
  await form.locator('input[name="vlan_from"]').fill('E2EVLAN-STALE');
  await form.locator('select[name="vlan_to"]').selectOption('E2EVLAN-OK');

  const dialog = page.locator('[data-confirm-dialog]');
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    form.locator('button[value="preview_vlan_reassign"]').click(),
  ]);
  await expect(form.locator('button[value="reassign_vlan"]'), 'a valid preview reveals the destructive action').toBeVisible();
  await form.locator('button[value="reassign_vlan"]').click();
  await expect(dialog, 'the mass rewrite asks first').toBeVisible();
  await dialog.locator('button[value="cancel"]').click();
  await expect(dialog).toBeHidden();
  expect(missionVlan(), 'Cancel kept the stale assignment').toBe('E2EVLAN-STALE');

  await form.locator('input[name="vlan_from"]').fill('E2EVLAN-OK');
  await form.locator('select[name="vlan_to"]').selectOption('E2EVLAN-OK');
  await form.locator('button[value="reassign_vlan"]').click();
  await expect(dialog).toBeVisible();
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    dialog.locator('[data-confirm-accept]').click(),
  ]);
  await expect(page.locator('select[name="vlan_to"]'), 'identical source and target is rejected at the target field').toHaveAttribute('aria-invalid', 'true');
  expect(missionVlan(), 'invalid equal values changed nothing').toBe('E2EVLAN-STALE');

  await form.locator('input[name="vlan_from"]').evaluate((input) => input.removeAttribute('required'));
  await form.locator('input[name="vlan_from"]').fill('');
  await form.locator('select[name="vlan_to"]').selectOption('E2EVLAN-OK');
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    form.locator('button[value="preview_vlan_reassign"]').click(),
  ]);
  await expect(page.locator('input[name="vlan_from"]'), 'the server reports an empty source at its field').toHaveAttribute('aria-invalid', 'true');
  expect(missionVlan(), 'empty source changed nothing').toBe('E2EVLAN-STALE');

  await form.locator('input[name="vlan_from"]').fill('E2EVLAN-NOT-ASSIGNED');
  await form.locator('select[name="vlan_to"]').selectOption('E2EVLAN-OK');
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    form.locator('button[value="preview_vlan_reassign"]').click(),
  ]);
  await form.locator('button[value="reassign_vlan"]').click();
  await expect(dialog).toBeVisible();
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    dialog.locator('[data-confirm-accept]').click(),
  ]);
  await expect(page.locator('.alert-warning').first(), 'zero matches is feedback, not a false success').toBeVisible();
  await expect(page).toHaveURL(/system_status\.php#reassign$/);
  await expect(form.locator('input[name="vlan_from"]'), 'zero-match input remains available for correction').toHaveValue('E2EVLAN-NOT-ASSIGNED');
  expect(missionVlan(), 'zero matches changed nothing').toBe('E2EVLAN-STALE');

  await form.locator('input[name="vlan_from"]').fill('E2EVLAN-STALE');
  await form.locator('select[name="vlan_to"]').selectOption('E2EVLAN-OK');
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    form.locator('button[value="preview_vlan_reassign"]').click(),
  ]);
  await form.locator('button[value="reassign_vlan"]').click();
  await expect(dialog).toBeVisible();
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    dialog.locator('[data-confirm-accept]').click(),
  ]);
  await expect(page.locator('.alert-success').first(), 'the rewrite reports missions and interfaces').toBeVisible();
  expect(missionVlan(), 'the mission VLAN was reassigned').toBe('E2EVLAN-OK');
  const iface = phpJson(`
$db = db();
$stmt = $db->prepare('SELECT vlan FROM deploy_interfaces WHERE vm_id = ?');
$id = ${Number(seed.vmId)};
$stmt->bind_param('i', $id);
$stmt->execute();
echo 'JSON' . json_encode($stmt->get_result()->fetch_assoc()) . 'JSON';
`);
  expect(iface.vlan, 'the interface VLAN was reassigned').toBe('E2EVLAN-OK');
});

// Etappe 13R: the claim axis. A pause is the one action on this page that
// changes what the installation does NEXT, so it is proven in a browser and
// against the stored state, not only in a unit test: the button, its
// confirmation, the persisted state, the audit row and the way back.
//
// e2e-covers: system_status.php:deploy_claim_pause
// e2e-covers-cancel: system_status.php:deploy_claim_pause
// e2e-covers: system_status.php:deploy_claim_resume
// e2e-covers: system_status.php:deploy_recovery_review
test('deploy claim: pausing asks first, persists, is audited and can be resumed', async ({ page }) => {
  const reset = () => runPhp(`
$db = db();
$db->query("UPDATE deploy_runtime_identity SET claim_state = 'accepting', claim_changed_at = NULL, claim_changed_by = NULL WHERE id = 1");
$db->query("DELETE FROM deploy_logs WHERE event_code IN ('deploy.claim_paused','deploy.claim_resumed')");
echo 'RESET';
`);
  reset();

  const card = page.locator('#deploy-service');
  const pauseForm = card.locator('form:has(input[name="action"][value="deploy_claim_pause"])');

  await page.goto('system_status.php');
  await expect(card, 'the deploy service card is rendered').toBeVisible();

  // Cancel branch: the dialog appears and dismissing it must leave the stored
  // state alone. A confirmation that does not actually gate the POST is worse
  // than none, because it teaches people that the prompt means something.
  await pauseForm.locator('button').click();
  const dialog = page.locator('dialog.modal-confirm[open]');
  await expect(dialog, 'the pause asks before it stops intake').toBeVisible();
  await dialog.locator('button[value="cancel"], button.button-secondary').first().click();
  await expect(dialog).toBeHidden();
  let stored = phpJson(`
$db = db();
echo 'JSON' . json_encode($db->query("SELECT claim_state FROM deploy_runtime_identity WHERE id = 1")->fetch_assoc()) . 'JSON';
`);
  expect(stored.claim_state, 'a dismissed confirmation changes nothing').toBe('accepting');

  // Confirm branch.
  await pauseForm.locator('button').click();
  await expect(dialog).toBeVisible();
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    dialog.locator('button.button-danger, button[value="confirm"]').first().click(),
  ]);

  // The active count is read in the SAME call as the state, because that is the
  // input the product decided on. The spec used to assert `paused` outright on
  // the assumption that no job runs in this suite, which it never established:
  // the specs before this one queue real jobs and the QA stack runs a real
  // worker, so one claimed job earlier in the run turned this into a red gate
  // with nothing wrong. What is being pinned is the RULE, and it stays exactly
  // as strict when nothing is active. Since CP1 only a running or cancelling
  // job is one the pause waits for; a queued job stays queued under `paused`.
  stored = phpJson(`
$db = db();
$row = $db->query("SELECT claim_state, claim_changed_by IS NOT NULL AS has_actor FROM deploy_runtime_identity WHERE id = 1")->fetch_assoc();
$audit = (int) $db->query("SELECT COUNT(*) AS c FROM deploy_logs WHERE event_code = 'deploy.claim_paused'")->fetch_assoc()['c'];
$active = (int) $db->query("SELECT COUNT(*) AS c FROM deploy_jobs WHERE status IN ('running','cancelling')")->fetch_assoc()['c'];
echo 'JSON' . json_encode(['state' => $row['claim_state'], 'actor' => (int) $row['has_actor'], 'audit' => $audit, 'active' => $active]) . 'JSON';
`);
  expect(
    stored.state,
    `a pause with ${stored.active} running or cancelling job(s) must wait for them, and take effect at once without`
  ).toBe(stored.active > 0 ? 'pause_after_current' : 'paused');
  expect(stored.actor, 'the pause records who decided it').toBe(1);
  expect(stored.audit, 'exactly one audit row for one decision').toBe(1);

  // The card now offers the way back, and resuming needs no confirmation.
  await expect(card.locator('form:has(input[name="action"][value="deploy_claim_resume"]) button')).toBeVisible();
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    card.locator('form:has(input[name="action"][value="deploy_claim_resume"]) button').click(),
  ]);

  const resumed = phpJson(`
$db = db();
$row = $db->query("SELECT claim_state FROM deploy_runtime_identity WHERE id = 1")->fetch_assoc();
$audit = (int) $db->query("SELECT COUNT(*) AS c FROM deploy_logs WHERE event_code = 'deploy.claim_resumed'")->fetch_assoc()['c'];
echo 'JSON' . json_encode(['state' => $row['claim_state'], 'audit' => $audit]) . 'JSON';
`);
  expect(resumed.state).toBe('accepting');
  expect(resumed.audit, 'the resume is audited once').toBe(1);

  // The review is on the same card and is read-only in effect: with no stale
  // job it must report zero and still write exactly one audit row, because
  // "nothing was wrong" is the answer an operator came for.
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('system_status.php') && r.request().method() === 'POST'),
    card.locator('form:has(input[name="action"][value="deploy_recovery_review"]) button').click(),
  ]);
  const reviewed = phpJson(`
$db = db();
$audit = (int) $db->query("SELECT COUNT(*) AS c FROM deploy_logs WHERE event_code = 'deploy.recovery_reviewed'")->fetch_assoc()['c'];
echo 'JSON' . json_encode(['audit' => $audit]) . 'JSON';
`);
  expect(reviewed.audit, 'a review that found nothing is still recorded').toBe(1);

  runPhp(`
$db = db();
$db->query("DELETE FROM deploy_logs WHERE event_code = 'deploy.recovery_reviewed'");
echo 'CLEANED';
`);
  reset();
});

// K21-F: the acknowledgement of the ESXi access files left on an Ansible host. The notice on the
// status page and the line on the credentials page carry the same form. Cancel changes nothing, a
// reason below the minimum is refused by the server, and a confirmation with a reason closes every
// open file of the target and writes one audit row.
// e2e-covers: credentials.php:remote_secret_acknowledge
// e2e-covers-cancel: credentials.php:remote_secret_acknowledge
test('remote_secret_acknowledge: Cancel changes nothing, a short reason is refused, Confirm closes the open files and audits them', async ({ page }) => {
  const seed = phpJson(`
$db = db();
$admin = (int) ($db->query("SELECT id FROM deploy_users WHERE role='admin' LIMIT 1")->fetch_assoc()['id'] ?? 1);
$credential = repo_create_credential($db, [
    'type' => VIRTUSPHERE_CREDENTIAL_TYPE_ANSIBLE,
    'name' => '${MARK}-ansible-secret',
    'host' => '${MARK}-secret.invalid',
    'port' => 22,
    'username' => 'ansible',
], 'secret123', $admin);
$db->query("UPDATE deploy_credentials SET ansible_host_fingerprint = 'SHA256:e2eint' WHERE id = " . $credential);
// Two files uploaded two days ago. No job row of these ids exists, so no job can still own them.
for ($i = 0; $i < 2; $i++) {
    $db->query("INSERT INTO deploy_remote_secret_files (job_id, credential_ansible_id, remote_dir, target_host, target_port, target_fingerprint, uploaded_at) VALUES (" . (1900000100 + $i) . ", " . $credential . ", '/tmp/${MARK}/job-" . $i . "', '${MARK}-secret.invalid', 22, 'SHA256:e2eint', NOW(6) - INTERVAL 2 DAY)");
}
echo 'JSON' . json_encode(['credential' => $credential]) . 'JSON';
`, ['lib/repo/credentials.php']);

  const openRows = () => phpJson(`
$db = db();
$c = (int) $db->query("SELECT COUNT(*) AS c FROM deploy_remote_secret_files WHERE target_host = '${MARK}-secret.invalid'")->fetch_assoc()['c'];
echo 'JSON' . json_encode(['c' => $c]) . 'JSON';
`).c;
  const audited = () => phpJson(`
$db = db();
$c = (int) $db->query("SELECT COUNT(*) AS c FROM deploy_logs WHERE event_code = 'deploy.remote_secret_acknowledged' AND context_json LIKE '%${MARK}-secret.invalid%'")->fetch_assoc()['c'];
echo 'JSON' . json_encode(['c' => $c]) . 'JSON';
`).c;

  // The credentials page shows the same open files under the credential, at the anchor the lock message links to.
  await page.goto('credentials.php');
  await expect(page.locator(`#remote-secret-${Number(seed.credential)}`)).toContainText(/2 Zugangsdateien|2 access files/);

  await page.goto('system_status.php');
  const group = page.locator('[data-remote-secret-files] [data-remote-secret-group]').filter({ hasText: `${MARK}-ansible-secret` });
  await expect(group, 'two overdue files on an Ansible host raise the notice').toBeVisible();
  const form = group.locator('form');
  const reason = form.locator('textarea[name="reason"]');
  await expect(reason).toHaveAttribute('required', '');
  const submit = form.getByRole('button', { name: /Von Hand entfernt bestätigen|Confirm removed by hand/ });
  const dialog = page.locator('[data-confirm-dialog]');

  // Cancel changes nothing, proven by the database.
  await reason.fill('Von Hand entfernt, Host außer Betrieb.');
  await submit.click();
  await expect(dialog, 'the acknowledgement asks first').toBeVisible();
  await dialog.locator('button[value="cancel"]').click();
  await expect(dialog).toBeHidden();
  expect(openRows(), 'Cancel kept both files open').toBe(2);
  expect(audited(), 'Cancel writes no audit row').toBe(0);

  // A reason below the minimum is refused by the server: nothing closes and nothing is audited.
  await reason.fill('kurz');
  await submit.click();
  await expect(dialog).toBeVisible();
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('credentials.php') && r.request().method() === 'POST'),
    dialog.locator('[data-confirm-accept]').click(),
  ]);
  await expect(page.locator('.alert-error').first()).toContainText(/mindestens \d+ Zeichen|at least \d+ characters/);
  expect(openRows(), 'a refused reason closes nothing').toBe(2);
  expect(audited(), 'a refused reason writes no audit row').toBe(0);

  // A confirmation with a reason closes both files and writes exactly one audit row.
  await reason.fill('Von Hand entfernt, Host außer Betrieb.');
  await submit.click();
  await expect(dialog).toBeVisible();
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('credentials.php') && r.request().method() === 'POST'),
    dialog.locator('[data-confirm-accept]').click(),
  ]);
  await expect(page).toHaveURL(/system_status\.php$/);
  await expect(page.locator('.alert-success').first()).toContainText(/bestätigt und protokolliert|confirmed as removed by hand/);
  expect(openRows(), 'the confirmation closed both files').toBe(0);
  expect(audited(), 'the confirmation is audited once').toBe(1);
});
