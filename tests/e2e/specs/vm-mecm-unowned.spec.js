// TS1-K8 (ADR-0034 Amendment 11): MECM memberships without provenance in the VM
// editor. The device sync's observations are seeded through the repository writer
// (lib/repo/mecm_unowned_rules.php), the one way rows reach the table; the adoption
// is driven through the editor's section and its confirm dialog, proven in the DB.

const { test, expect } = require('../lib/test');
const { ROLES } = require('../lib/auth');
const { runPhp, phpJson } = require('../lib/php');

test.use({ storageState: ROLES.admin.storageState });

const PREFIX = 'e2eunowned-';

/** A registered VM that wants its OS and mission; MECM also holds an old OS rule. */
function seed(name) {
  return phpJson(`
$db = db();
$id = repo_create_mission($db, ['mission_name' => '${name}', 'hypervisor_datastorage' => 'ds1', 'hypervisor_datacenter' => 'DC1', 'domain' => 'seed.example.local'], false, null);
$os = '${name}-os';
$stmt = $db->prepare("INSERT INTO deploy_os (os_name, os_status, retired_at) VALUES (?, 'Active', NULL)");
$stmt->bind_param('s', $os);
$stmt->execute();
$vmName = 'E2EUN' . $id;
$vmHost = 'E2EUN' . $id;
$stmt = $db->prepare("INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname, mecm_rollout_hostname, mecm_rollout_revision, vm_os, lifecycle_state, mecm_sync_state, mecm_id, updated) VALUES (?, ?, ?, ?, 1, ?, 'deployed', 'registered', 'E2E-UN-1', 0)");
$stmt->bind_param('issss', $id, $vmName, $vmHost, $vmHost, $os);
$stmt->execute();
$vmId = (int) $db->insert_id;
$stmt = $db->prepare("INSERT INTO deploy_vm_hostname_claims (hostname_key, vm_id, desired_claim, rollout_claim) VALUES (?, ?, 1, 1)");
$claimKey = strtolower($vmHost);
$stmt->bind_param('si', $claimKey, $vmId);
$stmt->execute();
$mission = '${name}';
$stmt = $db->prepare("INSERT INTO deploy_vm_mecm_rules (vm_id, collection_id, collection_name, collection_type, origin, actor) VALUES (?, 'E2EUNM01', ?, 'mission', 'created', 'e2e')");
$stmt->bind_param('is', $vmId, $mission);
$stmt->execute();
repo_mecm_unowned_record($db, ['run_id' => bin2hex(random_bytes(16)), 'entries' => [[
    'vm_id' => $vmId,
    'rollout_revision' => 1,
    'probed' => ['E2EUNO01', 'E2EUNO02', 'E2EUNM01'],
    'unowned' => [
        ['collection_id' => 'E2EUNO01', 'collection_name' => $os, 'type' => 'os'],
        ['collection_id' => 'E2EUNO02', 'collection_name' => '${name}-old-os', 'type' => 'os'],
    ],
]]]);
echo 'JSON' . json_encode(['missionId' => $id, 'vmId' => $vmId, 'os' => $os]) . 'JSON';
`, ['lib/repo/missions.php', 'lib/repo/mecm_unowned_rules.php']);
}

function state(vmId) {
  return phpJson(`
$db = db();
$vmId = ${Number(vmId)};
$rules = [];
$stmt = $db->prepare('SELECT collection_id, origin, actor FROM deploy_vm_mecm_rules WHERE vm_id = ? ORDER BY collection_id');
$stmt->bind_param('i', $vmId);
$stmt->execute();
foreach ($stmt->get_result()->fetch_all(MYSQLI_ASSOC) as $row) { $rules[$row['collection_id']] = $row['origin']; }
$stmt = $db->prepare('SELECT collection_id FROM deploy_vm_mecm_unowned_rules WHERE vm_id = ? ORDER BY collection_id');
$stmt->bind_param('i', $vmId);
$stmt->execute();
$observed = array_column($stmt->get_result()->fetch_all(MYSQLI_ASSOC), 'collection_id');
$stmt = $db->prepare('SELECT updated FROM deploy_vms WHERE id = ?');
$stmt->bind_param('i', $vmId);
$stmt->execute();
$updated = (int) $stmt->get_result()->fetch_column();
echo 'JSON' . json_encode(['rules' => $rules, 'observed' => $observed, 'updated' => $updated]) . 'JSON';
`);
}

function cleanup() {
  runPhp(`
$db = db();
$like = '${PREFIX}%';
$stmt = $db->prepare('DELETE FROM deploy_vms WHERE mission_id IN (SELECT id FROM deploy_missions WHERE mission_name LIKE ?)');
$stmt->bind_param('s', $like);
$stmt->execute();
$stmt = $db->prepare('DELETE FROM deploy_missions WHERE mission_name LIKE ?');
$stmt->bind_param('s', $like);
$stmt->execute();
$stmt = $db->prepare('DELETE FROM deploy_os WHERE os_name LIKE ?');
$stmt->bind_param('s', $like);
$stmt->execute();
echo 'CLEANED';
`);
}

test.beforeAll(() => cleanup());
test.afterAll(() => cleanup());

async function confirmAndAwaitPost(page, dialog) {
  await Promise.all([
    page.waitForResponse((r) => r.url().includes('vm_mecm_rule_adopt.php') && r.request().method() === 'POST'),
    dialog.locator('[data-confirm-accept]').click(),
  ]);
}

// e2e-covers: vm_mecm_rule_adopt.php:adopt_mecm_rule
// e2e-covers-cancel: vm_mecm_rule_adopt.php:adopt_mecm_rule
test('vm_edit unmanaged MECM memberships: Cancel changes nothing, Confirm adopts and queues the removal', async ({ page }) => {
  const s = seed(PREFIX + 'remove');
  const editor = `vm_edit.php?mission_id=${s.missionId}&vm_id=${s.vmId}`;

  await page.goto(editor);
  const section = page.locator('#mecm-unowned');
  await expect(section, 'the editor lists both observations').toBeVisible();
  await expect(section.locator('tbody tr'), 'the mission rule VirtuSphere owns is not listed').toHaveCount(2);

  const oldRow = section.locator('tbody tr', { hasText: PREFIX + 'remove-old-os' });
  const remove = oldRow.locator('button.button-danger');
  await expect(remove, 'a rule the portal no longer wants is adopted for removal (G24 danger)').toHaveText('Adopt and remove');
  const dialog = page.locator('[data-confirm-dialog]');

  await remove.click();
  await expect(dialog, 'the adoption asks first').toBeVisible();
  await expect(page.locator('[data-confirm-msg]'), 'the question names the collection').toContainText(PREFIX + 'remove-old-os');
  await dialog.locator('button[value="cancel"]').click();
  await expect(dialog).toBeHidden();
  let now = state(s.vmId);
  expect(now.rules['E2EUNO02'], 'Cancel adopted nothing').toBeUndefined();
  expect(now.updated, 'Cancel queued nothing').toBe(0);

  await remove.click();
  await expect(dialog).toBeVisible();
  await confirmAndAwaitPost(page, dialog);
  await expect(page, 'the adoption returns to the editor').toHaveURL(new RegExp(`vm_edit\\.php\\?mission_id=${s.missionId}&vm_id=${s.vmId}`));
  await expect(page.getByText('The next sync removes the VM from').first(), 'the flash says what happens next').toBeVisible();
  now = state(s.vmId);
  expect(now.rules['E2EUNO02'], 'Confirm wrote provenance').toBe('explicitly_adopted');
  expect(now.observed, 'the observation left with the adoption').toEqual(['E2EUNO01']);
  expect(now.updated, 'Confirm queued the VM at once (K8-2)').toBe(1);
  await expect(page.locator('#mecm-unowned tbody tr')).toHaveCount(1);
});

test('vm_edit unmanaged MECM memberships: a wanted rule is adopted with a plain confirm and stays', async ({ page }) => {
  const s = seed(PREFIX + 'keep');

  await page.goto(`vm_edit.php?mission_id=${s.missionId}&vm_id=${s.vmId}`);
  const row = page.locator('#mecm-unowned tbody tr', { hasText: s.os });
  const adopt = row.locator('button', { hasText: 'Adopt' });
  await expect(adopt).toHaveClass(/button-secondary/);
  const dialog = page.locator('[data-confirm-dialog]');

  await adopt.click();
  await expect(dialog).toBeVisible();
  await expect(page.locator('[data-confirm-msg]')).toContainText(s.os);
  await confirmAndAwaitPost(page, dialog);
  const now = state(s.vmId);
  expect(now.rules['E2EUNO01']).toBe('explicitly_adopted');
  expect(now.observed).toEqual(['E2EUNO02']);
  expect(now.updated, 'a wanted rule needs no transfer').toBe(0);
});
