'use strict';

const { phpJson, runPhp } = require('./php');

const MARK = 'visuale11fixture';

function assertVisualQaIsolation(env = process.env) {
  const expected = {
    VIRTUSPHERE_VISUAL_QA_ALLOWED: '1',
    VIRTUSPHERE_QA_PROJECT: 'virtusphere-qa',
    VIRTUSPHERE_BASE_URL: 'http://127.0.0.1:8031/portal/',
    VIRTUSPHERE_PHP_CONTAINER: 'virtusphere-qa-php-1',
    VIRTUSPHERE_MYSQL_CONTAINER: 'virtusphere-qa-mysql-1',
    DB_NAME: 'deploymentcenter',
    // VC1: the images come only from the pinned visual browser container of the
    // same QA project (scripts/lib/check/qa-identity.ps1).
    VIRTUSPHERE_VISUAL_BROWSER_CONTAINER: 'virtusphere-qa-visual-browser-1',
    VIRTUSPHERE_VISUAL_BROWSER_ENDPOINT: 'ws://127.0.0.1:8034/',
  };
  for (const [name, value] of Object.entries(expected)) {
    if (env[name] !== value) throw new Error(`visual seed isolation refused: ${name} must equal ${value}`);
  }
  return true;
}

function cleanupVisualFixtures() {
  assertVisualQaIsolation();
  runPhp(`
$db = db();
$prefix = '${MARK}%';
$stmt = $db->prepare('DELETE FROM deploy_missions WHERE mission_name LIKE ?');
$stmt->bind_param('s', $prefix);
$stmt->execute();
$mark = '${MARK}';
$stmt = $db->prepare("DELETE FROM deploy_integration_heartbeats WHERE source = 'autoimporter' AND last_run_id = ?");
$stmt->bind_param('s', $mark);
$stmt->execute();
`);
}

/**
 * SY3-b: the autoimporter row of the System status card (verdict line, times,
 * counters, cause table) as one completed report the fixture owns. The times
 * lie months before the capture, so the page prints them absolute only and the
 * same on every run; the marker in last_run_id is what cleanup removes. A row
 * the fixture does not own is refused, never overwritten: it is somebody's
 * evidence, and capturing over it would review the wrong card.
 */
const AUTOIMPORTER_DETAIL = 'package_config_invalid target=Agent-4.0; '
  + 'package_content_failed target=Office-2024 collection=Office-2024; '
  + 'package_content_in_progress target=Viewer-3.1; (+2 weitere)';

function seedVisualFixtures() {
  assertVisualQaIsolation();
  cleanupVisualFixtures();
  return phpJson(`
$db = db();
$missionId = repo_create_mission($db, [
    'mission_name' => '${MARK}',
    'hypervisor_datastorage' => 'QA-Datastore',
    'hypervisor_datacenter' => 'QA-Datacenter',
    'domain' => 'visual.qa.invalid',
], false, null);
$fixed = '2026-08-27 08:00:00';
$stmt = $db->prepare('UPDATE deploy_missions SET created_at = ?, updated_at = ? WHERE id = ?');
$stmt->bind_param('ssi', $fixed, $fixed, $missionId);
$stmt->execute();
if ($db->query("SELECT 1 FROM deploy_integration_heartbeats WHERE source = 'autoimporter'")->num_rows > 0) {
    throw new RuntimeException('infrastructure_error: an autoimporter report the visual fixture does not own is in the QA database');
}
$mark = '${MARK}';
$detail = ${JSON.stringify(AUTOIMPORTER_DETAIL)};
$summary = '{"folders":14,"created":1,"removed":0,"open_points":5,"unchanged":0}';
$started = '2026-08-27 07:58:20';
$success = '2026-08-26 08:00:00';
$stmt = $db->prepare("INSERT INTO deploy_integration_heartbeats
    (source, last_seen_at, last_checked_at, last_attempt_at, last_result_at, last_success_at, last_failure_at,
     last_status, last_detail, last_error_category, last_duration_ms, last_ip, interval_seconds,
     beat_count, report_version, last_event, last_run_id, failure_streak, last_summary, last_script_version)
    VALUES ('autoimporter', ?, ?, ?, ?, ?, NULL, 'warning', ?, NULL, 95000, '192.0.2.10', 300,
     42, 2, 'completed', ?, 0, ?, '2026.11.8')");
$stmt->bind_param('ssssssss', $fixed, $fixed, $started, $fixed, $success, $detail, $mark, $summary);
$stmt->execute();
echo 'JSON' . json_encode(['missionId' => $missionId, 'missionName' => '${MARK}']) . 'JSON';
`, ['lib/repo/missions.php']);
}

/**
 * A reviewed target image is a promise about what the page renders, and both
 * captured pages render rows the fixture does not own: `missions.php` lists
 * every mission and `deploy.php` lists every job of the selected one. So the
 * capture has a data precondition, and it is stated rather than assumed.
 *
 * Etappe 11 could not see this, because it compared two runs of one session
 * against each other and any residue was in both. The first run against a
 * committed image found a mission that `field-roundtrip.spec.js` believed it had
 * deleted, with a live wall-clock timestamp, in ten of twelve images.
 *
 * It reports and never deletes: a fixture that outlived its owner is that
 * owner's defect, and removing it here would make the picture pretty while
 * hiding the defect.
 *
 * Machine-API refusals belong here too (SYS1 Nachtrag): the System status page
 * shows every refusal of the last day as a notice in the MECM card, read through
 * the same summary the page uses. A refusal an integration test left behind put
 * that notice above the autoimporter row and moved it, and the reviewed images
 * then failed on pixels instead of naming the leftover.
 */
function visualCaptureScopeConflicts() {
  assertVisualQaIsolation();
  return phpJson(`
$db = db();
$missions = [];
$result = $db->query('SELECT id, mission_name FROM deploy_missions ORDER BY id');
while ($row = $result->fetch_assoc()) {
    if ($row['mission_name'] !== '${MARK}') { $missions[] = $row['id'] . ':' . $row['mission_name']; }
}
$jobs = (int) $db->query('SELECT COUNT(*) AS c FROM deploy_jobs')->fetch_assoc()['c'];
$denials = repo_recent_machine_api_denial_summary($db, VIRTUSPHERE_MACHINE_API_DENIAL_WINDOW_SECONDS);
$refusals = ['total' => (int) $denials['total'], 'rows' => $denials['rows'], 'endpoints' => []];
if ($refusals['total'] > 0) {
    $stmt = $db->prepare('SELECT object_id, COUNT(*) AS hits FROM deploy_logs
        WHERE event_code = ? AND created_at >= DATE_SUB(NOW(), INTERVAL ? SECOND) AND ip <> \\'\\'
        GROUP BY object_id ORDER BY object_id');
    $event = VIRTUSPHERE_AUDIT_EVENT_MACHINE_API_DENIED;
    $window = VIRTUSPHERE_MACHINE_API_DENIAL_WINDOW_SECONDS;
    $stmt->bind_param('si', $event, $window);
    $stmt->execute();
    foreach ($stmt->get_result()->fetch_all(MYSQLI_ASSOC) as $row) {
        $refusals['endpoints'][] = (string) $row['object_id'] . ' x' . (int) $row['hits'];
    }
}
echo 'JSON' . json_encode(['missions' => $missions, 'jobs' => $jobs, 'machineApiRefusals' => $refusals]) . 'JSON';
`, ['lib/repo/log.php']);
}

module.exports = {
  MARK,
  assertVisualQaIsolation,
  cleanupVisualFixtures,
  seedVisualFixtures,
  visualCaptureScopeConflicts,
};
